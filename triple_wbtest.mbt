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
test "manual white outside a three-light camera gamut is an option error" {
  let c = triple_fixture()
  // At 2000 K the blue response Z - Y/4 is negative, at 5000 K it is positive.
  fn limited(p : Profile) -> Profile {
    { ..p, color: [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, -0.25, 1.0], }
  }
  let camera = {
    ..c,
    profile1: limited(c.profile1),
    profile2: c.profile2.map(limited),
    profile3: c.profile3.map(limited),
  }
  assert_true(color_transform(camera).triple)
  assert_true(color_transform(camera, temperature=5000.0).triple)
  for single in [true, false] {
    let result = Ok(color_transform(camera, temperature=2000.0, single~)) catch {
      e => Err(e)
    }
    assert_true(result is Err(InvalidOption(_)))
  }
  let bad = { ..camera, white_xy: [0.55, 0.42], }
  assert_true(
    (Ok(color_transform(bad)) catch { e => Err(e) }) is Err(Invalid(_)),
  )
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
    lights: [0, 1, 2],
    tables: [0.0, 10.0, 30.0].map(shift => [0.0, 1.0, 1.0, shift, 1.0, 1.0]),
  }
  let expected = 10.0 * t.profile2_weight + 30.0 * t.profile3_weight
  assert_eq(maps.prepare(t).lookup(0.0, 1.0, 1.0).0, expected)
  // Each surviving pair keeps the corresponding two light weights.
  let weights = [
    1.0 - t.profile2_weight - t.profile3_weight,
    t.profile2_weight,
    t.profile3_weight,
  ]
  for lights in [[0, 1], [0, 2], [1, 2]] {
    let tables = lights.map(i => maps.tables[i])
    let pair = { ..maps, lights, tables, }
    let w = weights[lights[1]] / (weights[lights[0]] + weights[lights[1]])
    let shift = tables[0][3] + (tables[1][3] - tables[0][3]) * w
    assert_true(
      (pair.prepare(t).lookup(0.0, 1.0, 1.0).0 - shift).abs() < 1.0e-10,
    )
  }
}

///|
test "three whites converge across a steep blue-axis change and accept EXIF fluorescent" {
  let c = triple_fixture()
  fn light(code : Int32, blue : Double) -> Profile {
    {
      ..c.profile1,
      illuminant: code,
      illuminant_xy: [],
      color: [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, blue],
    }
  }
  let camera = {
    ..c,
    profile1: light(17, 1.0),
    profile2: Some(light(21, 1.1)),
    profile3: Some(light(23, 0.9)),
    white_xy: [],
    neutral: [0.96, 1.0, 0.94],
  }
  let shot = color_transform(camera)
  let xy = color_transform({
    ..camera,
    neutral: [],
    white_xy: [0.3296948, 0.3434320],
  })
  assert_true((xy.profile3_weight - shot.profile3_weight).abs() < 0.00001)
  assert_true((xy.profile2_weight - shot.profile2_weight).abs() < 0.00001)
  let fluorescent = color_transform({ ..camera, profile3: Some(light(2, 1.0)), })
  assert_true(fluorescent.triple)
}

///|
test "one optional forward matrix does not disable dual color and white calibration" {
  let c = triple_fixture()
  let warm = { ..c.profile1, illuminant: 17, illuminant_xy: [], }
  let daylight = {
    ..warm,
    illuminant: 21,
    color: [0.92, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.11],
  }
  let f = [0.6, 0.25, 0.11421, 0.2, 0.7, 0.1, 0.1, 0.1, 0.62519]
  let pair = { ..c, profile1: warm, profile2: Some(daylight), profile3: None, }
  let a = { ..warm, forward: f, }
  let b = { ..daylight, forward: f, }
  for k in [2200.0, 4500.0, 7500.0] {
    let plain = color_transform(pair, temperature=k)
    let both = color_transform(
      { ..pair, profile1: a, profile2: Some(b), },
      temperature=k,
    )
    for camera in [{ ..pair, profile1: a, }, { ..pair, profile2: Some(b), }] {
      let one = color_transform(camera, temperature=k)
      assert_true(one.dual)
      assert_eq(one.profile2_weight, plain.profile2_weight)
      assert_eq(one.gains, plain.gains)
      assert_eq(one.matrix, both.matrix)
    }
  }
}
