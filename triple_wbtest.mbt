// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn triple_fixture() -> Camera {
  let identity = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
  let profile = {
    ..color_fixture().profile1,
    illuminant: 255,
    illuminant_xy: [0.45, 0.40],
    calibration: identity,
    color: identity,
  }
  {
    ..color_fixture(),
    profile1: profile,
    profile2: Some({ ..profile, illuminant_xy: [0.32, 0.32], }),
    profile3: Some({ ..profile, illuminant_xy: [0.33, 0.40], }),
    analog: [1.0, 1.0, 1.0],
    white_xy: [0.39, 0.40],
    neutral: [],
  }
}

///|
test "three lights have exact endpoints and interpolate on both axes" {
  let camera = triple_fixture()
  for
    (p, w2, w3) in [
      (camera.profile1, 0.0, 0.0),
      (camera.profile2.unwrap(), 1.0, 0.0),
      (camera.profile3.unwrap(), 0.0, 1.0),
    ] {
    let t = color_transform({ ..camera, white_xy: p.illuminant_xy, })
    assert_true(t.triple && !t.dual)
    assert_eq(t.profile2_weight, w2)
    assert_eq(t.profile3_weight, w3)
  }
  let t = color_transform(camera)
  // Measured from independent dng_validate 1.7.1 outputs using
  // three linearly independent forward matrices. DNG permits different
  // interpolation kernels, so compare within 2 percentage points.
  assert_true((t.profile2_weight - 0.410947).abs() < 0.02)
  assert_true((t.profile3_weight - 0.118246).abs() < 0.02)
  let shifted = color_transform(camera, tint=12.0)
  assert_true((t.profile3_weight - shifted.profile3_weight).abs() > 0.01)
  let single = color_transform(camera, single=true)
  assert_false(single.triple || single.dual)
  let pair = color_transform({ ..camera, profile3: None, })
  assert_true(pair.dual && !pair.triple)
}

///|
test "camera neutral iteration recovers the initial white with nonconstant color matrices" {
  let c = triple_fixture()
  fn scale(p : Profile, r : Double, b : Double) -> Profile {
    { ..p, color: [r, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, b], }
  }
  let first = scale(c.profile1, 0.95, 1.0)
  let second = scale(c.profile2.unwrap(), 1.0, 0.96)
  let third = scale(c.profile3.unwrap(), 1.02, 0.98)
  let camera = {
    ..c,
    profile1: first,
    profile2: Some(second),
    profile3: Some(third),
  }
  let t = color_transform(camera)
  let neutral = t.gains.map(g => 1.0 / g)
  let inverse = color_transform({ ..camera, white_xy: [], neutral, })
  assert_true((t.profile2_weight - inverse.profile2_weight).abs() < 1.0e-9)
  assert_true((t.profile3_weight - inverse.profile3_weight).abs() < 1.0e-9)
  assert_true((t.temperature - inverse.temperature).abs() < 1.0e-5)
  assert_true((t.tint - inverse.tint).abs() < 1.0e-7)
  for
    broken in [
      { ..camera, profile3: Some(first), },
      { ..camera, profile2: None, },
      { ..camera, profile3: Some({ ..third, forward: third.color, }), },
    ] {
    assert_true(
      (Ok(color_transform(broken)) catch { e => Err(e) }) is Err(Invalid(_)),
    )
  }
}

///|
test "three hue maps share exactly the matrix weights" {
  let t = color_transform(triple_fixture())
  let maps = HueSatMaps::{
    hues: 1,
    sats: 2,
    values: 1,
    encoding: 0,
    hdr: false,
    tables: [0.0, 10.0, 30.0].map(shift => [0.0, 1.0, 1.0, shift, 1.0, 1.0]),
  }
  let expected = 10.0 * t.profile2_weight + 30.0 * t.profile3_weight
  assert_eq(maps.prepare(t).lookup(0.0, 1.0, 1.0).0, expected)
}
