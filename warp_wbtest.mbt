// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn warp_payload(
  scales : Array[Double],
  radial~ : Double = 0.0,
  tangential~ : Double = 0.0,
  center_x~ : Double = 0.0,
) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_int_be(scales.length())
  for scale in scales {
    for k in [scale, radial, 0.0, 0.0, tangential, 0.0] {
      buf.write_double_be(k)
    }
  }
  buf.write_double_be(center_x)
  buf.write_double_be(0.0)
  buf.to_bytes()
}

///|
test "rectilinear warp uses active coordinates, per-channel curves and unwarped sensor probes" {
  for optional in [true, false] {
    let code = one_opcode(1, warp_payload([1.0, 0.5, 0.25]), optional~)
    let raw = decode(container_fixture(extra={ 51022: (7, code) }))
    assert_eq(raw.meta.warp_planes, 3)
    assert_eq(raw.meta.lens_optional, optional)
    assert_eq(raw.meta.lens_required, !optional)
    guard raw.lens.full.rgb[0] is Deform(op, _) else { fail("missing warp") }
    for channel, expected in [2.0, 1.0, 0.5] {
      let { u, v, } = op.position(2, 2, channel)
      assert_eq((u, v), (expected, expected))
    }
    // Default orientation 6 with a crop at absolute (2,2). Display (0,2)
    // maps to (4,4) before optics and (2.5,2.5) after the green warp.
    assert_eq(raw.source_position(0, 2, stage=Sensor), Some((4, 4)))
    assert_eq(raw.source_position(0, 2), Some((3, 3)))
    assert_eq(
      raw.source_position(0, 2, lens=false),
      if optional {
        Some((4, 4))
      } else {
        Some((3, 3))
      },
    )
    assert_eq(raw.source_position(0, 3), None)
    assert_eq(raw.source_position(0, 0, orientation=0), None)
  }
}

///|
test "only identical radial curves share a filter, preserving the declared plane count" {
  let source = Gray(Mosaic::{
    width: 6,
    height: 6,
    bayer: RGGB,
    values: FixedArray::makei(36, i => i.to_double()),
  })
  for scales in [[0.5], [0.5, 0.5, 0.5], [0.5, 0.5, 1.0], [0.5, 1.0, 0.5]] {
    let code = one_opcode(1, warp_payload(scales))
    let raw = decode(container_fixture(extra={ 51022: (7, code) }))
    assert_eq(raw.meta.warp_planes, scales.length())
    guard raw.lens.full.rgb[0] is Deform(op, _) else { fail("missing warp") }
    let rows = WarpRows::new(op, 6, 6)
    rows.prepare(source, 4, [], [1.0, 1.0, 1.0])
    let RGB(r, g, b) = rows.pixel(4, 4)
    assert_eq(rows.shared, !scales.contains(1.0))
    assert_eq(r, 14.0)
    assert_eq(g, if scales.length() == 1 { 14.0 } else { 28.0 * scales[1] })
    assert_eq(b, if scales.length() == 1 { 14.0 } else { 28.0 * scales[2] })
  }
}

///|
#cfg(target="wasm-gc")
fn check_rgb_ring(cache : WarpRows, width : Int32) -> Unit raise {
  guard cache.rows is Components(values) else { fail("expected flat f64 ring") }
  assert_eq(values.length(), cache.capacity * width * 3)
}

///|
#cfg(not(target="wasm-gc"))
fn check_rgb_ring(cache : WarpRows, width : Int32) -> Unit raise {
  guard cache.rows is Triplets(pixels) else { fail("expected packed ring") }
  assert_eq(pixels.length(), cache.capacity * width)
}

///|
test "cubic warp cache tracks a curved scan across recycled rows and saturated edges" {
  let width = 31
  let height = 83
  let values = FixedArray::makei(width * height, i => {
    (i % width + 10 * (i / width)).to_double()
  })
  let source = Gray(Mosaic::{ width, height, bayer: BGGR, values, })
  let op = Warp::{
    kind: 1,
    reciprocal: false,
    streaming: true,
    center: { cx: 15.0, cy: 41.0, scale: 1.0 / (15.0 * 15.0 + 41.0 * 41.0), },
    curves: [FixedArray::from_array([0.85, 0.35, 0.0, 0.0])],
    low: 0.85,
    high: 1.2,
  }
  let cache = WarpRows::new(op, width, height)
  assert_true(cache.capacity < height)
  check_rgb_ring(cache, width)
  for y in 0..<height {
    cache.prepare(source, y, [], [1.0, 1.0, 1.0])
    for x in 0..<width {
      let { u, v, } = op.position(x, y, 0)
      let value = cache.pixel(x, y).2
      if u >= 1.0 && u <= 29.0 && v >= 1.0 && v <= 81.0 {
        assert_true((value - (u + 10.0 * v)).abs() < 1.0e-9)
      }
      if (x, y) == (0, 0) {
        assert_eq(value, 0.0)
      }
      if (x, y) == (30, 82) {
        assert_eq(value, 850.0)
      }
    }
  }
}

///|
test "the cubic ring wraps at each row and clamps tiny and offset rectangles" {
  for top in [0, 3] {
    for h in 1..<=9 {
      let b : Rect = { x: 0, y: top, width: 5, height: h, }
      let last = top + h - 1
      for n in 1..<=h {
        for y in (top - 1)..<=(last + 1) {
          let p : WarpPoint = { u: 2.5, v: y.to_double() + 0.25, }
          let f = p.filter(b, 3, n)
          let j = y.clamp(min=top, max=last)
          assert_eq(
            (f.y0, f.y1, f.y2, f.y3),
            (
              (j - 1).max(top) % n,
              j % n,
              (j + 1).min(last) % n,
              (j + 2).min(last) % n,
            ),
          )
        }
      }
    }
  }
}

///|
test "packed RGB warps match three full planes including recycled bilinear borders" {
  let width = 13
  let height = 31
  let a : Rect = { x: 0, y: 0, width, height, }
  let code = one_opcode(1, warp_payload([0.94], radial=0.085, center_x=0.45))
  let data = decode(container_fixture(extra={ 51022: (7, code) }))
  guard data.lens.full.rgb[0] is Deform(op, _) else { fail("missing warp") }
  let op = { ..op, center: { cx: 5.0, cy: 13.0, scale: 1.0 / 338.0, }, }
  let values = FixedArray::makei(width * height, i => {
    (i * i % 101).to_double() / 112.0
  })
  let plane = Mosaic::{ width, height, bayer: GBRG, values, }
  let all = Array::makei(3, _ => FixedArray::make(width * height, 0.0))
  for i in 0..<(width * height) {
    let RGB(r, g, b) = plane.interpolate(i % width, i / width)
    all[0][i] = r
    all[1][i] = g
    all[2][i] = b
  }
  let curves = Array::makei(3, c => {
    let k = op.curves[0].copy()
    k[0] += c.to_double() * 0.01
    k
  })
  for lens in [op, { ..op, curves, high: op.high + 0.02, }] {
    let rows = WarpRows::new(lens, width, height)
    assert_true(rows.capacity < height)
    for y in 0..<height {
      rows.prepare(Average(plane, None), y, [], [1.0, 1.0, 1.0])
      for x in 0..<width {
        let RGB(r, g, b) = rows.pixel(x, y)
        for c, value in [r, g, b] {
          let f = lens.position(x, y, c).filter(a, 1, height)
          assert_eq(value, f.plane(all[c], width))
        }
      }
    }
  }
}

///|
test "warp rejects impossible sizes and cannot silently omit unsupported required geometry" {
  for
    payload in [
      b"",
      warp_payload([1.0, 1.0]),
      warp_payload([1.0], center_x=1.2),
    ] {
    assert_true(
      container_error(
        container_fixture(extra={ 51022: (7, one_opcode(1, payload)) }),
      )
      is Invalid(_),
    )
  }
  let offset = one_opcode(1, warp_payload([1.0], tangential=0.02))
  let raw = decode(container_fixture(extra={ 51022: (7, offset) }))
  assert_eq(raw.meta.warp_planes, 1)
  guard raw.lens.full.rgb[0] is Deform(op, _) else {
    fail("missing tangential warp")
  }
  assert_false(op.streaming)
  for payload in [warp_payload([1.0], radial=-0.8)] {
    assert_true(
      container_error(
        container_fixture(extra={ 51022: (7, one_opcode(1, payload)) }),
      )
      is Unsupported(_),
    )
    let data = container_fixture(extra={
      51022: (7, one_opcode(1, payload, optional=true)),
    })
    assert_eq(inspect_dng(data).warp_planes, 0)
  }
}

///|
test "List3 preserves vignette and warp order including skipped optional operations" {
  let buf = @buffer.Buffer()
  for v in [1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0] {
    buf.write_double_be(v)
  }
  let shade = one_opcode(3, buf.to_bytes())
  let warp = one_opcode(1, warp_payload([0.5]), optional=true)
  for warp_first in [true, false] {
    let (a, b) = if warp_first { (warp, shade) } else { (shade, warp) }
    let code = a + b[4:].to_owned()
    code[3] = 2
    let raw = decode(
      container_fixture(extra={
        50714: (3, [0, 0]),
        50717: (3, [100]),
        51022: (7, code),
      }),
    )
    for i in 0..<raw.samples.length() {
      raw.samples[i] = 25
    }
    // At output (2,2), source (1,1), gain is 1+8/25 after
    // resampling or 1+2/25 before. Sensor diagnostics bypass both.
    let result = raw.develop(stage=Demosaic, tone=Linear)
    assert_eq(result.pixels[12].to_int(), if warp_first { 84 } else { 69 })
    assert_eq(
      raw.develop(stage=Demosaic, tone=Linear, lens=false).pixels[12].to_int(),
      84,
    )
    assert_eq(raw.develop(stage=Sensor, tone=Linear).pixels[12].to_int(), 64)
  }
}
