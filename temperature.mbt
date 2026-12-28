// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Nominal kelvins for EXIF LightSource. Fluorescent subtypes use the
/// midpoints of the ranges in CIPA DC-X010-2017. Zero means no usable CCT,
/// e.g. Unknown or Other (which needs a separate IlluminantData tag).
fn illuminant_temperature(light : Int32) -> Double {
  match light {
    1 | 4 | 9 | 20 => 5500.0
    // EXIF 2 does not specify a subtype. Approximate cool-white fluorescent.
    2 => 4200.0
    3 | 17 => 2856.0
    10 | 21 => 6500.0
    11 | 22 => 7500.0
    12 => 6400.0
    13 => 5050.0
    14 => 4150.0
    15 => 3525.0
    16 => 2925.0
    18 => 4874.0
    19 => 6774.0
    23 => 5000.0
    24 => 3200.0
    _ => 0.0
  }
}

///|
/// Krystek (1985), doi:10.1002/col.5080100109, equations 9 and 10.
/// Return the CIE 1960 (u,v) of a black body and the unit normal pointing
/// towards green. Its dot product with a displacement gives signed Duv.
fn planckian(t : Double) -> (Double, Double, Double, Double) {
  fn component(
    a : Double,
    b : Double,
    c : Double,
    d : Double,
    e : Double,
  ) -> (Double, Double) {
    let denominator = 1.0 + t * (d + t * e)
    let value = (a + t * (b + t * c)) / denominator
    let slope = (b + 2.0 * c * t - value * (d + 2.0 * e * t)) / denominator
    (value, slope)
  }

  let (u, du) = component(
    0.860117757, 1.54118254e-4, 1.28641212e-7, 8.42420235e-4, 7.08145163e-7,
  )
  let (v, dv) = component(
    0.317398726, 4.22806245e-5, 4.20481691e-8, -2.89741816e-5, 1.61456053e-7,
  )
  let speed = (du * du + dv * dv).sqrt()
  (u, v, dv / speed, -du / speed)
}

///|
fn check_white_options(
  temperature : Double?,
  tint : Double,
) -> Unit raise DngError {
  guard tint >= -150.0 && tint <= 150.0 else {
    raise InvalidOption("tint must be between -150 and +150")
  }
  if temperature is Some(k) {
    guard k >= 1667.0 && k <= 15000.0 else {
      raise InvalidOption("temperature must be between 1667 and 15000 K")
    }
  }
}

///|
fn check_manual_neutral(values : Array[Double]) -> Unit raise DngError {
  guard values.all(x => x > 0.0 && x.is_finite()) else {
    raise InvalidOption("temperature and tint are outside this camera's range")
  }
}

///|
// DNG p. 36 allows both as-shot tags to be absent. Use the D55 fallback
// observed in dng_validate 1.7.1 without inventing a tag in the metadata.
fn Camera::shot_xy(self : Camera) -> (Double, Double) raise DngError {
  match self.white_xy {
    [] => (0.3324, 0.3474)
    [x, y] if x > 0.0 && y > 0.0 && x + y < 1.0 => (x, y)
    _ => raise Invalid("invalid AsShotWhiteXY chromaticity")
  }
}

///|
fn Camera::check_neutral(self : Camera) -> Unit raise DngError {
  guard self.neutral.length() == self.analog.length() &&
    self.neutral.all(x => x.is_finite() && x >= 0.0) &&
    self.neutral.any(x => x > 0.0) else {
    raise Invalid("invalid AsShotNeutral")
  }
}

///|
// A partial neutral may project outside the physical xy triangle. Match
// the SDK's XYZ to xy round trip before deriving camera gains. Preserve
// the exact response of a fully measured neutral.
fn Camera::neutral_xyz(
  self : Camera,
  matrix : Array[Double],
) -> Array[Double] raise DngError {
  let xyz = multiply(
    camera_inverse(matrix, "XYZ to camera"),
    self.neutral,
    self.analog.length(),
  )
  guard self.neutral.contains(0.0) else { return xyz }
  let sum = xyz[0] + xyz[1] + xyz[2]
  let (x, y) = if sum > 0.0 {
    (
      (xyz[0] / sum).clamp(min=0.000001, max=0.999999),
      (xyz[1] / sum).clamp(min=0.000001, max=0.999999),
    )
  } else {
    (0.34567, 0.35850)
  }
  let scale = (0.999999 / (x + y)).min(1.0)
  [x / y, 1.0, (1.0 - scale * (x + y)) / (scale * y)]
}

///|
/// DNG 1.7.1 pp. 101–102. At each candidate temperature, invert the
/// interpolated XYZ-to-camera matrix on the measured neutral. Bisect until
/// the resulting chromaticity lies on that temperature's normal to the
/// Planckian locus. A directly supplied white xy needs no matrix inversion.
fn white_balance(
  camera : Camera,
  temperature : Double?,
  tint : Double,
  xyz_to_camera : (Double) -> Array[Double],
  direct_forward~ : Bool,
) -> (Double, Double, Array[Double], Array[Double]?) raise DngError {
  check_white_options(temperature, tint)
  fn adjusted_neutral(
    k : Double,
    u : Double,
    v : Double,
  ) -> (Array[Double], Array[Double]?) raise DngError {
    let (_, _, nx, ny) = planckian(k)
    let u = u + nx * tint / 3000.0
    let v = v + ny * tint / 3000.0
    let x = 1.5 * u / v
    let z = (6.0 / v - x - 15.0) / 3.0
    guard x > 0.0 && z > 0.0 else {
      raise InvalidOption("temperature and tint give an impossible white point")
    }
    let xyz = [x, 1.0, z]
    let neutral = mul3(xyz_to_camera(k), xyz)
    check_manual_neutral(neutral)
    (neutral, Some(xyz))
  }

  if temperature is Some(k) {
    let (u, v, _, _) = planckian(k)
    let (neutral, xyz) = adjusted_neutral(k, u, v)
    return (k, tint, neutral, xyz)
  }
  let white = if !camera.neutral.is_empty() {
    guard camera.white_xy.is_empty() else {
      raise Invalid("AsShotNeutral and AsShotWhiteXY are mutually exclusive")
    }
    camera.check_neutral()
    None
  } else {
    let (x, y) = camera.shot_xy()
    Some([x / y, 1.0, (1.0 - x - y) / y])
  }
  fn xyz_at(k : Double) -> Array[Double] raise DngError {
    match white {
      Some(xyz) => xyz
      None => camera.neutral_xyz(xyz_to_camera(k))
    }
  }

  // A single ForwardMatrix needs only the measured camera neutral (p. 103).
  // A two-plane pseudoinverse may give no physical white to report as CCT.
  if direct_forward &&
    tint == 0.0 &&
    white is None &&
    !xyz_at(0.0).all(v => v.is_finite() && v > 0.0) {
    return (0.0, 0.0, camera.neutral, None)
  }

  fn uv(xyz : Array[Double]) -> (Double, Double) raise DngError {
    let denominator = xyz[0] + 15.0 * xyz[1] + 3.0 * xyz[2]
    guard denominator > 0.0 && denominator.is_finite() else {
      raise Invalid("cannot project the camera white point into CIE uv")
    }
    (4.0 * (xyz[0] / denominator), 6.0 * (xyz[1] / denominator))
  }

  let mut low = 1667.0
  let mut high = 15000.0
  // A fixed bound is deterministic and also clamps out-of-range estimates.
  for _ in 0..<48 {
    let k = (low + high) * 0.5
    let (u, v) = uv(xyz_at(k))
    let (u0, v0, nx, ny) = planckian(k)
    // The tangent for increasing kelvins is (-ny, nx).
    if (v - v0) * nx > (u - u0) * ny {
      low = k
    } else {
      high = k
    }
  }
  let k = (low + high) * 0.5
  // A provisional daylight matrix can give negative Z for a warm neutral.
  // Require a physical XYZ only at the solved temperature.
  let xyz = xyz_at(k)
  check_positive3(xyz, "white point XYZ")
  let (u, v) = uv(xyz)
  let (u0, v0, nx, ny) = planckian(k)
  let shot_tint = 3000.0 * ((u - u0) * nx + (v - v0) * ny)
  let (neutral, selected) = if tint != 0.0 {
    adjusted_neutral(k, u, v)
  } else if white is Some(xyz) {
    let result = mul3(xyz_to_camera(k), xyz)
    check_channels(
      result,
      camera.analog.length(),
      "camera neutral from AsShotWhiteXY",
    )
    (result, white)
  } else {
    // Keep the exact as-shot gains, even for an out-of-range estimate.
    (camera.neutral, None)
  }
  (k, shot_tint + tint, neutral, selected)
}
