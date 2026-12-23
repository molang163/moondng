// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Project a CIE 1960 uv white onto the same locus and normal used by
// manual white balance. Return kelvins and signed tint (3000 × Duv).
fn white_coordinates(u : Double, v : Double) -> (Double, Double) {
  let mut low = 1667.0
  let mut high = 15000.0
  for _ in 0..<48 {
    let k = 0.5 * (low + high)
    let (a, b, nx, ny) = planckian(k)
    if (v - b) * nx > (u - a) * ny {
      low = k
    } else {
      high = k
    }
  }
  let k = 0.5 * (low + high)
  let (a, b, nx, ny) = planckian(k)
  (k, 3000.0 * ((u - a) * nx + (v - b) * ny))
}

///|
fn xy_uv(x : Double, y : Double) -> (Double, Double) {
  let d = 3.0 - 2.0 * x + 12.0 * y
  (4.0 * x / d, 6.0 * y / d)
}

///|
fn Profile::kelvin(self : Profile) -> Double {
  if self.illuminant == 255 && self.illuminant_xy is [x, y] {
    let (u, v) = xy_uv(x, y)
    white_coordinates(u, v).0
  } else {
    illuminant_temperature(self.illuminant)
  }
}

///|
// Use standard whites when defined. Other EXIF categories are broad
// temperature bands; use their nominal point on the Planckian locus.
fn Profile::white_uv(self : Profile) -> (Double, Double) raise DngError {
  match self.illuminant {
    255 => {
      guard self.illuminant_xy is [x, y] && x > 0.0 && y > 0.0 && x + y < 1.0 else {
        raise Invalid("missing or invalid custom illuminant white")
      }
      xy_uv(x, y)
    }
    17 => xy_uv(0.44757, 0.40745)
    18 => xy_uv(0.34842, 0.35161)
    19 => xy_uv(0.31006, 0.31616)
    20 => xy_uv(0.33242, 0.34743)
    21 => xy_uv(0.31270, 0.32900)
    22 => xy_uv(0.29902, 0.31485)
    23 => xy_uv(0.34567, 0.35850)
    _ => {
      let k = self.kelvin()
      guard k > 0.0 else { raise Invalid("unknown triple calibration white") }
      let (u, v, _, _) = planckian(k)
      (u, v)
    }
  }
}

///|
fn calibration_points(
  a : Profile,
  b : Profile,
  c : Profile,
) -> Array[(Double, Double)] raise DngError {
  let whites = [a.white_uv(), b.white_uv(), c.white_uv()]
  guard whites[0] != whites[1] &&
    whites[1] != whites[2] &&
    whites[2] != whites[0] else {
    raise Invalid("three calibration whites must be distinct")
  }
  whites.map(p => white_coordinates(p.0, p.1))
}

///|
// DNG 1.7.1 pp. 100–101 mandates reciprocal CCT for pairs, but leaves
// interpolation of three lights to the reader. Use inverse distance in
// (mired, 10000 * Duv), with a smooth cutoff for remote calibrations.
// The falloff is an empirical fit to independent dng_validate renders.
fn three_weights(
  points : Array[(Double, Double)],
  k : Double,
  tint : Double,
) -> (Double, Double) {
  let w = [0.0, 0.0, 0.0]
  let mut sum = 0.0
  for i, point in points {
    let d = 1.0e6 / k - 1.0e6 / point.0
    let t = (tint - point.1) * (10.0 / 3.0)
    let r2 = d * d + t * t
    if r2 < 1.0e-18 {
      return match i {
        0 => (0.0, 0.0)
        1 => (1.0, 0.0)
        _ => (0.0, 1.0)
      }
    }
    w[i] = @math.pow(r2, -0.75)
    sum += w[i]
  }
  let mut total = 0.0
  for i in 0..<3 {
    w[i] = @math.pow((w[i] / sum - 1.0 / 9.0).max(0.0), 1.63)
    total += w[i]
  }
  (w[1] / total, w[2] / total)
}

///|
// Endpoints are exact. Avoid indexing missing matrices when single
// calibration fallback is used for a partially populated pair.
fn mix_calibrations(
  a : Array[Double],
  b : Array[Double],
  c : Array[Double],
  w2 : Double,
  w3 : Double,
) -> Array[Double] {
  if w3 == 0.0 {
    return blend_matrix(a, b, w2)
  }
  if w3 == 1.0 {
    return c
  }
  a.mapi((i, x) => x + w2 * (b[i] - x) + w3 * (c[i] - x))
}

///|
fn triple_balance(
  camera : Camera,
  temperature : Double?,
  tint : Double,
  points : Array[(Double, Double)],
  matrix : (Double, Double) -> Array[Double],
) -> (Double, Double, Array[Double], Array[Double]?, Double, Double) raise DngError {
  check_white_options(temperature, tint)
  let n = camera.analog.length()
  let (u, v) = if temperature is Some(k) {
    let (u, v, _, _) = planckian(k)
    (u, v)
  } else if camera.neutral.is_empty() {
    guard camera.white_xy is [x, y] else {
      raise Unsupported("missing AsShotNeutral or AsShotWhiteXY")
    }
    guard x > 0.0 && y > 0.0 && x + y < 1.0 else {
      raise Invalid("invalid AsShotWhiteXY chromaticity")
    }
    xy_uv(x, y)
  } else {
    guard camera.white_xy.is_empty() else {
      raise Invalid("conflicting as-shot white balance tags")
    }
    check_channels(camera.neutral, n, "AsShotNeutral")
    // DNG p. 102: use the inverse of AB * CC * CM, not a forward
    // or reduction matrix. Damping prevents alternating estimates.
    let mut u = 0.2092
    let mut v = 0.3254
    let mut converged = false
    let mut step = 0.65
    let mut last_u = 0.0
    let mut last_v = 0.0
    for _ in 0..<160 {
      let (k, t) = white_coordinates(u, v)
      let (w2, w3) = three_weights(points, k, t)
      let xyz = multiply(
        camera_inverse(matrix(w2, w3), "XYZ to camera"),
        camera.neutral,
        n,
      )
      let d = xyz[0] + 15.0 * xyz[1] + 3.0 * xyz[2]
      guard d > 0.0 && d.is_finite() else {
        raise Invalid("invalid camera white projection")
      }
      let du = 4.0 * xyz[0] / d - u
      let dv = 6.0 * xyz[1] / d - v
      let residual = du.abs() + dv.abs()
      if residual < 1.0e-12 {
        check_positive3(xyz, "white point XYZ")
        converged = true
        break
      }
      // When close calibration whites give a steep change of weights,
      // two successive corrections may point in opposite directions
      // and barely shrink. Reduce the step on these oscillations.
      if du * last_u + dv * last_v < 0.0 &&
        residual > 0.5 * (last_u.abs() + last_v.abs()) {
        step = (step * 0.5).max(0.025)
      }
      last_u = du
      last_v = dv
      u += step * du
      v += step * dv
    }
    guard converged else {
      raise Invalid("triple-illuminant white did not converge")
    }
    (u, v)
  }
  let (k, shot) = match temperature {
    Some(k) => (k, 0.0)
    None => white_coordinates(u, v)
  }
  let (_, _, nx, ny) = planckian(k)
  let u = u + nx * tint / 3000.0
  let v = v + ny * tint / 3000.0
  let (w2, w3) = three_weights(points, k, shot + tint)
  let (neutral, white) = if temperature is None &&
    tint == 0.0 &&
    !camera.neutral.is_empty() {
    (camera.neutral, None)
  } else {
    let x = 1.5 * u / v
    let z = (6.0 / v - x - 15.0) / 3.0
    guard x > 0.0 && z > 0.0 else {
      raise InvalidOption("impossible white point")
    }
    let xyz = [x, 1.0, z]
    let values = mul3(matrix(w2, w3), xyz)
    check_channels(values, n, "camera neutral")
    (values, Some(xyz))
  }
  (k, shot + tint, neutral, white, w2, w3)
}
