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

///|
fn warp2_terms(
  radial : Array[Double],
  tangent~ : Double = 0.0,
  lo~ : Double = 0.0,
  hi~ : Double = 1.0,
  division~ : Int32 = 0,
) -> Bytes {
  let k = Array::make(19, 0.0)
  for i, v in radial {
    k[i] = v
  }
  k[15] = tangent
  k[17] = lo
  k[18] = hi
  warp_model_bytes([k], division~)
}

///|
test "narrow radial minima with small tangential terms are not folds" {
  let e = 0.00001
  // The radial derivatives are (r²−1/2)²+e, (r−3/4)²+e and
  // ((r−1/2)²(4r+1)+e)/f². The decentering term is smaller.
  let original = warp_model_bytes([
    [0.25 + e, -1.0 / 3.0, 0.2, 0.0, e / 10.0, 0.0],
  ])
  let times = warp2_terms([0.5625 + e, -0.75, 1.0 / 3.0], tangent=e / 10.0)
  let divide = warp2_terms(
    [0.25 + e, 0.0, 3.0, -2.0],
    tangent=e / 12.0,
    division=1,
  )
  for (kind, data) in [(1, original), (14, times), (14, divide)] {
    assert_true(parse_warp_model(kind, data) is Some(_))
  }
}

///|
test "extended radius limits constrain the radial polynomial and its derivative" {
  // w'(r) = 9(1-2r)^8 + 1e-5. A shallow valley need not cross zero.
  let k = [
    9.00001, -72.0, 336.0, -1008.0, 2016.0, -2688.0, 2304.0, -1152.0, 256.0,
  ]
  assert_true(parse_warp_model(14, warp2_terms(k, hi=0.75)) is Some(_))
  k[0] = 8.99999
  assert_true(
    parse_warp_model(14, warp2_terms(k, hi=0.75), required=false) is None,
  )
  // At the center the divisor f(r) = r - r²/4 is evaluated at 1/4.
  let div = [0.0, 1.0, -0.25]
  assert_true(
    parse_warp_model(14, warp2_terms(div, lo=0.25, hi=0.8, division=1))
    is Some(_),
  )
  assert_true(
    parse_warp_model(14, warp2_terms(div, hi=0.8, division=1), required=false)
    is None,
  )
}

///|
test "a large coefficient at a small clamped radius still gives finite positions" {
  let k = Array::make(15, 0.0)
  k[0] = 1.0
  k[14] = 1.0e306
  guard parse_warp_model(14, warp2_terms(k, hi=1.0e-22)) is Some(w) else {
    fail("missing warp")
  }
  expect_warp_point(w.position(8, 0, 0), 8.06, -0.08)
}

///|
test "check between samples on the off-center image boundary" {
  // For f=a+3r with ty=1 on y=-0.8, det J =
  // (a+6r-4.8)(a+3r-1.6)-4(r²-0.64). Its minimum over
  // [0.8,1] is at r=(24-9a)/28, between the pixel centers.
  let limit = 0.035203563478806536
  for a in [0.0353, limit + 1.0e-10] {
    assert_true(
      parse_warp_model(14, warp2_terms([a, 3.0], tangent=1.0)) is Some(_),
    )
  }
  for a in [0.0352, limit - 1.0e-10] {
    let data = warp2_terms([a, 3.0], tangent=1.0)
    assert_true(parse_warp_model(14, data, required=false) is None)
  }
}

///|
test "positive definiteness is invariant under a change in coordinate scale" {
  for scale in [1.0e-200, 1.0, 1.0e200] {
    for (slope, accepted) in [(0.15, true), (0.21, false)] {
      // At y=-0.8 on the vertical axis, d+6p = 1-4.8*slope.
      let bytes = warp_model_bytes([[scale, 0.0, 0.0, 0.0, scale * slope, 0.0]])
      assert_eq(parse_warp_model(1, bytes, required=false) is Some(_), accepted)
    }
  }
}

///|
test "singular endpoints are rejected even when the coefficient products round up" {
  // f(r)=(0.43-r)(1+2r). All positions outside r=0.43 divide by zero.
  let pole = warp2_terms([0.43, -0.14, -2.0], hi=0.43, division=1)
  // 3.07 - 3*0.24 - 5*0.47 is exactly zero even for the binary inputs.
  let flat = warp_model_bytes([[3.07, -0.24, -0.47, 0.0, 0.0, 0.0]])
  for (kind, data) in [(14, pole), (1, flat)] {
    assert_true(parse_warp_model(kind, data, required=false) is None)
  }
}

///|
test "angular and clamped outer regions are checked over their full radius" {
  // d/dθ of the fisheye polynomial is (θ²-1/2)²±e.
  for e in [-0.00000001, 0.00000001] {
    let fish = warp_model_bytes([[0.25 + e, -1.0 / 3.0, 0.2, 0.0]])
    assert_eq(parse_warp_model(2, fish, required=false) is Some(_), e > 0)
  }
  // Up to r=1/2, d>=1 and 6|p|<=0.9. At (0,-0.8) d+6p<0.
  let outer = warp2_terms([1.0, 0.1], tangent=0.3, lo=0.1, hi=0.5)
  assert_true(parse_warp_model(14, outer, required=false) is None)
}

///|
test "positive determinant at arbitrary angles with a small radial intercept" {
  // With s=e+cr, d=e+2cr, the determinant for any tangential
  // projection p is 16p²+(8e+10cr)p+(e+2cr)(e+cr)-4r².
  // At c=8/√7 its minimum over all real p is ecr/2.
  let data = warp2_terms([1.0e-9, 8.0 / 7.0.sqrt()], tangent=1.0)
  assert_true(parse_warp_model(14, data) is Some(_))
}
