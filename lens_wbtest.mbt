// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn one_opcode(
  id : Int32,
  payload : Bytes,
  optional~ : Bool = false,
) -> Array[Int32] {
  let buf = @buffer.Buffer()
  for
    word in [1, id, 0x01030000, if optional { 1 } else { 0 }, payload.length()] {
    buf.write_int_be(word)
  }
  buf.write_bytesview(payload)
  buf.to_bytes().iter().map(b => b.to_int()).collect()
}

///|
fn gain_grid(
  spacing~ : Double = 0.5,
  rows~ : Int32 = 2,
  pitch~ : Int32 = 2,
  first~ : Float = 1.0F,
) -> Bytes {
  let buf = @buffer.Buffer()
  // The region extends past the bottom and right sensor bounds.
  for word in [0, 1, 8, 8, 0, 1, pitch, pitch, rows, 2] {
    buf.write_int_be(word)
  }
  for value in [spacing, spacing, 0.25, 0.25] {
    buf.write_double_be(value)
  }
  buf.write_int_be(1)
  for v in [first, 2.0F, 3.0F, 4.0F] {
    buf.write_float_be(v)
  }
  buf.to_bytes()
}

///|
test "GainMap in active coordinates uses centers, edge replication, pitch and pre-WB clipping" {
  for optional in [true, false] {
    let code = one_opcode(9, gain_grid(), optional~)
    let raw = decode(
      container_fixture(be=optional, extra={
        50714: (3, [0, 0]),
        50717: (3, [100]),
        51009: (if optional { 7 } else { 1 }, code),
      }),
    )
    assert_eq(raw.meta.gain_map_count, 1)
    assert_eq(raw.meta.lens_required, !optional)
    for i in 0..<raw.samples.length() {
      raw.samples[i] = 25
    }
    // GBRG, so x=1 and x=3 in the first row belong to blue.
    let plain = raw.linearize(lens=false)
    let m = raw.linearize(gains=[1.0, 1.0, 2.0])
    assert_true((m.values[1] - 0.55).abs() < 1.0e-10)
    assert_true(
      (plain.values[1] - (if optional { 0.25 } else { 0.275 })).abs() < 1.0e-10,
    )
    assert_true((m.values[3] - 0.95).abs() < 1.0e-10)
    assert_true((m.values[11] - 1.3).abs() < 1.0e-10)
    assert_eq(m.values[0], 0.25)
    assert_eq(m.values[6], 0.25)
    raw.samples[2 * 6 + 1 + 6 + 1] = 80
    assert_eq(raw.linearize(gains=[1.0, 1.0, 2.0]).values[11], 2.0)
  }
}

///|
test "gain map crops retain the full sensor grid and pitch" {
  for pitch in [1, 2, 3, 100000, 100001, 0x7fffffff, -1] {
    let raw = decode(
      container_fixture(extra={
        50714: (3, [0, 0]),
        50717: (3, [1000]),
        51009: (7, one_opcode(9, gain_grid(pitch~))),
      }),
    )
    raw.samples.fill(150)
    let plan = raw.lens.full
    guard plan.linear is [Multiply(map)] else { fail("missing sensor map") }
    let whole = raw.normalized(plan, 0)
    for y in 0..<4 {
      for x in 0..<5 {
        let area = Rect::{
          x,
          y,
          width: (5 - x).min(3),
          height: (4 - y).min(3),
        }
        let window = raw.normalized(plan, 0, region=area)
        for j in 0..<area.height {
          for i in 0..<area.width {
            let v = window[j * area.width + i]
            assert_eq(v, whole[(j + y) * 5 + x + i])
            assert_eq(v, 0.15 * map.factor(x + i, y + j, 5, 4, 0))
          }
        }
      }
    }
  }
}

///|
test "GainMap indexes absolute planes in buffered and streamed operations" {
  let buf = @buffer.Buffer()
  for w in [0, 0, 4, 5, 1, 2, 1, 1, 1, 1] {
    buf.write_int_be(w)
  }
  for value in [1.0, 1.0, 0.0, 0.0] {
    buf.write_double_be(value)
  }
  buf.write_int_be(3)
  for value in [0.5F, 0.75F, 1.5F] {
    buf.write_float_be(value)
  }
  let map = one_opcode(9, buf.to_bytes())
  let raw = decode(container_fixture(extra={ 51022: (7, map) }))
  guard raw.lens.full.rgb is [Multiply(m)] else { fail("missing map") }
  let expected = [0.25, 0.1875, 0.375]
  for c in 0..<3 {
    let values = FixedArray::make(20, 0.25)
    m.apply(values, 5, 4, sample=c)
    assert_eq(values[8], expected[c])
    assert_eq(0.25 * m.factor(3, 1, 5, 4, c), expected[c])
  }
  assert_eq(
    m.apply_rgb(3, 1, 5, 4, 0.25, 0.25, 0.25, [1.0, 1.0, 1.0]).tuple(),
    (0.25, 0.1875, 0.375),
  )
}

///|
test "signed map gains interpolate before clipping the result" {
  let buf = @buffer.Buffer()
  for w in [0, 0, 4, 5, 0, 1, 1, 1, 1, 2] {
    buf.write_int_be(w)
  }
  for value in [1.0, 0.5, 0.0, 0.25] {
    buf.write_double_be(value)
  }
  buf.write_int_be(1)
  buf.write_float_be(-0.5F)
  buf.write_float_be(1.5F)
  let raw = decode(
    container_fixture(extra={
      50714: (3, [0, 0]),
      50717: (3, [100]),
      51009: (7, one_opcode(9, buf.to_bytes())),
    }),
  )
  raw.samples.fill(50)
  let values = raw.linearize().values
  assert_eq(values[0], 0.0)
  assert_eq(values[2], 0.25)
  assert_eq(values[4], 0.75)
}

///|
test "linearization table expands stored codes before black subtraction, extends its final value" {
  for be in [true, false] {
    let raw = decode(
      container_fixture(be~, extra={
        50712: (3, [30, 81, 180]),
        50717: (3, [132]),
      }),
    )
    raw.samples[7] = 1
    raw.samples[8] = 65535
    assert_eq(raw.meta.linearization_entries, 3)
    let m = raw.linearize()
    assert_eq(m.values[0], 0.5)
    assert_eq(m.values[1], 1.0)
    assert_eq(m.values[2], 0.0)
    assert_eq(raw.samples[8].to_int(), 65535)
    assert_eq(raw.to_le_bytes()[14], 1)
    let bytes = raw.to_le_bytes(linearized=true)
    assert_eq(bytes[14], 81)
    assert_eq(bytes[16], 180)
  }
}

///|
test "FixVignetteRadial normalizes around an off-center axis in the full active area" {
  let buf = @buffer.Buffer()
  for v in [1.0, 0.0, 0.0, 0.0, 0.5, 1.0, 0.0] {
    buf.write_double_be(v)
  }
  let code = one_opcode(3, buf.to_bytes())
  let raw = decode(container_fixture(extra={ 51022: (7, code) }))
  assert_eq(raw.meta.vignette_count, 1)
  guard raw.lens.full.rgb[0] is Radial(op) else {
    fail("missing radial opcode")
  }
  assert_eq(op.gain(4, 0), 1.0)
  assert_eq(op.gain(0, 3), 2.5)
  let t = 9.0 / 25.0
  assert_true(
    (op.gain(4, 3) - (1.0 + t + 0.5 * t * t * t * t * t)).abs() < 1.0e-12,
  )
}

///|
test "a singleton GainMap axis ignores its spacing and origin" {
  let nan = 0x7ff8000000000000UL.reinterpret_as_double()
  for (rows, cols) in [(1, 2), (2, 1), (1, 1)] {
    let buf = @buffer.Buffer()
    for word in [0, 0, 4, 4, 0, 1, 1, 1, rows, cols] {
      buf.write_int_be(word)
    }
    buf.write_double_be(if rows == 1 { -1.0 } else { 0.5 })
    buf.write_double_be(if cols == 1 { 0.0 } else { 0.5 })
    buf.write_double_be(if rows == 1 { nan } else { 0.125 })
    buf.write_double_be(if cols == 1 { nan } else { 0.125 })
    buf.write_int_be(1)
    buf.write_float_be(1.0F)
    if rows * cols > 1 {
      buf.write_float_be(2.0F)
    }
    let raw = decode(
      container_fixture(extra={ 51009: (7, one_opcode(9, buf.to_bytes())) }),
    )
    guard raw.lens.full.linear[0] is Multiply(m) else { fail("missing map") }
    assert_eq(m.factor(1, 0, 4, 4, 0), if cols == 1 { 1.0 } else { 1.5 })
    assert_eq(m.factor(0, 1, 4, 4, 0), if rows == 1 { 1.0 } else { 1.5 })
  }
}

///|
test "malformed grids, stored gain, unknown versions and corrupt vignette fail" {
  for
    data in [
      gain_grid(spacing=0.0),
      gain_grid(spacing=-1.0),
      gain_grid(rows=0x7fffffff),
      gain_grid(pitch=0),
      gain_grid(first=Float::reinterpret_from_int(0x7f800000)),
      b"",
    ] {
    assert_true(
      container_error(
        container_fixture(extra={ 51009: (7, one_opcode(9, data)) }),
      )
      is Invalid(_),
    )
  }
  let op = one_opcode(9, gain_grid())
  let raw = decode(
    container_fixture(extra={ 51008: (7, op), 50714: (3, [0, 0]) }),
  )
  raw.samples.fill(100)
  assert_true(raw.linearize().values[5] > 100.0 / 65535.0)
  op[8] = 2
  assert_true(
    container_error(container_fixture(extra={ 51009: (7, op) }))
    is Unsupported(_),
  )
  let invalid = one_opcode(3, Bytes::make(56, 0xff))
  assert_true(
    container_error(container_fixture(extra={ 51022: (7, invalid) }))
    is Invalid(_),
  )
}

///|
test "bad-pixel repair uses the original CFA parity, masked neighbors and the pre-table domain" {
  let code = one_opcode(4, b"\x00\x00\x00\x00\x00\x00\x00\x02")
  let raw = decode(
    container_fixture(extra={
      51008: (7, code),
      50712: (3, [0, 1, 4, 9, 16, 25, 36, 49, 64, 81, 100]),
      50714: (3, [0, 0]),
      50717: (3, [100]),
    }),
  )
  for i in 0..<raw.samples.length() {
    raw.samples[i] = 9
  }
  // Sensor (2,2). Only the same-phase even sites should contribute.
  for i in [0, 2, 4, 12, 14, 16, 24, 26, 28] {
    raw.samples[i] = 0
  }
  for i in [0, 2, 4] {
    raw.samples[i] = 2
  }
  for i in [24, 26, 28] {
    raw.samples[i] = 6
  }
  let m = raw.linearize(lens=false)
  assert_eq(m.values[6], 0.16)
  assert_eq(raw.samples[14].to_int(), 0)
  assert_eq(raw.meta.bad_pixel_constant, Some(0))
  assert_true(raw.meta.lens_required)
}

///|
test "bad-pixel repair searches beyond adjacent defects and honors optional flags" {
  let code = one_opcode(4, Bytes::make(8, 0), optional=true)
  let raw = decode(
    container_fixture(extra={
      51008: (7, code),
      50714: (3, [0, 0]),
      50717: (3, [100]),
    }),
  )
  raw.samples[11] = 80
  assert_eq(raw.linearize().values[0], 0.8)
  assert_eq(raw.linearize(lens=false).values[0], 0.0)
  let broken = decode(
    container_fixture(extra={ 51008: (7, one_opcode(4, Bytes::make(8, 0))) }),
  )
  assert_true(
    (Ok(broken.linearize()) catch { e => Err(e) }) is Err(Unsupported(_)),
  )
  assert_true(
    container_error(
      container_fixture(extra={ 51008: (7, one_opcode(4, Bytes::make(7, 0))) }),
    )
    is Invalid(_),
  )
}

///|
test "RGB GainMap respects plane range, repeated last gain, and the selected rectangle" {
  for start in [0, 1] {
    let buf = @buffer.Buffer()
    for word in [1, 0, 3, 5, start, 3 - start, 1, 2, 1, 2] {
      buf.write_int_be(word)
    }
    for value in [1.0, 0.8, 0.0, 0.1] {
      buf.write_double_be(value)
    }
    buf.write_int_be(2)
    for value in [0.0F, 3.0F, 1.0F, 5.0F] {
      buf.write_float_be(value)
    }
    let raw = decode(
      container_fixture(extra={
        51022: (7, one_opcode(9, buf.to_bytes(), optional=true)),
      }),
    )
    assert_eq(raw.meta.gain_map_count, 0)
    assert_eq(raw.meta.rgb_gain_map_count, 1)
    assert_true(raw.meta.lens_optional)
    guard raw.lens.full.rgb[0] is Multiply(m) else { fail("missing RGB map") }
    let gains = [1.0, 1.0, 2.0]
    assert_eq(
      m.apply_rgb(1, 1, 5, 4, 0.25, 0.5, 0.25, gains).tuple(),
      (0.25, 0.5, 0.25),
    )
    assert_eq(
      m.apply_rgb(2, 0, 5, 4, 0.25, 0.5, 0.25, gains).tuple(),
      (0.25, 0.5, 0.25),
    )
    let out = m.apply_rgb(2, 1, 5, 4, 0.25, 0.5, 0.25, gains).tuple()
    assert_eq(
      out,
      if start == 0 {
        (0.125, 1.0, 1.0)
      } else {
        (0.25, 1.0, 1.0)
      },
    )
  }
}

///|
test "Bayer list 2 applies degree eight by active pitch, before the channel gain" {
  let code = one_opcode(
    8,
    polynomial_payload([0.125, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0], region=[
      0, 1, 9, 9, 0, 1, 2, 2,
    ]),
  )
  let raw = decode(
    container_fixture(extra={
      50714: (3, [0, 0]),
      50717: (3, [100]),
      51009: (7, code),
    }),
  )
  raw.samples.fill(50)
  let m = raw.linearize(gains=[1.0, 1.0, 2.0], lens=false)
  assert_eq(m.values[0], 0.5)
  assert_eq(m.values[1], 0.2578125)
  assert_eq(m.values[6], 0.5)
  assert_eq(m.values[13], 0.2578125)
}
