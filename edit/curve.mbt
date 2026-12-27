// SPDX-License-Identifier: Apache-2.0

///|
/// A smooth curve that never overshoots between adjacent control points, using
/// Fritsch and Carlson's monotone cubic interpolation (1980). It stays flat
/// beyond the endpoints and leaves inputs unchanged with fewer than two
/// points.
///
/// ```mbt check
/// test {
///   let identity : @edit.Spline = @edit.Spline::new([])
///   assert_eq(identity.at(0.4), 0.4)
/// }
/// ```
struct Spline {
  points : Array[Point]
  slopes : Array[Double]
}

///|
/// Build a curve from control points in strictly increasing order of `x`. The
/// curve keeps a copy of the points.
///
/// ```mbt check
/// test {
///   let fade = @edit.Spline::new([{ x: 0.0, y: 0.25, }, { x: 1.0, y: 1.0, }])
///   assert_eq(fade.at(0.5), 0.625)
/// }
/// ```
pub fn Spline::new(points : Array[Point]) -> Spline {
  let n = points.length()
  if n < 2 {
    return { points: [], slopes: [], }
  }
  let steps = Array::makei(n - 1, i => {
    (points[i + 1].y - points[i].y) / (points[i + 1].x - points[i].x)
  })
  let slopes = Array::makei(n, i => {
    if i == 0 {
      steps[0]
    } else if i == n - 1 {
      steps[n - 2]
    } else if steps[i - 1] * steps[i] <= 0.0 {
      0.0
    } else {
      (steps[i - 1] + steps[i]) * 0.5
    }
  })
  for i, step in steps {
    if step == 0.0 {
      slopes[i] = 0.0
      slopes[i + 1] = 0.0
      continue
    }
    let a = slopes[i] / step
    let b = slopes[i + 1] / step
    let size = (a * a + b * b).sqrt()
    if size > 3.0 {
      slopes[i] = 3.0 * a / size * step
      slopes[i + 1] = 3.0 * b / size * step
    }
  }
  { points: points.copy(), slopes, }
}

///|
/// Evaluate the curve at `x`, using the nearest endpoint value outside the
/// control points' range.
///
/// ```mbt check
/// test {
///   let curve = @edit.Spline::new([{ x: 0.25, y: 0.0, }, { x: 0.75, y: 1.0, }])
///   assert_eq(curve.at(0.9), 1.0)
/// }
/// ```
pub fn Spline::at(self : Spline, x : Double) -> Double {
  let points = self.points
  let n = points.length()
  if n == 0 {
    return x
  }
  if x <= points[0].x {
    return points[0].y
  }
  let mut i = 0
  while i + 1 < n && points[i + 1].x <= x {
    i += 1
  }
  if i + 1 >= n {
    return points[n - 1].y
  }
  let p = points[i]
  let q = points[i + 1]
  let h = q.x - p.x
  let t = (x - p.x) / h
  let u = 1.0 - t
  (1.0 + 2.0 * t) * u * u * p.y +
  t * u * u * h * self.slopes[i] +
  t * t * (3.0 - 2.0 * t) * q.y -
  t * t * u * h * self.slopes[i + 1]
}

///|
/// An S-curve on display code values with fixed ends, steepest at one half.
/// Negative amounts flatten the middle instead.
fn contrast(v : Double, amount : Double) -> Double {
  let k = if amount > 0.0 { 0.75 } else { 0.5 }
  v - k * amount * @math.sin(2.0 * @math.PI * v) / (2.0 * @math.PI)
}

///|
/// Move the darkest tones only. Negative amounts clip them to black and
/// positive amounts fade them, reaching code value 0.13 at black.
fn blacks(v : Double, amount : Double) -> Double {
  (v + 0.13 * amount * @math.exp(-v / 0.16)).max(0.0)
}

///|
/// Display-linear input to display-linear output for all channels together,
/// or None without any change.
fn Edits::master_curve(self : Edits) -> ToneTable? {
  if self.contrast == 0.0 && self.blacks == 0.0 && self.curve.is_empty() {
    return None
  }
  let spline = Spline::new(self.curve)
  let c = self.contrast / 100.0
  let b = self.blacks / 100.0
  Some(
    ToneTable::new(x => {
      let v = blacks(contrast(srgb_encode(x), c), b)
      srgb_decode(spline.at(v.min(1.0)).clamp(min=0.0, max=1.0))
    }),
  )
}

///|
fn channel_curve(points : Array[Point]) -> ToneTable {
  let spline = Spline::new(points)
  ToneTable::new(x => {
    srgb_decode(spline.at(srgb_encode(x)).clamp(min=0.0, max=1.0))
  })
}

///|
/// Apply one curve to the largest and smallest channel and keep the middle
/// one at its relative place, which preserves the hue. Results are in [0, 1].
fn ToneTable::map_rgb(
  self : ToneTable,
  row : FixedArray[Float],
  count : Int32,
) -> Unit {
  for p in 0..<count {
    let i = p * 3
    let r = row[i]
    let g = row[i + 1]
    let b = row[i + 2]
    let high = if r > g {
      if r > b {
        r
      } else {
        b
      }
    } else if g > b {
      g
    } else {
      b
    }
    let low = if r < g {
      if r < b {
        r
      } else {
        b
      }
    } else if g < b {
      g
    } else {
      b
    }
    let top = self.at(high)
    if high == low {
      row[i] = top
      row[i + 1] = top
      row[i + 2] = top
      continue
    }
    let bottom = self.at(low)
    let k = (top - bottom) / (high - low)
    row[i] = bottom + (r - low) * k
    row[i + 1] = bottom + (g - low) * k
    row[i + 2] = bottom + (b - low) * k
  }
}
