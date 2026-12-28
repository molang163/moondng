// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A non-diagonal calibration and non-unit gains make matrix order observable.
/// XYZ (1, 1, 1) maps to the camera neutral (0.625, 1, 1.0875).
fn color_fixture() -> Camera {
  {
    profile1: {
      illuminant: 21,
      illuminant_xy: [],
      color: [0.4, 0.1, 0.0, 0.1, 0.75, 0.15, 0.05, 0.05, 0.65],
      calibration: [0.9, 0.05, 0.0, 0.0, 1.0, 0.0, 0.1, 0.0, 0.9],
      forward: [],
      reduction: [],
    },
    profile2: None,
    profile3: None,
    analog: [1.25, 1.0, 1.5],
    neutral: [1.25, 2.0, 2.175],
    white_xy: [],
    baseline_ev: 0.0,
  }
}

///|
fn check_rgb(actual : Array[Double], expected : Array[Double]) -> Unit raise {
  assert_true(actual.length() == 3)
  for i, x in actual {
    assert_true(
      (x - expected[i]).abs() < 1.0e-9,
      msg="channel \{i}: \{x} vs \{expected[i]}",
    )
  }
}

///|
/// Apply the public contract in sensor order, separately from matrix setup.
fn transformed_rgb(t : ColorTransform, raw : Array[Double]) -> Array[Double] {
  let rgb = raw.mapi((i, x) => x * t.gains[i])
  Array::makei(3, i => {
    t.matrix[i * 3] * rgb[0] +
    t.matrix[i * 3 + 1] * rgb[1] +
    t.matrix[i * 3 + 2] * rgb[2]
  })
}

///|
/// Reference values solved independently on unbalanced samples, adapting
/// via D50, then solving for the coefficients of the sRGB primaries at D65.
test "ColorMatrix inversion, gains relative to the strongest neutral channel and equivalent xy white" {
  let camera = color_fixture()
  let xy = { ..camera, neutral: [], white_xy: [1.0 / 3.0, 1.0 / 3.0], }
  for info in [camera, xy] {
    let t = color_transform(info)
    check_rgb(t.gains, [1.74, 1.0875, 1.0])
    check_rgb(transformed_rgb(t, [0.125, 0.2, 0.2175]), [0.2175, 0.2175, 0.2175])
    check_rgb(transformed_rgb(t, [0.15, 0.2, 0.17]), [
      0.42619414995381, 0.16728515071344, 0.14178249591495,
    ])
  }
}

///|
test "ForwardMatrix uses the selected calibration and reference neutral" {
  let camera = color_fixture()
  let daylight = {
    ..camera.profile1,
    forward: [0.436, 0.385, 0.1432, 0.222, 0.717, 0.061, 0.014, 0.097, 0.7139],
  }
  let tungsten = {
    ..camera.profile1,
    illuminant: 17,
    calibration: [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0],
  }
  for (first, second) in [(daylight, tungsten), (tungsten, daylight)] {
    let pair = { ..camera, profile1: first, profile2: Some(second), }
    let both = color_transform({
      ..pair,
      profile1: { ..first, forward: daylight.forward, },
      profile2: Some({ ..second, forward: daylight.forward, }),
    })
    let auto = color_transform(pair)
    assert_true(auto.dual)
    assert_eq(auto.matrix, both.matrix)
    check_rgb(transformed_rgb(auto, [0.125, 0.2, 0.2175]), [
      0.2175, 0.2175, 0.2175,
    ])
    // Explicit single mode still picks daylight in either tag order.
    let t = color_transform(pair, single=true)
    assert_false(t.dual)
    check_rgb(transformed_rgb(t, [0.125, 0.2, 0.2175]), [0.2175, 0.2175, 0.2175])
    check_rgb(transformed_rgb(t, [0.15, 0.2, 0.17]), [
      0.26587075039020, 0.21742470560624, 0.16291710750261,
    ])
  }
}

///|
test "a monochrome ForwardMatrix maps balanced camera white to D50 without an inverse" {
  // Sigma sd Quattro, embedded Monochrome profile, both illuminants.
  let mono = Array::makei(9, i => {
    [0.321380615234375, 0.33331298828125, 0.275054931640625][i / 3]
  })
  let camera = color_fixture()
  let daylight = { ..camera.profile1, forward: mono, }
  let warm = { ..tungsten_profile(), forward: mono, }
  let dual = { ..camera, profile1: daylight, profile2: Some(warm), }
  for
    transform in [
      color_transform(dual),
      color_transform(dual, temperature=5000.0, tint=12.0),
      color_transform({ ..dual, profile2: None, }),
    ] {
    let rgb = transformed_rgb(transform, [0.12, 0.28, 0.43])
    assert_true(rgb[0] > 0.0)
    check_rgb(rgb, [rgb[0], rgb[0], rgb[0]])
  }
}

///|
test "a singular ForwardMatrix must reproduce D50 within 0.01 in every XYZ component" {
  let camera = color_fixture()
  let white = [0.3457 / 0.3585, 1.0, 0.2958 / 0.3585]
  for axis in 0..<3 {
    for delta in [-0.0101, -0.0099, 0.0099, 0.0101] {
      let forward = Array::makei(9, i => white[i / 3] / 3.0)
      forward[axis * 3] += delta
      let info = { ..camera, profile1: { ..camera.profile1, forward, }, }
      if delta.abs() < 0.01 {
        ignore(color_transform(info))
      } else {
        assert_true(
          (Ok(color_transform(info)) catch { e => Err(e) }) is Err(Invalid(_)),
        )
      }
    }
  }
}

///|
test "full-rank ForwardMatrices can give a singular blend away from D50" {
  let camera = color_fixture()
  let day = {
    ..camera.profile1,
    forward: [0.9642, 0.0, 0.0, 0.0, 1.05, 0.0, 0.0, 0.0, 0.8252],
  }
  let warm = {
    ..tungsten_profile(),
    forward: [0.0, 0.9642, 0.0, 1.05, 0.0, 0.0, 0.0, 0.0, 0.8252],
  }
  let pair = { ..camera, profile1: day, profile2: Some(warm), }
  ignore(color_transform(pair, temperature=6500.0))
  ignore(color_transform(pair, temperature=2856.0))
  let k = 2.0 / (1.0 / 2856.0 + 1.0 / 6500.0)
  assert_true(
    (Ok(color_transform(pair, temperature=k)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
}

///|
test "invalid white balance and malformed matrices are reported" {
  let camera = color_fixture()
  let p = camera.profile1
  let singular = Array::make(9, 1.0)
  for
    info in [
      { ..camera, neutral: [1.0, -0.1, 1.0], },
      { ..camera, neutral: [0.0, 0.0, 0.0], },
      { ..camera, neutral: [], white_xy: [0.7, 0.4], },
      { ..camera, white_xy: [0.3, 0.3], },
      { ..camera, analog: [1.0, 1.0], },
      { ..camera, profile1: { ..p, color: singular, }, },
      { ..camera, profile1: { ..p, forward: singular, }, },
      { ..camera, profile1: { ..p, calibration: Array::make(12, 1.0), }, },
    ] {
    assert_true(
      (Ok(color_transform(info)) catch { e => Err(e) }) is Err(Invalid(_)),
    )
  }
}

///|
// dng_validate 1.7.1 matches an explicit D55 chromaticity exactly.
test "missing white tags use D55 for single, dual, triple and extra-plane cameras" {
  for
    camera in [
      color_fixture(),
      { ..color_fixture(), profile2: Some(tungsten_profile()), },
      triple_fixture(),
      redundant_camera(),
    ] {
    let missing = { ..camera, neutral: [], white_xy: [], }
    let explicit = { ..missing, white_xy: [0.3324, 0.3474], }
    for tint in [0.0, 4.5] {
      let a = color_transform(missing, tint~)
      let b = color_transform(explicit, tint~)
      assert_eq(a.matrix, b.matrix)
      assert_eq(a.gains, b.gains)
      assert_eq(a.temperature, b.temperature)
      assert_eq(a.tint, b.tint)
    }
  }
  let src = decode(
    container_fixture(root_extra={
      50721: (10, [1, 1, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 1, 1, 1]),
    }),
  )
  src.samples.fill(30000)
  assert_true(src.meta.camera.neutral.is_empty())
  assert_true(src.meta.camera.white_xy.is_empty())
  check_scene(src)
}

///|
test "Bradford adaptation stays bounded at extreme warm whites" {
  let identity = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
  let camera = {
    ..color_fixture(),
    analog: [1.0, 1.0, 1.0],
    neutral: [1.0, 1.0, 0.01],
    profile1: {
      ..color_fixture().profile1,
      color: identity,
      calibration: identity,
    },
  }
  let t = color_transform(camera)
  check_rgb(t.gains, [1.0, 1.0, 100.0])
  // Independent two-step adaptation through D50, with each source
  // cone ratio limited to [0.1, 10] before mapping to display D65.
  check_rgb(transformed_rgb(t, [1.0, 1.0, 0.01]), [
    1.071257288665615, 1.04674027381659, -0.383159005706303,
  ])
  for
    result in [
      t,
      color_transform(camera, temperature=2000.0, tint=29.0),
      color_transform({
        ..camera,
        neutral: [1.0, 1.0, (0.0685 - 0.0389) / 1.0296],
      }),
    ] {
    assert_true(result.matrix.all(v => v.is_finite() && v.abs() < 20.0))
    assert_true(result.matrix[8] > 0.0)
  }
}

///|
/// The two non-diagonal calibrations deliberately differ as well as the
/// color matrices. Blending the products would introduce cross-term errors.
fn tungsten_profile() -> Profile {
  {
    illuminant: 17,
    illuminant_xy: [],
    color: [0.55, 0.06, -0.03, 0.06, 0.88, 0.1, -0.03, 0.08, 0.80],
    calibration: [0.95, -0.025, 0.01, 0.03, 1.03, 0.06, 0.015, 0.012, 1.02],
    forward: [],
    reduction: [],
  }
}

///|
/// Reference obtained by solving on unbalanced RGB, with the uv tangent
/// evaluated using complex-step differentiation of the rational functions.
test "two illuminants solve the as-shot neutral in either profile order" {
  let camera = color_fixture()
  let d = camera.profile1
  let a = tungsten_profile()
  let w = 0.80187935193267
  for (first, second, expected) in [(a, d, w), (d, a, 1.0 - w)] {
    let info = { ..camera, profile1: first, profile2: Some(second), }
    let t = color_transform(info)
    assert_true(t.dual)
    assert_true((t.profile2_weight - expected).abs() < 1.0e-10)
    assert_true((t.temperature - 5188.44351734).abs() < 1.0e-6)
    assert_true((t.tint + 18.9779565982).abs() < 1.0e-8)
    check_rgb(t.gains, [1.74, 1.0875, 1.0])
    check_rgb(transformed_rgb(t, [0.15, 0.2, 0.17]), [
      0.41069828537810, 0.16994794580832, 0.14617860474571,
    ])
    let old = color_transform(info, single=true)
    assert_false(old.dual)
    assert_eq(
      old.profile2_weight,
      if first.illuminant == 17 {
        1.0
      } else {
        0.0
      },
    )
    assert_eq(old.matrix, color_transform(camera).matrix)
  }
}

///|
test "display white and RGB do not depend on the relative scale of two color matrices" {
  let daylight = color_fixture().profile1
  let tungsten = tungsten_profile()
  let camera = { ..color_fixture(), profile2: Some(tungsten), }
  let other = {
    ..camera,
    profile1: { ..daylight, color: daylight.color.map(v => v * 2.0), },
    profile2: Some({ ..tungsten, color: tungsten.color.map(v => v * 0.5), }),
  }
  let raw = [0.15, 0.2, 0.17]
  for k in [None, Some(4500.0)] {
    let a = camera.transform(false, k, 0.0, display=true)
    let b = other.transform(false, k, 0.0, display=true)
    assert_true(a.dual && a.profile2_weight > 0.0 && a.profile2_weight < 1.0)
    assert_true((a.profile2_weight - b.profile2_weight).abs() < 1.0e-10)
    check_rgb(a.gains, b.gains)
    check_rgb(transformed_rgb(a, raw), transformed_rgb(b, raw))
  }
  // The linear API still interpolates the supplied coefficients directly.
  assert_true(color_transform(camera).matrix != color_transform(other).matrix)
}

///|
test "display preserves the one percent D50 tolerance at both endpoints" {
  let first = {
    ..color_fixture().profile1,
    color: [1.0, 0.0, 0.0, 0.0, 0.99, 0.0, 0.0, 0.0, 0.7],
  }
  let second = {
    ..tungsten_profile(),
    color: [0.8, 0.0, 0.0, 0.0, 1.01, 0.0, 0.0, 0.0, 1.0],
  }
  let camera = { ..color_fixture(), profile1: first, profile2: Some(second), }
  let display = camera.transform(false, Some(4500.0), 0.0, display=true)
  assert_eq(display.matrix, color_transform(camera, temperature=4500.0).matrix)
}

///|
test "display interpolates all three color matrices at a common D50 response" {
  let camera = triple_fixture()
  let third = {
    ..camera.profile3.unwrap(),
    color: [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.5],
  }
  let reference = { ..camera, profile3: Some(third), }
  let scaled = {
    ..camera,
    profile3: Some({ ..third, color: third.color.map(v => v * 4.0), }),
  }
  let a = reference.transform(false, None, 0.0, display=true)
  let b = scaled.transform(false, None, 0.0, display=true)
  assert_true(a.triple && a.profile3_weight > 0.0 && a.profile3_weight < 1.0)
  check_rgb(a.gains, b.gains)
  let raw = [0.15, 0.2, 0.17]
  check_rgb(transformed_rgb(a, raw), transformed_rgb(b, raw))
}

///|
test "manual white, xy and sensor neutral agree at the inverse-temperature midpoint" {
  let camera = color_fixture()
  let warm = {
    ..tungsten_profile(),
    forward: [0.60, 0.30, 0.0642, 0.32, 0.62, 0.06, 0.04, 0.12, 0.6649],
  }
  let daylight = {
    ..camera.profile1,
    forward: [0.436, 0.385, 0.1432, 0.222, 0.717, 0.061, 0.014, 0.097, 0.7139],
  }
  let info = {
    ..camera,
    profile1: warm,
    profile2: Some(daylight),
    neutral: [],
  }
  let k = 2.0 / (1.0 / 2856.0 + 1.0 / 6500.0)
  let xy = [0.384679263646888, 0.387951942916766]
  let neutral = [0.645163307370700, 1.005225854403925, 0.775213616449089]
  for
    t in [
      color_transform(info, temperature=k, tint=12.0),
      color_transform({ ..info, white_xy: xy, }),
      color_transform({ ..info, neutral, }),
    ] {
    assert_true(t.dual)
    assert_true((t.profile2_weight - 0.5).abs() < 1.0e-10)
    assert_true((t.temperature - k).abs() < 1.0e-6)
    assert_true((t.tint - 12.0).abs() < 1.0e-8)
    check_rgb(t.gains, [1.558095203058935, 1.0, 1.296708201551489])
    check_rgb(transformed_rgb(t, [0.15, 0.2, 0.17]), [
      0.23840264979641, 0.20063863935172, 0.21947905251433,
    ])
  }
}

///|
test "tint is relative to the measured white when no temperature is supplied" {
  let d65 = { ..color_fixture(), neutral: [], white_xy: [0.3127, 0.329], }
  let shot = color_transform(d65)
  assert_true((shot.temperature - 6506.99667306).abs() < 1.0e-6)
  assert_true((shot.tint - 9.798480294).abs() < 1.0e-8)
  let magenta = color_transform(d65, tint=20.0)
  assert_eq(magenta.temperature, shot.temperature)
  assert_eq(magenta.tint, shot.tint + 20.0)
  check_rgb(magenta.gains, [1.87026409205004, 1.10118654081478, 1.0])
  check_rgb(color_transform(d65, tint=-20.0).gains, [
    1.97175345607434, 1.19802807266536, 1.0,
  ])
}

///|
test "clamping a usable pair differs from a missing, unknown or repeated illuminant" {
  let camera = color_fixture()
  let warm = tungsten_profile()
  let pair = { ..camera, profile2: Some(warm), }
  for (k, w) in [(1667.0, 1.0), (2856.0, 1.0), (6500.0, 0.0), (15000.0, 0.0)] {
    let t = color_transform(pair, temperature=k)
    assert_true(t.dual)
    assert_eq(t.profile2_weight, w)
  }
  for
    other in [
      { ..warm, illuminant: 0, },
      { ..warm, illuminant: 255, },
      { ..warm, illuminant: 21, },
      { ..warm, color: [], },
    ] {
    let t = color_transform({ ..camera, profile2: Some(other), })
    assert_false(t.dual)
    assert_eq(t.profile2_weight, 0.0)
    assert_eq(t.matrix, color_transform(camera).matrix)
  }
}

///|
test "impossible whites, malformed second matrices and singular blends are errors" {
  let camera = color_fixture()
  for
    (temperature, tint) in [
      (1666.0, 0.0),
      (15001.0, 0.0),
      (5000.0, -151.0),
      (5000.0, 151.0),
      (2856.0, 150.0),
      (0.0 / 0.0, 0.0),
      (5000.0, 0.0 / 0.0),
    ] {
    assert_true(
      (Ok(color_transform(camera, temperature~, tint~)) catch { e => Err(e) })
      is Err(InvalidOption(_)),
    )
  }
  let a = tungsten_profile()
  let k = 2.0 / (1.0 / 2856.0 + 1.0 / 6500.0)
  let opposing = camera.profile1.color.mapi((i, x) => if i < 3 { -x } else { x })
  for
    bad in [
      { ..a, calibration: [1.0], },
      { ..a, color: [1.0], },
      { ..a, color: opposing, },
    ] {
    let info = { ..camera, profile2: Some(bad), }
    assert_true(
      (Ok(color_transform(info, temperature=k)) catch { e => Err(e) })
      is Err(Invalid(_)),
    )
  }
}

///|
test "a valid warm neutral can project outside XYZ under the initial daylight guess" {
  let identity = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
  let warm = { ..tungsten_profile(), color: identity, calibration: identity, }
  let daylight = {
    ..warm,
    illuminant: 21,
    color: [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.2, 1.0],
  }
  let camera = {
    ..color_fixture(),
    profile1: warm,
    profile2: Some(daylight),
    analog: [1.0, 1.0, 1.0],
    neutral: [1.27421808, 1.0, 0.14526315],
  }
  let t = color_transform(camera)
  assert_true((t.temperature - 2000.0).abs() < 0.001)
  assert_eq(t.profile2_weight, 0.0)
}

///|
fn redundant_camera() -> Camera {
  {
    ..color_fixture(),
    analog: [1.0, 1.0, 1.0, 1.0],
    neutral: [0.9, 1.0, 1.0, 1.0],
    profile1: {
      ..color_fixture().profile1,
      color: [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0],
      calibration: [
        0.5, 0.0, 0.0, 0.5, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.5, 0.0, 0.0,
        0.5,
      ],
      reduction: [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0],
    },
  }
}

///|
test "redundant camera readings can share calibration and use a distinct reduction" {
  let t = color_transform(redundant_camera())
  let values = [0.95, 1.0, 1.0, 0.95].mapi((i, v) => v * t.gains[i])
  check_rgb(multiply(t.matrix, values, 4), [1.0, 1.0, 1.0])
}

///|
test "three-channel profiles ignore ReductionMatrix without creating another light" {
  let reference = inspect_dng(container_fixture()).camera
  for tag in [50725, 50726, 52538] {
    // Include zero denominators so this also checks that the tag is not read.
    let raw = decode(
      container_fixture(root_extra=Map([(tag, (10, Array::make(18, 0)))])),
    )
    assert_eq(ToJson::to_json(raw.meta.camera), ToJson::to_json(reference))
  }
}

///|
test "an extra ICC channel with no XYZ sensitivity retains its measured white" {
  let src = redundant_camera()
  let camera = {
    ..src,
    profile1: {
      ..src.profile1,
      color: [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0],
      calibration: Array::makei(16, i => if i % 5 == 0 { 1.0 } else { 0.0 }),
      reduction: [],
    },
    neutral: [0.8, 1.0, 0.6, 0.9],
  }
  let t = camera.transform(false, None, 0.0, display=true)
  assert_eq(t.gains[3], 1.0 / 0.9)
  for v in [0.0, 1.0] {
    check_rgb(multiply(t.matrix, [1.0, 1.0, 1.0, v], 4), [1.0, 1.0, 1.0])
  }
}

///|
test "the first channel to saturate sets the white point irrespective of plane order or scale" {
  for neutral in [[1.0, 0.8, 0.4], [0.5, 1.0, 0.6], [0.704, 0.821, 1.0]] {
    let base = color_fixture()
    let camera = {
      ..base,
      analog: [1.0, 1.0, 1.0],
      profile1: {
        ..base.profile1,
        calibration: [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0],
        color: [
          neutral[0],
          0.0,
          0.0,
          0.0,
          neutral[1],
          0.0,
          0.0,
          0.0,
          neutral[2],
        ],
      },
      neutral: neutral.map(v => v * 4.0),
    }
    let profile = color_transform(camera)
    check_rgb(profile.gains, neutral.map(v => 1.0 / v))
    check_rgb(transformed_rgb(profile, neutral), [1.0, 1.0, 1.0])
  }
}

///|
test "a zero camera response is projected to a physical white before limiting gain" {
  let camera = color_fixture()
  let profile = {
    ..camera.profile1,
    color: [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.25, 1.0],
    calibration: [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0],
  }
  let partial = {
    ..camera,
    profile1: profile,
    analog: [1.0, 1.0, 1.0],
    neutral: [0.5, 1.0, 0.0],
  }
  // Inverting the matrix gives (0.5, 1, -0.25). The xy sum is
  // restricted to 0.999999 while keeping X/Y = 0.5.
  let z = 1.5 * 0.000001 / 0.999999
  check_rgb(color_transform(partial).gains, [2.0, 1.0, 1.0 / (0.25 + z)])
}
