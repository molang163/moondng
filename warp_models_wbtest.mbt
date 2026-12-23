// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn warp_model_bytes(curves : Array[Array[Double]], division? : Int32) -> Bytes {
  let b = @buffer.Buffer()
  b.write_int_be(curves.length())
  for curve in curves {
    for v in curve {
      b.write_double_be(v)
    }
  }
  b.write_double_be(0.25)
  b.write_double_be(0.5)
  if division is Some(v) {
    b.write_int_be(v)
  }
  b.to_bytes()
}

///|
fn parse_warp_model(
  kind : Int32,
  data : Bytes,
  required~ : Bool = true,
) -> Warp? raise DngError {
  // The optical center in active pixels is (2,8), the farthest corner
  // (8,0) is exactly 10 pixels away.
  let area = Rect::{ x: 37, y: 12, width: 9, height: 17, }
  Tiff::{ data, le: false, }.warp(0, data.length(), area, required, 3, kind~)
}

///|
// Reference positions below use direct sums of powers and the normalized
// offsets ((x-2)/10, (y-8)/10) from DNG 1.7.1 pp. 107, 109 and 120–121.
fn expect_warp_point(p : WarpPoint, u : Double, v : Double) -> Unit raise {
  assert_true((p.u - u).abs() < 1.0e-12)
  assert_true((p.v - v).abs() < 1.0e-12)
}

///|
test "rectilinear warp handles both tangential terms and nontrivial radial bounds" {
  let data = warp_model_bytes([[1.1, -0.04, 0.02, -0.007, 0.018, -0.035]])
  guard parse_warp_model(1, data) is Some(w) else { fail("missing warp") }
  assert_false(w.streaming)
  expect_warp_point(
    w.position_at(5.25, 3.75, 2),
    5.318729936523926,
    3.580632967622559,
  )
  // 1 - 3.3 r² + 4 r⁴ is positive even though the old derivative
  // control polygon included a negative coefficient.
  let radial = warp_model_bytes([[1.0, -1.1, 0.8, 0.0, 0.0, 0.0]])
  guard parse_warp_model(1, radial) is Some(op) else { fail("missing warp") }
  expect_warp_point(op.position(8, 0, 1), 6.2, 2.4)
  // Here w'(r) = (r² - 0.5)² + 1e-8. The minimum lies between pixels.
  let flat = warp_model_bytes([[0.25000001, -1.0 / 3.0, 0.2, 0.0, 0.0, 0.0]])
  assert_true(parse_warp_model(1, flat) is Some(_))
  guard parse_warp_model(1, warp_payload([20.0])) is Some(wide) else {
    fail("missing wide warp")
  }
  assert_false(wide.streaming)
  expect_warp_point(wide.position(8, 1, 0), 160.0, 20.0)
}

///|
test "fisheye uses angle powers separately for each plane and fixes the optical center" {
  let data = warp_model_bytes([
    [1.0, 0.0, 0.0, 0.0],
    [1.12, -0.04, 0.022, -0.009],
    [0.9, -0.4, 0.0, 0.0],
  ])
  guard parse_warp_model(2, data) is Some(w) else { fail("missing fisheye") }
  assert_false(w.streaming)
  expect_warp_point(w.position(2, 8, 1), 2.0, 8.0)
  expect_warp_point(w.position(8, 0, 0), 6.71238898038469, 1.716814692820414)
  expect_warp_point(
    w.position_at(3.25, 5.75, 1),
    3.367256724059943,
    5.538937896692103,
  )
  expect_warp_point(w.position(8, 0, 2), 5.078414706834977, 3.895447057553364)
}

///|
test "extended warp clamps only polynomial input and accepts any nonzero division flag" {
  let k = Array::make(19, 0.0)
  k[0] = 1.1
  k[1] = -0.08
  k[3] = 0.023
  k[14] = 0.004
  k[15] = 0.018
  k[16] = -0.035
  k[17] = 0.25
  k[18] = 0.8
  for division in [0, -1] {
    let data = warp_model_bytes([k], division~)
    guard parse_warp_model(14, data) is Some(w) else { fail("missing warp") }
    assert_false(w.streaming)
    expect_warp_point(w.position(2, 8, 0), 2.0, 8.0)
    if division == 0 {
      expect_warp_point(
        w.position(3, 7, 0),
        3.062759375014902,
        6.933840624985098,
      )
      expect_warp_point(
        w.position(5, 12, 0),
        5.081325732421876,
        12.2701009765625,
      )
      expect_warp_point(
        w.position(8, 0, 0),
        7.512911531162665,
        0.362784625116444,
      )
    } else {
      expect_warp_point(
        w.position(3, 7, 2),
        2.908017922264254,
        7.088582077735746,
      )
      expect_warp_point(w.position(5, 12, 2), 4.7152325752371, 11.7819767669828)
      expect_warp_point(
        w.position(8, 0, 2),
        6.950653501099662,
        1.112461998533783,
      )
    }
  }
}

///|
test "warp payloads require exact lengths, finite values and legal planes and radii" {
  let fish = [1.0, 0.0, 0.0, 0.0]
  let k = Array::make(19, 0.0)
  k[0] = 1.0
  k[18] = 1.0
  for
    (kind, data) in [
      (2, warp_model_bytes([fish, fish])),
      (2, warp_model_bytes([[1.0, 0.0, 0.0, 0.0 / 0.0]])),
      (14, warp_model_bytes([k])),
      (14, warp_model_bytes([k, k], division=1)),
    ] {
    assert_true(
      (Ok(parse_warp_model(kind, data)) catch { e => Err(e) })
      is Err(Invalid(_)),
    )
  }
  for (lo, hi) in [(-0.1, 1.0), (0.5, 0.5), (0.8, 0.7), (0.0, 1.1)] {
    k[17] = lo
    k[18] = hi
    let data = warp_model_bytes([k], division=0)
    assert_true(
      (Ok(parse_warp_model(14, data)) catch { e => Err(e) }) is Err(Invalid(_)),
    )
  }
}

///|
test "warp validation catches folded mappings, zero divisors and overflowing coordinates" {
  let k = Array::make(19, 0.0)
  k[18] = 1.0
  for
    (kind, data) in [
      (1, warp_model_bytes([[1.0, 0.0, 0.0, 0.0, 0.3, 0.0]])),
      (1, warp_payload([1.0e308])),
      (1, warp_model_bytes([[0.24999999, -1.0 / 3.0, 0.2, 0.0, 0.0, 0.0]])),
      (2, warp_model_bytes([[1.0, -0.8, 0.0, 0.0]])),
      (14, warp_model_bytes([k], division=1)),
    ] {
    assert_true(
      (Ok(parse_warp_model(kind, data)) catch { e => Err(e) })
      is Err(Unsupported(_)),
    )
    assert_true(parse_warp_model(kind, data, required=false) is None)
  }
}
