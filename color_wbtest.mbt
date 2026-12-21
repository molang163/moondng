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
      color: [0.4, 0.1, 0.0, 0.1, 0.75, 0.15, 0.05, 0.05, 0.65],
      calibration: [0.9, 0.05, 0.0, 0.0, 1.0, 0.0, 0.1, 0.0, 0.9],
      forward: [],
    },
    profile2: None,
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
test "ColorMatrix inversion, green-relative gains and equivalent xy white" {
  let camera = color_fixture()
  let xy = { ..camera, neutral: [], white_xy: [1.0 / 3.0, 1.0 / 3.0], }
  for info in [camera, xy] {
    let t = color_transform(info)
    check_rgb(t.gains, [1.6, 1.0, 1.0 / 1.0875])
    check_rgb(transformed_rgb(t, [0.125, 0.2, 0.2175]), [0.2, 0.2, 0.2])
    check_rgb(transformed_rgb(t, [0.15, 0.2, 0.17]), [
      0.39190266662419, 0.15382542594339, 0.13037470888731,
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
    let t = color_transform({
      ..camera,
      profile1: first,
      profile2: Some(second),
    })
    check_rgb(transformed_rgb(t, [0.125, 0.2, 0.2175]), [0.2, 0.2, 0.2])
    check_rgb(transformed_rgb(t, [0.15, 0.2, 0.17]), [
      0.24447885093352, 0.19993076377585, 0.14980883448516,
    ])
  }
}

///|
test "invalid white balance and malformed matrices are reported" {
  let camera = color_fixture()
  let p = camera.profile1
  let singular = Array::make(9, 1.0)
  for
    info in [
      { ..camera, neutral: [1.0, 0.0, 1.0], },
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
  let missing_white = { ..camera, neutral: [], }
  assert_true(
    (Ok(color_transform(missing_white)) catch { e => Err(e) })
    is Err(Unsupported(_)),
  )
}
