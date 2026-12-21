// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Apply gains in RGB order to linear Bayer samples before demosaicing.
/// Then multiply the balanced RGB column by the row-major 3x3 matrix to
/// obtain linear sRGB (D65). Neither stage clips or applies exposure.
#derive(Debug)
pub struct ColorTransform {
  gains : Array[Double]
  matrix : Array[Double]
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
/// DNG 1.7.1, chapter 6. With a single fixed calibration there is no
/// dependence of XYZtoCamera on the selected white point.
fn camera_neutral(
  camera : Camera,
  xyz_to_camera : Array[Double],
) -> Array[Double] raise DngError {
  if !camera.neutral.is_empty() {
    guard camera.white_xy.is_empty() else {
      raise Invalid("AsShotNeutral and AsShotWhiteXY are mutually exclusive")
    }
    check_positive3(camera.neutral, "AsShotNeutral")
    return camera.neutral
  }
  if camera.white_xy.is_empty() {
    raise Unsupported("missing AsShotNeutral or AsShotWhiteXY")
  }
  guard camera.white_xy is [x, y] && x > 0.0 && y > 0.0 && x + y < 1.0 else {
    raise Invalid("invalid AsShotWhiteXY chromaticity")
  }
  let neutral = mul3(xyz_to_camera, [x / y, 1.0, (1.0 - x - y) / y])
  check_positive3(neutral, "camera neutral from AsShotWhiteXY")
  neutral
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
/// Compute the as-shot transform using one calibration set, preferring
/// daylight. Dual-illuminant interpolation is not applied. The green gain
/// is one and neutral pixels retain their green value in all output channels.
pub fn color_transform(camera : Camera) -> ColorTransform raise DngError {
  let p = match camera.profile2 {
    Some(other) if daylight_rank(other.illuminant) >
      daylight_rank(camera.profile1.illuminant) => other
    _ => camera.profile1
  }
  if p.color.is_empty() {
    raise Unsupported("missing ColorMatrix")
  }
  check_positive3(camera.analog, "AnalogBalance")
  guard p.calibration.length() == 9 else {
    raise Invalid("CameraCalibration must be a 3x3 matrix")
  }
  let reference_to_camera = p.calibration.mapi((i, x) => {
    x * camera.analog[i / 3]
  })
  let camera_to_reference = inverse3(
    reference_to_camera, "AnalogBalance * CameraCalibration",
  )
  let reference_to_xyz = inverse3(p.color, "ColorMatrix")
  let neutral = camera_neutral(camera, mul3(reference_to_camera, p.color))
  let gains = neutral.map(x => neutral[1] / x)
  check_positive3(gains, "white balance gains")
  // DNG's camera-to-XYZ transform expects unbalanced pixels. Divide its
  // columns by the sensor gains so demosaiced RGB is balanced only once.
  let reference = camera_to_reference.mapi((i, x) => x / gains[i % 3])
  let xyz = if p.forward.is_empty() {
    mul3(reference_to_xyz, reference)
  } else {
    ignore(checked_det3(p.forward, "ForwardMatrix"))
    let ref_white = mul3(reference, [1.0, 1.0, 1.0])
    check_positive3(ref_white, "reference camera neutral")
    let balanced = reference.mapi((i, x) => x / ref_white[i / 3])
    mul3(p.forward, balanced)
  }
  { gains, matrix: xyz_to_srgb(xyz), }
}
