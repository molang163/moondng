// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Natural cubic spline through non-uniform linear or HDR-encoded knots.
// Second derivatives vanish at the two ends. DNG 1.7.1 p. 51.
priv struct ProfileCurve {
  x : FixedArray[Double]
  y : FixedArray[Double]
  second : FixedArray[Double]
  bins : FixedArray[Int32]
  hdr : Bool
}

///|
fn Ifd::profile_curve(
  self : Ifd,
  hdr : Bool,
  profile : Int32,
  issues : Array[CompatibilityIssue],
) -> ProfileCurve? raise DngError {
  guard self.entries.get(50940) is Some(at) else { return None }
  fn report(message : String) -> Unit {
    issues.push({ field: profile_field(profile, "ProfileToneCurve"), message, })
  }
  let kind = self.file.short(at + 2)
  guard kind == 11 else {
    report("expected FLOAT, got TIFF type \{kind}, ignored curve")
    return None
  }
  let (_, count, pos) = self.field(50940, [11])
  let n = count / 2
  guard n <= 65536 else {
    report("more than 65536 knots, ignored curve")
    return None
  }
  guard count % 2 == 0 else {
    report("point \{n + 1} is missing y, ignored curve")
    return None
  }
  guard n >= 2 else {
    report("only one point, expected at least two, ignored curve")
    return None
  }
  let x = FixedArray::make(n, 0.0)
  let y = FixedArray::make(n, 0.0)
  for i in 0..<n {
    let a = Float::reinterpret_from_int(self.file.word(pos + 8 * i)).to_double()
    let b = Float::reinterpret_from_int(self.file.word(pos + 8 * i + 4)).to_double()
    guard a.is_finite() && b.is_finite() else {
      report("point \{i + 1} is non-finite, ignored curve")
      return None
    }
    guard a >= 0.0 && a <= 1.0 && b >= 0.0 && b <= 1.0 else {
      report("point \{i + 1} outside [0, 1], ignored curve")
      return None
    }
    guard i == 0 || a > x[i - 1] else {
      report("x does not increase at point \{i + 1}, ignored curve")
      return None
    }
    x[i] = a
    y[i] = b
  }
  // SDK 1.7.1 uses ordered, in-range knots even when a camera does not
  // anchor the spline at the endpoints prescribed by DNG p. 51.
  let first = x[0] != 0.0 || y[0] != 0.0
  let last = !hdr && (x[n - 1] != 1.0 || y[n - 1] != 1.0)
  if first || last {
    let reason = if first && last {
      "point 1 differs from (0, 0) and point \{n} from (1, 1)"
    } else if first {
      "point 1 differs from (0, 0)"
    } else {
      "point \{n} differs from (1, 1)"
    }
    report("\{reason}, using the stored curve")
  }
  // Eliminate the lower diagonal of the spline continuity equations,
  // then back-substitute once. No per-pixel system solve.
  let upper = FixedArray::make(n, 0.0)
  let second = FixedArray::make(n, 0.0)
  for i in 1..<(n - 1) {
    let left = x[i] - x[i - 1]
    let right = x[i + 1] - x[i]
    let pivot = 2.0 * (left + right) - left * upper[i - 1]
    let change = (y[i + 1] - y[i]) / right - (y[i] - y[i - 1]) / left
    upper[i] = right / pivot
    second[i] = (6.0 * change - left * second[i - 1]) / pivot
  }
  for i = n - 2; i > 0; i = i - 1 {
    second[i] -= upper[i] * second[i + 1]
  }
  // Index interval starts, never sampled curve values. The endpoints of
  // each bin bound the original search even for highly clustered knots.
  let bins = if n > 16 {
    let mut k = 0
    FixedArray::makei(257, i => {
      let t = i.to_double() / 256.0
      while k + 2 < n && x[k + 1] <= t {
        k += 1
      }
      k
    })
  } else {
    []
  }
  Some({ x, y, second, hdr, bins, })
}

///|
// On each spline interval the derivative is the secant plus two terms
// bounded by h/3 times the absolute endpoint second derivatives.
fn ProfileCurve::bounded_slope(self : ProfileCurve) -> Bool {
  let last = self.x.length() - 1
  if self.x[0] != 0.0 ||
    self.y[0] != 0.0 ||
    self.x[last] != 1.0 ||
    self.y[last] != 1.0 {
    return false
  }
  for i in 0..<last {
    let h = self.x[i + 1] - self.x[i]
    let slope = (self.y[i + 1] - self.y[i]).abs() / h
    let bend = self.second[i].abs() + self.second[i + 1].abs()
    guard slope + h * bend / 3.0 <= 16.0 else { return false }
  }
  true
}

///|
fn ProfileCurve::value(self : ProfileCurve, t : Double) -> Double {
  let x = self.x
  let y = self.y
  let d = self.second
  let mut left = 0
  let mut right = x.length() - 1
  if t <= x[0] {
    return y[0]
  }
  if t >= x[right] {
    if !self.hdr {
      return y[right]
    }
    let h = x[right] - x[right - 1]
    let slope = (y[right] - y[right - 1]) / h + d[right - 1] * h / 6.0
    return y[right] + slope * (t - x[right])
  }
  // An SDR spline with two knots is the identity on (0, 1).
  if right == 1 && !self.hdr && t > 0.0 {
    return t
  }
  if !self.bins.is_empty() && t > 0.0 {
    // Here t < x[last] <= 1. Scaling by a power of two is exact.
    let i = (t * 256.0).to_int()
    left = self.bins[i]
    right = if t < x[left + 1] { left + 1 } else { self.bins[i + 1] + 1 }
  }
  while right - left > 1 {
    let mid = (right + left) / 2
    if t < x[mid] {
      right = mid
    } else {
      left = mid
    }
  }
  let h = x[right] - x[left]
  let b = (t - x[left]) / h
  let a = 1.0 - b
  let v = a * y[left] +
    b * y[right] +
    h * h / 6.0 * (a * (a * a - 1.0) * d[left] + b * (b * b - 1.0) * d[right])
  if self.hdr {
    v
  } else {
    v.clamp(min=0.0, max=1.0)
  }
}

///|
#inline
fn tone_input(hdr : Bool, v : Double) -> Double {
  if hdr {
    hdr_encode(v.max(0.0))
  } else {
    v.clamp(min=0.0, max=1.0)
  }
}

///|
#inline
fn tone_endpoint(s : Double, curve : ProfileCurve?, v : Double) -> Double {
  // A measured dng_validate 1.7.1 rendering choice, not a DNG requirement.
  // Negative baseline EV scales shadows, with a smooth quadratic return
  // to white from 1/4. Both curves share the same hue interpolation.
  let x = if s < 1.0 {
    let t = if v <= 0.25 { 0.0 } else { (v - 0.25) / 0.75 }
    s * v + (1.0 - s) * t * t
  } else {
    v
  }
  if curve is Some(c) {
    c.value(x)
  } else {
    x
  }
}

///|
// Apply the curve to two endpoints and preserve the intermediate
// component's position between them. This avoids rotating hue.
#inline
fn tone_channels(
  hdr : Bool,
  gain : Double,
  curve : ProfileCurve?,
  r : Double,
  g : Double,
  b : Double,
) -> RGB {
  let r = tone_input(hdr, r)
  let g = tone_input(hdr, g)
  let b = tone_input(hdr, b)
  // Clipped values may include negative zero. Preserve the exact
  // min/max rules for signed zeros and unordered inputs.
  let interior = r > 0.0 && g > 0.0 && b > 0.0
  let low = if interior {
    let lo = if r < g { r } else { g }
    if lo < b {
      lo
    } else {
      b
    }
  } else {
    r.min(g).min(b)
  }
  let high = if interior {
    let hi = if r > g { r } else { g }
    if hi > b {
      hi
    } else {
      b
    }
  } else {
    r.max(g).max(b)
  }
  let a = tone_endpoint(gain, curve, low)
  let slope = if high > low {
    (tone_endpoint(gain, curve, high) - a) / (high - low)
  } else {
    0.0
  }
  let r = a + slope * (r - low)
  let g = a + slope * (g - low)
  let b = a + slope * (b - low)
  if hdr {
    RGB(hdr_decode(r), hdr_decode(g), hdr_decode(b))
  } else {
    RGB(r, g, b)
  }
}

///|
fn ProfileLook::map_tone(
  self : ProfileLook,
  r : Double,
  g : Double,
  b : Double,
) -> RGB {
  tone_channels(self.hdr, self.shadow_gain, self.curve, r, g, b)
}
