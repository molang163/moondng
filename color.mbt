// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Apply gains in camera channel order to linear samples before demosaicing.
/// Then multiply the balanced column by the row-major 3 x ColorPlanes matrix to
/// obtain linear sRGB (D65). Neither stage clips or applies exposure.
/// temperature and tint describe the selected white, estimated for as-shot
/// balance. Zero kelvins indicates an unavailable estimate when a single
/// two-plane ForwardMatrix can use AsShotNeutral directly. profile2_weight
/// and profile3_weight refer to tag order, including when only one
/// calibration is used. dual and triple distinguish two- and three-light
/// interpolation from single mode.
///
/// ```mbt check
/// test {
///   let meta = @moondng.inspect_dng(example_dng())
///   let transform = @moondng.color_transform(meta.camera)
///   assert_eq(transform.gains, [1.0, 1.0, 1.0])
///   assert_eq(transform.matrix.length(), 9)
/// }
/// ```
#derive(Debug, ToJson)
pub struct ColorTransform {
  gains : Array[Double]
  matrix : Array[Double]
  temperature : Double
  tint : Double
  profile2_weight : Double
  profile3_weight : Double
  dual : Bool
  triple : Bool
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
/// Multiply row-major matrices with inner dimension three.
fn mul3(a : Array[Double], b : Array[Double]) -> Array[Double] {
  let cols = b.length() / 3
  Array::makei(a.length() / 3 * cols, i => {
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
fn profile_d50() -> Array[Double] {
  let x = 0.3457
  let y = 0.3585
  [x / y, 1.0, (1.0 - x - y) / y]
}

///|
// A monochrome profile can deliberately project every color onto one
// axis. Accept that projection if it preserves D50 (DNG SDK
// ValidForwardMatrix). Otherwise keep the old full-rank check.
fn check_forward(forward : Array[Double], n : Int32) -> Unit raise DngError {
  let white = multiply(forward, Array::make(n, 1.0), n)
  for i, target in profile_d50() {
    if !white[i].is_finite() || (white[i] - target).abs() > 0.01 {
      let transpose = Array::makei(3 * n, i => forward[i % 3 * n + i / 3])
      ignore(camera_inverse(transpose, "ForwardMatrix"))
      return
    }
  }
}

///|
fn check_profile(p : Profile, n : Int32) -> Unit raise DngError {
  if p.color.is_empty() {
    raise Unsupported("missing ColorMatrix")
  }
  guard p.color.length() == 3 * n &&
    (p.forward.is_empty() || p.forward.length() == 3 * n) &&
    (p.reduction.is_empty() || p.reduction.length() == 3 * n) else {
    raise Invalid("matrix dimensions do not match color plane count")
  }
  ignore(camera_inverse(p.color, "ColorMatrix"))
  guard p.calibration.length() == n * n && p.calibration.all(v => v.is_finite()) else {
    raise Invalid("invalid CameraCalibration dimensions or values")
  }
  // Above three planes a calibration may combine redundant planes when
  // only the n-by-3 product needs to have full column rank.
  if n <= 3 || !p.forward.is_empty() {
    ignore(inverse_square(p.calibration, n, "CameraCalibration"))
  }
  if !p.reduction.is_empty() && n <= 3 {
    raise Invalid("ReductionMatrix requires more than three color planes")
  }
  if !p.forward.is_empty() {
    check_forward(p.forward, n)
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
/// In linear Bradford space the intermediate D50 cancels unless a
/// response needs limiting. For ForwardMatrix, use its actual D50 row sums
/// to account for quantization of rational tag values.
fn xyz_to_srgb(
  xyz : Array[Double],
  source_white? : Array[Double],
  xyz_to_camera? : Array[Double],
) -> Array[Double] raise DngError {
  let bradford = [
    0.8951, 0.2664, -0.1614, -0.7502, 1.7135, 0.0367, 0.0389, -0.0685, 1.0296,
  ]
  let cones = mul3(bradford, xyz)
  let n = cones.length() / 3
  let white = match source_white {
    Some(xyz) => mul3(bradford, xyz)
    None => multiply(cones, Array::make(n, 1.0), n)
  }
  let inverse = inverse3(bradford, "Bradford")
  if xyz_to_camera is Some(cm) {
    // DNG p. 102. A valid, very warm XYZ white can project to zero or
    // negative short-wave response. Bound adaptation relative to D50 as
    // in dng_validate, independent of the scale of the camera matrix.
    let y = match source_white {
      Some(w) => w[1]
      None => xyz[n:2 * n].fold(init=0.0, (sum, v) => sum + v)
    }
    guard y.is_finite() && y > 0.0 && white.all(v => v.is_finite()) else {
      raise Invalid("invalid camera white for Bradford adaptation")
    }
    let bounded = mul3(bradford, [0.34567 / 0.35850, 1.0, 0.29583 / 0.35850])
    let mut limited = false
    for i in 0..<3 {
      let value = white[i] / y
      let bound = value.clamp(min=bounded[i] * 0.1, max=bounded[i] * 10.0)
      if value != bound {
        limited = true
      }
      bounded[i] = bound
    }
    if limited {
      // Re-evaluate first saturation at the bounded white. The original
      // gains still describe the measured neutral, not this new white.
      let sensor = mul3(cm, mul3(inverse, bounded))
      let peak = sensor.fold(init=0.0, (a, b) => a.max(b))
      guard peak > 0.0 && peak.is_finite() else {
        raise Invalid("invalid camera response at bounded white")
      }
      for i in 0..<3 {
        white[i] = bounded[i] / peak
      }
    }
  }
  check_positive3(white, "Bradford white response")
  let d65 = mul3(bradford, [0.3127 / 0.3290, 1.0, 0.3583 / 0.3290])
  let adapted = cones.mapi((i, x) => x * d65[i / n] / white[i / n])
  // Inverse of the linear sRGB primary matrix at D65 (IEC 61966-2-1).
  let srgb = [
    3.240969941905, -1.537383177570, -0.498610760293, -0.969243636281, 1.875967501508,
    0.041555057407, 0.055630079697, -0.203976958889, 1.056971514243,
  ]
  mul3(srgb, mul3(inverse, adapted))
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
/// Use as-shot white balance (D55 when neither white tag is present)
/// unless a black-body temperature (1667–15000 K) is supplied. Tint
/// (−150 to +150) shifts that white by tint / 3000 in CIE 1960 uv along
/// the isotherm. Positive tint adds magenta to the image.
/// A temperature/tint pair must yield a physical white for this camera.
///
/// Compute camera gains and a matrix for linear sRGB.
/// By default, interpolate two complete calibrations in reciprocal kelvins
/// or three in reciprocal temperature and tint (DNG 1.7.1 pp. 100–101).
/// With single=true, unknown or identical color temperatures, or incomplete
/// pairs, select one calibration, preferring D65. The largest neutral
/// component sets the white point. Its channel has unit gain, so neutral
/// light reaches display white at first saturation.
///
/// Raises InvalidOption for white settings outside the camera's range,
/// Invalid for malformed calibration or white data, and Unsupported for
/// a missing ColorMatrix.
///
/// ```mbt check
/// test {
///   let meta = @moondng.inspect_dng(example_dng())
///   let daylight = @moondng.color_transform(meta.camera, temperature=5500.0)
///   assert_eq(daylight.temperature, 5500.0)
/// }
/// ```
pub fn color_transform(
  camera : Camera,
  single~ : Bool = false,
  temperature? : Double,
  tint~ : Double = 0.0,
) -> ColorTransform raise DngError {
  camera.transform(single, temperature, tint, display=false)
}

///|
fn Camera::transform(
  camera : Camera,
  single : Bool,
  temperature : Double?,
  tint : Double,
  display~ : Bool,
) -> ColorTransform raise DngError {
  let n = camera.analog.length()
  guard n >= 2 && n <= 16 else {
    raise Invalid("expected 2 to 16 color planes")
  }
  check_channels(camera.analog, n, "AnalogBalance")
  let a = camera.profile1
  let b = camera.profile2.unwrap_or(a)
  let c = camera.profile3.unwrap_or(a)
  let triple = !single && camera.profile3 is Some(_)
  let t1 = a.kelvin()
  let t2 = b.kelvin()
  let dual = !single &&
    !triple &&
    t1 > 0.0 &&
    t2 > 0.0 &&
    t1 != t2 &&
    !a.color.is_empty() &&
    !b.color.is_empty()
  let prefer_second = !b.color.is_empty() &&
    (
      a.color.is_empty() ||
      daylight_rank(b.illuminant) > daylight_rank(a.illuminant)
    )
  let prefer_third = camera.profile3 is Some(_) &&
    !c.color.is_empty() &&
    daylight_rank(c.illuminant) >
    daylight_rank(if prefer_second { b.illuminant } else { a.illuminant })
  if dual || triple || (!prefer_second && !prefer_third) {
    check_profile(a, n)
  }
  if dual || triple || (prefer_second && !prefer_third) {
    check_profile(b, n)
  }
  if triple || prefer_third {
    check_profile(c, n)
  }
  // SDR compatibility with DNG SDK 1.7.1. Match each illuminant's peak
  // response to D50 before solving the white and interpolating. Otherwise
  // matrix scale silently changes the mix. Keep the supplied precision.
  fn match_scale(p : Profile) -> Profile {
    if !display || (!dual && !triple) {
      return p
    }
    let peak = mul3(p.color, profile_d50()).fold(init=0.0, (m, v) => m.max(v))
    if peak > 0.0 && (peak < 0.99 || peak > 1.01) {
      { ..p, color: p.color.map(v => v / peak), }
    } else {
      p
    }
  }
  let a = match_scale(a)
  let b = match_scale(b)
  let c = if triple { match_scale(c) } else { c }
  fn reference_matrix(w2 : Double, w3 : Double) -> Array[Double] {
    mix_calibrations(a.calibration, b.calibration, c.calibration, w2, w3).mapi((
      i,
      x,
    ) => x * camera.analog[i / n])
  }
  fn matrix(w2 : Double, w3 : Double) -> Array[Double] {
    multiply(
      reference_matrix(w2, w3),
      mix_calibrations(a.color, b.color, c.color, w2, w3),
      n,
    )
  }
  let (temperature, tint, neutral, white, profile2_weight, profile3_weight) = if triple {
    guard camera.profile2 is Some(_) &&
      a.forward.length() == b.forward.length() &&
      a.forward.length() == c.forward.length() &&
      a.reduction.length() == b.reduction.length() &&
      a.reduction.length() == c.reduction.length() else {
      raise Invalid("incomplete triple-illuminant calibration")
    }
    triple_balance(
      camera,
      temperature,
      tint,
      calibration_points(a, b, c),
      matrix,
    )
  } else {
    fn weight(k : Double) -> Double {
      if dual {
        ((1.0 / k - 1.0 / t1) / (1.0 / t2 - 1.0 / t1)).max(0.0).min(1.0)
      } else if prefer_second && !prefer_third {
        1.0
      } else {
        0.0
      }
    }
    let w3 = if prefer_third { 1.0 } else { 0.0 }
    let selected = if prefer_third { c } else if prefer_second { b } else { a }
    let (k, t, neutral, white) = white_balance(
      camera,
      temperature,
      tint,
      k => matrix(weight(k), w3),
      direct_forward=n == 2 && !dual && !selected.forward.is_empty(),
    )
    (k, t, neutral, white, weight(k), w3)
  }
  let calibration = reference_matrix(profile2_weight, profile3_weight)
  let color = mix_calibrations(
    a.color,
    b.color,
    c.color,
    profile2_weight,
    profile3_weight,
  )
  // A single optional matrix can serve both lights. Its absence on one
  // side must not change the white, CM, CC or hue map interpolation.
  fn optional_matrix(
    left : Array[Double],
    right : Array[Double],
    third : Array[Double],
  ) -> Array[Double] {
    if dual && left.is_empty() {
      right
    } else if dual && right.is_empty() {
      left
    } else {
      mix_calibrations(left, right, third, profile2_weight, profile3_weight)
    }
  }
  let forward = optional_matrix(a.forward, b.forward, c.forward)
  // A measured n-channel neutral can lie outside the three-dimensional
  // range of XYZtoCamera. For SDR clipping, round-trip the selected white
  // through XYZ (DNG pp. 101–102) so even a separate ReductionMatrix
  // maps the saturation point back to this white. Keep the measured
  // gains for linear output and for a ForwardMatrix's own adaptation.
  let partial = white is None && camera.neutral.contains(0.0)
  let (neutral, white) = if partial {
    let m = multiply(calibration, color, n)
    let xyz = camera.neutral_xyz(m)
    let response = mul3(m, xyz)
    // Limit the gain only after projecting back to the camera. The
    // unclipped white still controls Bradford adaptation.
    let peak = response.fold(init=0.0, (a, b) => a.max(b))
    (response.map(x => x.max(0.001 * peak)), Some(xyz))
  } else {
    (neutral, white)
  }
  let neutral = if display && n > 3 && forward.is_empty() && white is None {
    let m = multiply(calibration, color, n)
    let xyz = multiply(camera_inverse(m, "XYZ to camera"), neutral, n)
    let projected = mul3(m, xyz)
    // Extra device channels can be used only by an ICC profile. A zero
    // row carries no XYZ information from which to reconstruct a white.
    for i in 0..<n {
      let k = 3 * i
      if m[k] == 0.0 && m[k + 1] == 0.0 && m[k + 2] == 0.0 {
        projected[i] = neutral[i]
      }
    }
    check_channels(projected, n, "projected camera white")
    projected
  } else {
    neutral
  }
  let scale = neutral.fold(init=0.0, (a, b) => a.max(b))
  let gains = neutral.map(x => scale / x)
  check_channels(gains, n, "white balance gains")
  // DNG 1.7.1 pp. 102-103. Remove per-site white balance from the
  // matrix columns to avoid applying gains a second time.
  let mut source_white = if n == 2 || partial {
    white.map(xyz => xyz.map(x => x / scale))
  } else {
    None
  }
  let xyz = if forward.is_empty() && n != 3 {
    let m = multiply(calibration, color, n)
    let reduction = optional_matrix(a.reduction, b.reduction, c.reduction)
    let to_xyz = if reduction.is_empty() {
      camera_inverse(m, "XYZ to camera")
    } else {
      // DNG p. 102 uses the least-squares inverse to find white xy.
      // RM changes the projection of colors, never that illuminant.
      if !partial {
        source_white = Some(
          multiply(
            camera_inverse(m, "XYZ to camera"),
            neutral.map(v => v / scale),
            n,
          ),
        )
      }
      mul3(
        inverse3(multiply(reduction, m, n), "ReductionMatrix * XYZ to camera"),
        reduction,
      )
    }
    let balanced = to_xyz.mapi((i, x) => x / gains[i % n])
    if n == 2 && display && source_white is Some(target) {
      // Two planes leave one XYZ dimension unobserved. The least-squares
      // projection of a valid illuminant can even have a negative cone
      // response. Restore its missing component in proportion to mean
      // balanced intensity. The residual is in the camera's null space,
      // so both measured responses are preserved and (1, 1) maps to white.
      let projected = multiply(balanced, [1.0, 1.0], 2)
      balanced.mapi((i, x) => x + (target[i / 2] - projected[i / 2]) * 0.5)
    } else {
      balanced
    }
  } else {
    let camera_to_reference = inverse_square(
      calibration, n, "AnalogBalance * CameraCalibration",
    )
    let reference = camera_to_reference.mapi((i, x) => x / gains[i % n])
    if forward.is_empty() {
      mul3(inverse3(color, "ColorMatrix"), reference)
    } else {
      check_forward(forward, n)
      let ref_white = multiply(reference, Array::make(n, 1.0), n)
      check_channels(ref_white, n, "reference camera neutral")
      let balanced = reference.mapi((i, x) => x / ref_white[i / n])
      multiply(forward, balanced, n)
    }
  }
  let matrix = if forward.is_empty() {
    xyz_to_srgb(
      xyz,
      source_white?,
      xyz_to_camera=multiply(calibration, color, n),
    )
  } else {
    xyz_to_srgb(xyz)
  }
  guard matrix.all(x => x.is_finite()) else {
    raise Invalid("non-finite sRGB matrix")
  }
  {
    gains,
    matrix,
    temperature,
    tint,
    profile2_weight,
    profile3_weight,
    dual,
    triple,
  }
}
