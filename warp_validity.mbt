// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DNG 1.7.1, pp. 107, 109 and 120–121. Work on intervals of radius,
// not a grid of image points. Even a fold smaller than one pixel matters.
//
// Write a polynomial in the Bernstein basis on [a,b] by successively
// multiplying by (1-t)*a + t*b. The curve is a convex combination of
// these ordinates. Subtract the chord and bound the remaining curvature
// to obtain affine lower and upper bounds at the two ends.
fn radial_bounds(v : FixedArray[Double]) -> (Double, Double, Double, Double) {
  let n = v.length() - 1
  let mut low = 0.0
  let mut high = 0.0
  let mut floor = v[0].min(v[n])
  for i in 1..<n {
    let t = i.to_double() / n.to_double()
    let delta = v[i] - ((1.0 - t) * v[0] + t * v[n])
    low = low.min(delta)
    high = high.max(delta)
    floor = floor.min(v[i])
  }
  // For steep positive curves the whole control hull can give a
  // tighter lower bound than the shifted chord near its lower end.
  if v[0].min(v[n]) + low <= 0.0 && floor > 0.0 {
    (floor, floor, v[0] + high, v[n] + high)
  } else {
    (v[0] + low, v[n] + low, v[0] + high, v[n] + high)
  }
}

///|
// Compute f and r*f' together. If a Horner step is g=c+r*f, then
// r*g'=r*f+r*(r*f'). Keep the original radius and evaluation order at
// the endpoints: re-scaling coefficients can hide a zero divisor.
fn radial_controls(
  coefficients : FixedArray[Double],
  a : Double,
  b : Double,
  reciprocal : Bool,
) -> (FixedArray[Double], FixedArray[Double]) {
  let n = coefficients.length() - 1
  let f = FixedArray::make(n + 1, 0.0)
  let d = FixedArray::make(n + 1, 0.0)
  f[0] = coefficients[n]
  for i in 1..<=n {
    let c = coefficients[n - i]
    for j = i; j >= 0; j = j - 1 {
      let t = j.to_double() / i.to_double()
      let x = (1.0 - t) * a
      let y = t * b
      let product = x * f[j] + (if j > 0 { y * f[j - 1] } else { 0.0 })
      d[j] = product + (x * d[j] + (if j > 0 { y * d[j - 1] } else { 0.0 }))
      f[j] = c + product
    }
  }
  for i in 0..<=n {
    d[i] = if reciprocal { f[i] - d[i] } else { f[i] + d[i] }
  }
  (f, d)
}

///|
// A quadrant relative to the optical center, reflected to [0,w]×[0,h].
// tx,ty are the corresponding signed tangential coefficients.
priv struct WarpSector {
  w : Double
  h : Double
  tx : Double
  ty : Double
  norm : Double
}

///|
// The intersection of a circle with the quadrant is an arc. Where an
// end of the arc runs along an image edge c, sqrt(r²-c²) is concave.
// The chord bounds it below and the right tangent bounds it above.
fn arc_end(
  c : Double,
  x : Double,
  y : Double,
  a : Double,
  b : Double,
) -> (Double, Double, Double, Double) {
  if b <= c {
    return (x * a, x * b, x * a, x * b)
  }
  if c == 0.0 {
    return (y * a, y * b, y * a, y * b)
  }
  let norm = ((b - c) * (b + c)).sqrt()
  let left = c * x + y * ((a - c) * (a + c)).sqrt()
  let right = c * x + y * norm
  let upper = c * x + y * (norm + (a - b) * b / norm)
  (left.min(upper), right, left.max(upper), right)
}

///|
// In the radial/tangential basis the symmetric Jacobian has diagonal
// (d+6p,s+2p) and off-diagonal 2q, where p=tx*x+ty*y, p²+q²=(r|t|)².
// d and s are lower bounds for the radial derivative and scale.
priv struct WarpJacobian {
  d : Double
  s : Double
  tr : Double
  lo : Double
  hi : Double
}

///|
// Each cross product is homogeneous in each endpoint separately.
// Normalize before multiplying to keep small or large scales in range.
fn WarpJacobian::new(
  d : Double,
  s : Double,
  tr : Double,
  lo : Double,
  hi : Double,
) -> WarpJacobian {
  let m = d.abs().max(s.abs()).max(tr)
  { d: d / m, s: s / m, tr: tr / m, lo: lo / m, hi: hi / m, }
}

///|
// The symmetric bilinear form of the determinant. At equal arguments
// this is exactly (d+6p)(s+2p)-4q².
fn WarpJacobian::cross(
  a : WarpJacobian,
  p : Double,
  b : WarpJacobian,
  q : Double,
) -> Double {
  0.5 * ((a.d + 6 * p) * (b.s + 2 * q) + (b.d + 6 * q) * (a.s + 2 * p)) -
  4.0 * (a.tr * b.tr - p * q)
}

///|
// With affine bounds for d,s,p, the determinant is quadratic in radius
// and in the fraction across p's range. Check each radial Bernstein
// coefficient for positivity on that whole fraction interval.
fn WarpJacobian::positive(a : WarpJacobian, b : WarpJacobian) -> Bool {
  let left = a.cross(a.lo, b, b.lo)
  let right = a.cross(a.hi, b, b.hi)
  let mid = (a.cross(a.lo, b, b.hi) + a.cross(a.hi, b, b.lo)) * 0.5
  left > 0.0 && right > 0.0 && mid > -(left.sqrt() * right.sqrt())
}

///|
fn WarpJacobian::increasing(self : WarpJacobian) -> Bool {
  self.d + 6.0 * self.lo > 0.0 &&
  self.s + 2.0 * self.lo > 0.0 &&
  self.positive(self)
}

///|
fn all_directions(d : Double, s : Double, tr : Double) -> Bool {
  WarpJacobian::new(d, s, tr, -tr, tr).increasing()
}

///|
fn WarpSector::increasing(
  self : WarpSector,
  a : Double,
  b : Double,
  s0 : Double,
  s1 : Double,
  d0 : Double,
  d1 : Double,
) -> Bool {
  let { w, h, tx, ty, norm, } = self
  // For each fixed angle the lower matrix is affine in radius.
  // If both ends work at every angle, convexity suffices.
  if all_directions(d0, s0, a * norm) && all_directions(d1, s1, b * norm) {
    return true
  }
  let (l0, l1, u0, u1) = arc_end(w, tx, ty, a, b)
  let (m0, m1, v0, v1) = arc_end(h, ty, tx, a, b)
  // Besides the arc ends, p can only be extreme in direction ±t.
  let along = tx.abs() * a <= w * norm && ty.abs() * a <= h * norm
  let low = along && tx <= 0.0 && ty <= 0.0
  let high = along && tx >= 0.0 && ty >= 0.0
  let first = WarpJacobian::new(
    d0,
    s0,
    a * norm,
    if low {
      -a * norm
    } else {
      l0.min(m0)
    },
    if high {
      a * norm
    } else {
      u0.max(v0)
    },
  )
  let last = WarpJacobian::new(
    d1,
    s1,
    b * norm,
    if low {
      -b * norm
    } else {
      l1.min(m1)
    },
    if high {
      b * norm
    } else {
      u1.max(v1)
    },
  )
  first.increasing() && last.increasing() && first.positive(last)
}

///|
// For division, s=1/f and d=(f-r*f')/f². Both reciprocal functions
// are convex for f>0. Their midpoint tangents give lower bounds on
// the upper chord of f. The product with the derivative numerator
// is quadratic, so one more chord correction suffices.
fn reciprocal_bounds(
  a : Double,
  b : Double,
  x : Double,
  y : Double,
) -> (Double, Double, Double, Double) {
  let mid = 0.5 * a + 0.5 * b
  let u = 2.0 - a / mid
  let v = 2.0 - b / mid
  let d0 = x / mid
  let d1 = y / mid
  let slack = ((d0 - d1) * (v - u) * 0.5).min(0.0)
  (
    u / mid,
    v / mid,
    (d0 * (2 * u - 1) + slack) / mid,
    (d1 * (2 * v - 1) + slack) / mid,
  )
}

///|
fn valid_warp_curve(
  k : FixedArray[Double],
  kind : Int32,
  reciprocal : Bool,
  center : OpticalCenter,
  active : Rect,
) -> Bool {
  let degree = if kind == 14 { 14 } else { 6 }
  let (ty, tx) = match kind {
    1 => (k[4], k[5])
    14 => (k[15], k[16])
    _ => (0.0, 0.0)
  }
  let norm = @math.hypot(tx, ty)
  let (lo, hi) = match kind {
    14 => (k[17], k[18])
    2 => (0.0, @math.atan(1.0))
    _ => (0.0, 1.0)
  }
  let f = FixedArray::makei(degree + 1, i => {
    if kind == 14 {
      k[i]
    } else if i % 2 == 0 {
      k[i / 2]
    } else {
      0.0
    }
  })
  let mut bound = 0.0
  for i = degree; i >= 0; i = i - 1 {
    bound = bound * hi + f[i].abs()
  }
  let side = active.width.max(active.height).to_double()
  guard bound.is_finite() &&
    (side * (4.0 * norm + (if reciprocal { 0.0 } else { bound }))).is_finite() else {
    return false
  }

  fn check(sector : WarpSector?, a : Double, b : Double) -> Bool {
    let x = a.clamp(min=lo, max=hi)
    let y = b.clamp(min=lo, max=hi)
    let (values, derivative) = radial_controls(f, x, y, reciprocal)
    // Outside the valid range w(r)=r*f(constant) or r/f(constant).
    let numerator = if b <= lo || a >= hi { values } else { derivative }
    for i in [0, degree] {
      guard values[i] > 0.0 && numerator[i] > 0.0 && numerator[i].is_finite() else {
        return false
      }
    }
    let (l0, l1, u0, u1) = radial_bounds(values)
    let (v0, v1, _, _) = radial_bounds(numerator)
    if l0 > 0 &&
      l1 > 0 &&
      v0 > 0 &&
      v1 > 0 &&
      (!reciprocal || (side / l0.min(l1) + 4.0 * side * norm).is_finite()) {
      guard sector is Some(s) else { return true }
      let (s0, s1, d0, d1) = if reciprocal {
        reciprocal_bounds(u0, u1, v0, v1)
      } else {
        (l0, l1, v0, v1)
      }
      if s.increasing(a, b, s0, s1, d0, d1) {
        return true
      }
    }
    // Split only an inconclusive radius interval. Stop when no interior
    // representable radius remains, never at an arbitrary count of boxes.
    let mid = (a + b) * 0.5
    mid > a && mid < b && check(sector, a, mid) && check(sector, mid, b)
  }

  if norm == 0.0 || center.scale == 0.0 {
    return check(None, lo, hi)
  }
  let scale = center.scale.sqrt()
  for
    (w, tx) in [
      (center.cx, -tx),
      ((active.width - 1).to_double() - center.cx, tx),
    ] {
    for
      (h, ty) in [
        (center.cy, -ty),
        ((active.height - 1).to_double() - center.cy, ty),
      ] {
      let w = w * scale
      let h = h * scale
      let sector = WarpSector::{ w, h, tx, ty, norm, }
      let end = @math.hypot(w, h).min(1.0)
      let cuts = [w, h, lo, hi, end]
      cuts.sort()
      let mut a = 0.0
      for b in cuts {
        if b > a && b <= end {
          guard check(Some(sector), a, b) else { return false }
          a = b
        }
      }
    }
  }
  true
}
