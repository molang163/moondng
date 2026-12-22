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
    guard raw.lens.warp is Some(op) else { fail("missing warp") }
    assert_eq(op.position(2, 2, 0), (2.0, 2.0))
    assert_eq(op.position(2, 2, 1), (1.0, 1.0))
    assert_eq(op.position(2, 2, 2), (0.5, 0.5))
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
test "cubic warp cache tracks a curved scan across recycled rows and saturated edges" {
  let width = 31
  let height = 83
  let values = FixedArray::makei(width * height, i => {
    (i % width + 10 * (i / width)).to_double()
  })
  let source = Gray(Mosaic::{ width, height, bayer: BGGR, values, })
  let op = Warp::{
    center: { cx: 15.0, cy: 41.0, scale: 1.0 / (15.0 * 15.0 + 41.0 * 41.0), },
    curves: [FixedArray::from_array([0.85, 0.35, 0.0, 0.0])],
    required: true,
    low: 0.85,
    high: 1.2,
  }
  let cache = WarpRows::new(op, width, height)
  assert_true(cache.rows.length() < height)
  for y in 0..<height {
    cache.prepare(source, y)
    for x in 0..<width {
      let (u, v) = op.position(x, y, 0)
      let value = cache.sample(x, y, 2)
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
  for
    payload in [
      warp_payload([1.0], tangential=0.02),
      warp_payload([1.0], radial=-0.8),
    ] {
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
