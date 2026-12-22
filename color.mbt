// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Apply gains in RGB order to linear Bayer samples before demosaicing.
/// Then multiply the balanced RGB column by the row-major 3x3 matrix to
/// obtain linear sRGB (D65). Neither stage clips or applies exposure.
/// temperature and tint describe the selected white, estimated for as-shot
/// balance. profile2_weight refers to tag order, including when only one
/// calibration is used. dual distinguishes interpolation (including its
/// clamped endpoints) from single-calibration processing.
#derive(Debug, ToJson)
pub struct ColorTransform {
  gains : Array[Double]
  matrix : Array[Double]
  temperature : Double
  tint : Double
  profile2_weight : Double
  dual : Bool
}

///|
/// Prefer D65, then another daylight calibration, to a tungsten calibration.
/// EXIF LightSource values describe the illuminant, not the profile index.
fn daylight_rank(illuminant : Int32) -> Int32 {
  match illuminant {
    21 => 3
    1 | 9 | 10 | 11 | 20 | 22 | 23 => 2
    3 | 17 => 0
    _ => 1
  }
}

///|
/// Multiply a row-major 3x3 matrix by either a 3x3 matrix or a 3x1 column.
fn mul3(a : Array[Double], b : Array[Double]) -> Array[Double] {
  let cols = b.length() / 3
  Array::makei(b.length(), i => {
    let row = i / cols * 3
    let col = i % cols
    a[row] * b[col] +
    a[row + 1] * b[col + cols] +
    a[row + 2] * b[col + 2 * cols]
  })
}

///|
fn checked_det3(m : Array[Double], tag : String) -> Double raise DngError {
  guard m.length() == 9 && m.all(x => x.is_finite()) else {
    raise Invalid("\{tag} must be a finite 3x3 matrix")
  }
  let det = m[0] * (m[4] * m[8] - m[5] * m[7]) -
    m[1] * (m[3] * m[8] - m[5] * m[6]) +
    m[2] * (m[3] * m[7] - m[4] * m[6])
  let scale = m.fold(init=0.0, (peak, x) => peak.max(x.abs()))
  guard det.is_finite() && det.abs() > 1.0e-12 * scale * scale * scale else {
    raise Invalid("\{tag} is singular or ill-conditioned")
  }
  det
}

///|
fn inverse3(m : Array[Double], tag : String) -> Array[Double] raise DngError {
  let det = checked_det3(m, tag)
  // Cofactor transpose, with cyclic indices absorbing each cofactor sign.
  Array::makei(9, i => {
    let a = (i % 3 + 1) % 3 * 3
    let b = (i % 3 + 2) % 3 * 3
    let c = (i / 3 + 1) % 3
    let d = (i / 3 + 2) % 3
    (m[a + c] * m[b + d] - m[a + d] * m[b + c]) / det
  })
}

///|
fn check_positive3(v : Array[Double], tag : String) -> Unit raise DngError {
  guard v.length() == 3 && v.all(x => x.is_finite() && x > 0.0) else {
    raise Invalid("\{tag} must contain three positive finite values")
  }
}

///|
fn check_profile(p : Profile) -> Unit raise DngError {
  if p.color.is_empty() {
    raise Unsupported("missing ColorMatrix")
  }
  ignore(checked_det3(p.color, "ColorMatrix"))
  ignore(checked_det3(p.calibration, "CameraCalibration"))
  if !p.forward.is_empty() {
    ignore(checked_det3(p.forward, "ForwardMatrix"))
  }
}

///|
fn blend_matrix(
  first : Array[Double],
  second : Array[Double],
  weight : Double,
) -> Array[Double] {
  if weight == 0.0 {
    first
  } else if weight == 1.0 {
    second
  } else {
    first.mapi((i, x) => x + weight * (second[i] - x))
  }
}

///|
/// Adapt the XYZ white of balanced unit RGB directly to sRGB D65.
/// In linear Bradford space two successive adaptations via D50 cancel
/// the intermediate white. For ForwardMatrix, use its actual D50 row sums
/// to account for quantization of rational tag values.
fn xyz_to_srgb(xyz : Array[Double]) -> Array[Double] raise DngError {
  let bradford = [
    0.8951, 0.2664, -0.1614, -0.7502, 1.7135, 0.0367, 0.0389, -0.0685, 1.0296,
  ]
  let cones = mul3(bradford, xyz)
  let white = mul3(cones, [1.0, 1.0, 1.0])
  check_positive3(white, "Bradford white response")
  let d65 = mul3(bradford, [0.3127 / 0.3290, 1.0, 0.3583 / 0.3290])
  let adapted = cones.mapi((i, x) => x * d65[i / 3] / white[i / 3])
  // Inverse of the linear sRGB primary matrix at D65 (IEC 61966-2-1).
  let srgb = [
    3.240969941905, -1.537383177570, -0.498610760293, -0.969243636281, 1.875967501508,
    0.041555057407, 0.055630079697, -0.203976958889, 1.056971514243,
  ]
  mul3(srgb, mul3(inverse3(bradford, "Bradford"), adapted))
}

///|
// Linear RIMM (ProPhoto primaries) to XYZ and then Bradford-adapt to sRGB.
// Scale the ISO 22028-2 primary columns (.7347, .2653), (.1596, .8404),
// (.0366, .0001) to sum to the D50 white (.34567, .35850) with Y = 1.
fn rimm_to_srgb() -> Array[Double] raise DngError {
  xyz_to_srgb([
    0.7976672347917347, 0.13519223060072058, 0.031352529028744025, 0.28803745391349833,
    0.7118768834388821, 0.0000856626476195192, 0.0, 0.0, 0.8251882845188284,
  ])
}

///|
/// Use as-shot white balance unless a black-body temperature (1667–15000 K)
/// is supplied. Tint (−150 to +150) shifts that white by tint / 3000 in
/// CIE 1960 uv along the isotherm. Positive tint adds magenta to the image.
/// A temperature/tint pair must yield a physical white for this camera.
///
/// By default, interpolate two complete calibrations in reciprocal kelvins
/// (DNG 1.7.1 pp. 100–101). With single=true, unknown or identical color
/// temperatures, or incomplete pairs, select one calibration, preferring D65.
/// Gain is relative to green, so neutral pixels retain their green value.
pub fn color_transform(
  camera : Camera,
  single~ : Bool = false,
  temperature? : Double,
  tint~ : Double = 0.0,
) -> ColorTransform raise DngError {
  check_positive3(camera.analog, "AnalogBalance")
  let a = camera.profile1
  let b = camera.profile2.unwrap_or(a)
  let t1 = illuminant_temperature(a.illuminant)
  let t2 = illuminant_temperature(b.illuminant)
  let dual = !single &&
    t1 > 0.0 &&
    t2 > 0.0 &&
    t1 != t2 &&
    !a.color.is_empty() &&
    !b.color.is_empty() &&
    a.forward.is_empty() == b.forward.is_empty()
  let prefer_second = !b.color.is_empty() &&
    (
      a.color.is_empty() ||
      daylight_rank(b.illuminant) > daylight_rank(a.illuminant)
    )
  if dual || !prefer_second {
    check_profile(a)
  }
  if dual || prefer_second {
    check_profile(b)
  }
  fn weight(k : Double) -> Double {
    if dual {
      ((1.0 / k - 1.0 / t1) / (1.0 / t2 - 1.0 / t1)).max(0.0).min(1.0)
    } else if prefer_second {
      1.0
    } else {
      0.0
    }
  }

  fn reference_matrix(w : Double) -> Array[Double] {
    blend_matrix(a.calibration, b.calibration, w).mapi((i, x) => {
      x * camera.analog[i / 3]
    })
  }

  let (temperature, tint, neutral) = white_balance(camera, temperature, tint, k => {
    let w = weight(k)
    mul3(reference_matrix(w), blend_matrix(a.color, b.color, w))
  })
  let profile2_weight = weight(temperature)
  let camera_to_reference = inverse3(
    reference_matrix(profile2_weight),
    "AnalogBalance * CameraCalibration",
  )
  let reference_to_xyz = inverse3(
    blend_matrix(a.color, b.color, profile2_weight),
    "ColorMatrix",
  )
  let forward = blend_matrix(a.forward, b.forward, profile2_weight)
  let gains = neutral.map(x => neutral[1] / x)
  check_positive3(gains, "white balance gains")
  // DNG's camera-to-XYZ transform expects unbalanced pixels. Divide its
  // columns by the sensor gains so demosaiced RGB is balanced only once.
  let reference = camera_to_reference.mapi((i, x) => x / gains[i % 3])
  let xyz = if forward.is_empty() {
    mul3(reference_to_xyz, reference)
  } else {
    ignore(checked_det3(forward, "ForwardMatrix"))
    let ref_white = mul3(reference, [1.0, 1.0, 1.0])
    check_positive3(ref_white, "reference camera neutral")
    let balanced = reference.mapi((i, x) => x / ref_white[i / 3])
    mul3(forward, balanced)
  }
  let matrix = xyz_to_srgb(xyz)
  guard matrix.all(x => x.is_finite()) else {
    raise Invalid("non-finite sRGB matrix")
  }
  { gains, matrix, temperature, tint, profile2_weight, dual, }
}
