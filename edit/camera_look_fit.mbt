// SPDX-License-Identifier: Apache-2.0

///|
/// One unit per typical adjustment, so the solver can prefer small changes
/// across sliders with different scales. Color temperature uses reciprocal
/// megakelvin. Equally spaced curve points can move by at most 0.08 each,
/// leaving the whole spline increasing even at opposite extremes.
fn look_edits(
  v : FixedArray[Double],
  shot : (Double, Double)?,
  regional~ : Bool,
) -> Edits {
  let plain = Edits::new()
  let (temperature, tint) = match shot {
    Some((k, t)) if v[5].abs() >= 0.04 || v[6].abs() >= 0.04 => {
      let mired = (1.0e6 / k - 18.0 * v[5]).max(1.0)
      let value = (1.0e6 / mired).round().clamp(min=2000.0, max=15000.0)
      (Some(value), (t + 12.0 * v[6]).round().clamp(min=-150.0, max=150.0))
    }
    _ => (None, 0.0)
  }
  let zones = if shot is Some(_) { 7 } else { 5 }
  let start = if regional { zones + 2 } else { zones }
  let curve : Array[Point] = []
  if v.length() > start {
    curve.push({ x: 0.0, y: 0.0, })
    for i in 0..<4 {
      let x = (i + 1).to_double() / 5.0
      let y = (1000.0 * x + 40.0 * v[start + i]).round() / 1000.0
      curve.push({ x, y, })
    }
    curve.push({ x: 1.0, y: 1.0, })
  }
  {
    ..plain,
    temperature,
    tint,
    exposure: (80.0 * v[0]).round() / 100.0,
    brightness: (16.0 * v[1]).round(),
    contrast: (32.0 * v[2]).round(),
    highlights: if regional {
      (48.0 * v[zones]).round()
    } else {
      0.0
    },
    shadows: if regional {
      (42.0 * v[zones + 1]).round()
    } else {
      0.0
    },
    blacks: (22.0 * v[3]).round(),
    saturation: (30.0 * v[4]).round(),
    curve,
  }
}

///|
/// Look at the ends of the lightness range separately. A well-matched sky
/// can otherwise hide a foreground that is still several L* units off.
fn look_zone_error(
  source : FixedArray[LookPatch],
  pixels : FixedArray[LookPatch],
  target : FixedArray[LookPatch],
  holdout~ : Bool,
) -> Double {
  let mut dark = 0.0
  let mut bright = 0.0
  let mut low = 0
  let mut high = 0
  for i, p in source {
    if look_holdout(i) != holdout {
      continue
    }
    let error = (pixels[i].l - target[i].l).abs()
    if p.l < 34.0 {
      dark += error
      low += 1
    } else if p.l > 55.0 {
      bright += error
      high += 1
    }
  }
  let minimum = if holdout { 5 } else { 15 }
  (dark / low.max(minimum).to_double()).max(
    bright / high.max(minimum).to_double(),
  )
}

///|
/// A cast that changes with brightness may survive a global white balance.
/// Two small offsets per channel keep all three curves strictly increasing.
fn look_channels(base : Edits, v : FixedArray[Double]) -> Edits {
  fn channel(j : Int32) -> Array[Point] {
    let low = (36.0 * v[j]).round()
    let mid = (45.0 * v[j + 1]).round()
    if low.abs().max(mid.abs()) < 3.0 {
      return []
    }
    [
      { x: 0.0, y: 0.0, },
      { x: 0.2, y: (200.0 + low) / 1000.0, },
      { x: 0.55, y: (550.0 + mid) / 1000.0, },
      { x: 1.0, y: 1.0, },
    ]
  }
  {
    ..base,
    red_curve: channel(0),
    green_curve: channel(2),
    blue_curve: channel(4),
  }
}

///|
/// In a night shot, large areas of almost black pixels would otherwise
/// determine the white balance and the color of the light source.
fn LookPatch::weight(self : LookPatch) -> Double {
  let light = self.l / 85.0
  0.25 + 2.0 * light * light
}

///|
/// Keep one quarter of the patches out of the normal equations. The same
/// patches then check the benefit of the final rounded slider values.
fn look_holdout(p : Int32) -> Bool {
  (p + p / LOOK_GRID * 2) % 4 == 0
}

///|
fn look_error(
  pixels : FixedArray[LookPatch],
  target : FixedArray[LookPatch],
  holdout~ : Bool = false,
  weighted~ : Bool = true,
) -> Double {
  let mut error = 0.0
  let mut total = 0.0
  for p, color in pixels {
    if look_holdout(p) == holdout {
      let d = color.minus(target[p])
      let weight = if weighted { target[p].weight() } else { 1.0 }
      error += weight * d.dot(d).sqrt()
      total += weight
    }
  }
  error / total
}

///|
/// A damped least-squares step. A small diagonal both keeps the system
/// positive definite and discourages large, cancelling edits. Patches with
/// large residuals (motion, lens warps, local tone mapping) get less weight.
fn look_step(
  v : FixedArray[Double],
  pixels : FixedArray[LookPatch],
  target : FixedArray[LookPatch],
  slopes : FixedArray[FixedArray[LookPatch]],
) -> FixedArray[Double] {
  let n = v.length()
  let a = FixedArray::makei(n, _ => FixedArray::make(n, 0.0))
  let b = FixedArray::make(n, 0.0)
  let mut total = 0.0
  for p, color in pixels {
    if look_holdout(p) {
      continue
    }
    let d = target[p].minus(color)
    let weight = target[p].weight() / (1.0 + d.dot(d) / 64.0).sqrt()
    total += weight
    for i in 0..<n {
      let col = slopes[i][p]
      b[i] += weight * col.dot(d)
      for j in 0..<(i + 1) {
        a[i][j] += weight * col.dot(slopes[j][p])
      }
    }
  }
  for i in 0..<n {
    a[i][i] += total * 0.8
    b[i] -= total * 0.3 * v[i]
    for j in 0..<i {
      a[j][i] = a[i][j]
    }
  }
  look_solve(a, b)
}

///|
/// Elimination in place on the positive definite normal equations.
fn look_solve(
  a : FixedArray[FixedArray[Double]],
  b : FixedArray[Double],
) -> FixedArray[Double] {
  let n = b.length()
  for i in 0..<n {
    for j in (i + 1)..<n {
      let factor = a[j][i] / a[i][i]
      b[j] -= factor * b[i]
      for k in (i + 1)..<n {
        a[j][k] -= factor * a[i][k]
      }
    }
  }
  for i = n - 1; i >= 0; i = i - 1 {
    for j in (i + 1)..<n {
      b[i] -= a[i][j] * b[j]
    }
    b[i] /= a[i][i]
  }
  b
}

///|
/// Differentiate the actual renderer so camera matrices, profile looks,
/// clipping and the display curve participate in the fit.
fn look_fit(
  initial : FixedArray[Double],
  start : FixedArray[LookPatch],
  target : FixedArray[LookPatch],
  render : (FixedArray[Double]) -> FixedArray[LookPatch]?,
  rounds : Int32,
  negative~ : Int32 = -1,
  common? : FixedArray[FixedArray[LookPatch]?],
  curve~ : Bool = false,
) -> (FixedArray[Double], FixedArray[LookPatch]) {
  let mut v = initial
  let mut pixels = start
  let mut error = look_error(start, target)
  // Probe the display-space sliders together, before changing the
  // scene-linear exposure, regional edits or white balance.
  let n = v.length()
  let order = if curve {
    [n - 4, n - 3, n - 2, n - 1, 2, 3, 4, 0, 1]
  } else {
    [2, 3, 4, 0, 1]
  }
  for i in 5..<(if curve { n - 4 } else { n }) {
    order.push(i)
  }
  for round in 0..<rounds {
    let slopes = FixedArray::make(v.length(), pixels)
    for i in order {
      if round == 0 &&
        common is Some(first) &&
        i < first.length() &&
        first[i] is Some(column) {
        slopes[i] = column
        continue
      }
      let trial = v.copy()
      let h = if v[i] > 0.0 || (i == negative && v[i] == 0.0) {
        -0.2
      } else {
        0.2
      }
      trial[i] += h
      let probe = render(trial).unwrap_or(pixels)
      slopes[i] = FixedArray::makei(pixels.length(), p => {
        let d = probe[p].minus(pixels[p])
        LookPatch::{ l: d.l / h, a: d.a / h, b: d.b / h, }
      })
      if round == 0 && common is Some(first) && i < first.length() {
        first[i] = Some(slopes[i])
      }
    }
    let step = look_step(v, pixels, target, slopes)
    let previous = error
    for scale in [1.0, 0.5] {
      let trial = FixedArray::makei(v.length(), i => {
        (v[i] + scale * step[i]).clamp(min=-2.0, max=2.0)
      })
      guard render(trial) is Some(image) else { continue }
      let next = look_error(image, target)
      if next < error {
        pixels = image
        v = trial
        error = next
        break
      }
    }
    if previous - error < 0.03 {
      break
    }
  }
  (v, pixels)
}
