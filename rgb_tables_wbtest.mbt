// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn rgb_tables_fixture(
  bytes : Array[Int32],
  be~ : Bool = false,
  kind~ : Int32 = 7,
) -> RgbTables raise DngError {
  let data = container_fixture(be~, root_extra={ 52543: (kind, bytes) })
  let (file, big) = tiff_header(data)
  file.directory(8, big).rgb_tables(_ => ())
}

///|
test "RGBTables loads unaligned channels in either byte order, with blue varying fastest" {
  for be in [false, true] {
    for kind in 0..<3 {
      let bytes = []
      fn put(x : Int32, n : Int32) -> Unit {
        for j in 0..<n {
          let i = if be { n - 1 - j } else { j }
          bytes.push((x >> (8 * i)) & 255)
        }
      }
      put(1, 4)
      put(0, 4)
      put(2, 2)
      for v in [65, 98, 2, kind, 0, 0, 0] {
        bytes.push(v)
      }
      for i in 0..<24 {
        match kind {
          0 => put(i * 11, 1)
          1 => put(i * 2581, 2)
          _ =>
            put(
              Float::from_double(i.to_double() / 32.0).reinterpret_as_int(),
              4,
            )
        }
      }
      let tables = rgb_tables_fixture(bytes, be~)
      assert_eq(tables.names, ["Ab"])
      let unit = [11.0 / 255.0, 2581.0 / 65535.0, 1.0 / 32.0][kind]
      let RGB(r, g, b) = tables.apply(0.25, 0.5, 0.75, [1.0], false)
      check_rgb([r, g, b], [8.25 * unit, 9.25 * unit, 10.25 * unit])
      let RGB(r, g, b) = tables.apply(1.0, 1.0, 1.0, [1.0], false)
      check_rgb([r, g, b], [21.0 * unit, 22.0 * unit, 23.0 * unit])
    }
  }
}

///|
test "RGBTables uses background coverage, normalizes overlaps and preserves file order" {
  fn solid(name : Array[Int32], channel : Int32) -> Array[Int32] {
    [name.length(), 0] +
    name +
    [2, 0, 0, 0, 0] +
    Array::makei(24, i => if i % 3 == channel { 255 } else { 0 })
  }
  let blue = solid([], 2)
  let named = solid([65], 0) + solid([97], 1)
  let weighted = rgb_tables_fixture([3, 0, 0, 0, 0, 0, 0, 0] + blue + named)
  assert_eq(weighted.names, ["", "A", "a"])
  let weights : FixedArray[Double] = [1.0, 0.25, 0.5]
  assert_eq(
    weighted.apply(0.25, 0.5, 0.75, weights, false).tuple(),
    (0.25, 0.5, 0.25),
  )
  assert_eq(
    weighted.apply(0.25, 0.5, 0.75, [1.0, 0.75, 0.75], false).tuple(),
    (0.5, 0.5, 0.0),
  )
  let sequential = rgb_tables_fixture([3, 0, 0, 0, 1, 0, 0, 0] + blue + named)
  assert_eq(
    sequential.apply(0.25, 0.5, 0.75, weights, false).tuple(),
    (0.1953125, 0.640625, 0.3046875),
  )
  let fg = rgb_tables_fixture([2, 0, 0, 0, 0, 0, 0, 0] + named)
  assert_eq(
    fg.apply(0.25, 0.5, 0.75, [0.25, 0.5], false).tuple(),
    (0.3125, 0.625, 0.1875),
  )
  assert_eq(
    fg.apply(-0.25, 0.5, 1.5, [0.0, 0.0], false).tuple(),
    (-0.25, 0.5, 1.5),
  )
}

///|
// Sample a photographic negative in encoded space, so neither direction
// of the transfer function cancels out as it would for an identity grid.
test "RGBTables handles both branches of the gamma curves and HDR" {
  let grid = Array::makei(24, i => 255 - (((i / 3) >> (2 - i % 3)) & 1) * 255)
  let expected = [
    [0.9999, 0.82, 0.04],
    [0.9970633722562594, 0.2515686203550497, 0.001377160844979155],
    [0.9892351693125726, 0.41597802519250504, 0.0010746609204873281],
    [0.9668665833661387, 0.2592033034079524, 0.000151980094328563],
    [0.9990905551409863, 0.35575226489473694, 0.0044465822319693276],
  ]
  for gamma, values in expected {
    let m = rgb_tables_fixture(
      [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, gamma, 0, 0] + grid,
    )
    let RGB(r, g, b) = m.apply(0.0001, 0.18, 0.96, [0.0], false)
    check_rgb([r, g, b], values)
    if gamma == 0 {
      let RGB(r, g, b) = m.apply(0.0, 1.0, 4.0, [0.0], true)
      check_rgb([r, g, b], [16.0, 0.9846725292616156, 0.2305137663630603])
    }
  }
}

///|
test "RGBTables gamut extension preserves negative and overrange values in table space" {
  let grid = Array::makei(24, i => (((i / 3) >> (2 - i % 3)) & 1) * 255)
  for color in 0..<5 {
    let m = rgb_tables_fixture(
      [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 1, color, 1] + grid,
    )
    let RGB(r, g, b) = m.apply(-0.25, 0.3, 1.75, [0.0], false)
    check_rgb([r, g, b], [-0.25, 0.3, 1.75])
    let RGB(r, g, b) = m.apply(3.0, 21.0, 1.0, [0.0], true)
    check_rgb([r, g, b], [3.0, 21.0, 1.0])
  }
  let clipped = rgb_tables_fixture(
    [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0] + grid,
  )
  assert_eq(
    clipped.apply(-0.25, 0.3, 1.75, [0.0], false).tuple(),
    (0.0, 0.3, 1.0),
  )
}

///|
test "RGBTables rejects invalid headers, names, flags, lengths and FLOAT samples" {
  let header = [1, 0, 0, 0, 0, 0, 0, 0]
  let table = [0, 0, 2, 2, 0, 0, 0] + Array::make(96, 0)
  let field = header + table
  fn invalid(bytes : Array[Int32]) -> Unit raise {
    assert_true(
      (Ok(rgb_tables_fixture(bytes)) catch { e => Err(e) }) is Err(Invalid(_)),
    )
  }
  assert_true(
    (Ok(rgb_tables_fixture(field, kind=1)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
  for n in [1, 7, 8, 13, 15, field.length() - 1] {
    invalid(field[:n].to_owned())
  }
  assert_eq(rgb_tables_fixture(field + [0]).tables.length(), 1)
  invalid([2, 0, 0, 0, 0, 0, 0, 0] + table + table)
  for name in [0, 128] {
    invalid(header + [1, 0, name] + table[2:].to_owned())
  }
  for
    (i, code) in [
      (0, 0),
      (0, 21),
      (4, 2),
      (8, 255),
      (10, 1),
      (10, 33),
      (11, 3),
      (12, 5),
      (13, 5),
      (14, 2),
    ] {
    let bad = field.copy()
    bad[i] = code
    invalid(bad)
  }
  for bits in [0xbf000000, 0x3fc00000, 0x7f800000, 0x7fc00000] {
    let bad = field.copy()
    for i in 0..<4 {
      bad[15 + i] = (bits >> (8 * i)) & 255
    }
    invalid(bad)
  }
}

///|
test "only weighted RGB tables with identical coordinates share a grid" {
  let header = [2, 0, 0, 0, 0, 0, 0, 0]
  let bg = [0, 0, 2, 0, 3, 4, 0] + Array::makei(24, i => 10 * i)
  for (n, gamma, space) in [(2, 3, 4), (3, 3, 4), (2, 2, 4), (2, 3, 1)] {
    let fg = [1, 0, 65, n, 0, gamma, space, 1] +
      Array::makei(3 * n * n * n, i => 255 - i)
    let tables = rgb_tables_fixture(header + bg + fg)
    assert_eq(tables.shared_grid, n == 2 && gamma == 3 && space == 4)
    let separate = { ..tables, shared_grid: false, }
    for hdr in [false, true] {
      let weights : FixedArray[Double] = [0.0, 0.375]
      assert_eq(
        tables.apply(-0.3, 0.45, 1.21, weights, hdr).tuple(),
        separate.apply(-0.3, 0.45, 1.21, weights, hdr).tuple(),
      )
    }
  }
  header[4] = 1
  let fg = [1, 0, 65, 2, 0, 3, 4, 0] + Array::make(24, 80)
  assert_false(rgb_tables_fixture(header + bg + fg).shared_grid)
}

///|
test "profile power stays close to pow on both sides of every interval" {
  for power in [encode22, decode22, encode24, decode24] {
    for i in 0..<(16 * 128) {
      for offset in [-1, 0, 0x8000, 0xffff] {
        let bits = (111 << 23) + (i << 16) + offset
        let x = Float::reinterpret_from_int(bits).to_double()
        let y = @math.pow(x, power.exponent)
        assert_true((power.value(x) - y).abs() <= y * 1.0e-15)
      }
    }
    for x in [0.0, 1.0e-20, 1.0] {
      assert_eq(power.value(x), @math.pow(x, power.exponent))
    }
  }
}

///|
test "RGB interpolation retries with pow at byte and scene rounding boundaries" {
  let grid = Array::makei(24, i => (((i / 3) >> (2 - i % 3)) & 1) * 255)
  let bytes = [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 3, 0, 1] + grid
  let profile = decode(container_fixture(root_extra={ 52543: (7, bytes) })).chosen()
  let look = profile.prepare_look([]).unwrap()
  let byte : ProfileRounding = SrgbByte
  let scene : ProfileRounding = SceneFloat
  let mut different = false
  for i in 0..<255 {
    let x = srgb_thresholds[i]
    let y = 0.5 + (i * 2 + 1).to_double() / 33554432.0
    assert_false(byte.stable(x))
    assert_false(scene.stable(y))
    let precise = look.apply(0.0, 0.0, x, y, 0.18)
    for rounding in [byte, scene] {
      let guarded = look.apply(0.0, 0.0, x, y, 0.18, rounding~)
      assert_eq(guarded.tuple(), precise.tuple())
    }
    let fast = look.rgb.unwrap().apply(x, y, 0.18, [0.0], false, quick=true)
    if fast.tuple() != precise.tuple() {
      different = true
    }
  }
  assert_true(different)
}
