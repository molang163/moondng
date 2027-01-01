// SPDX-License-Identifier: Apache-2.0

///|
/// CIELAB at the ICC D50 white point, used only for the color check.
priv struct LookLab {
  l : Double
  a : Double
  b : Double
}

///|
/// Linear sRGB with Bradford adaptation to the D50 profile connection space.
fn LookLab::linear(r : Double, g : Double, b : Double) -> LookLab {
  fn f(x : Double) -> Double {
    if x < 216.0 / 24389.0 {
      (24389.0 / 27.0 * x + 16.0) / 116.0
    } else {
      @math.cbrt(x)
    }
  }
  let x = f((0.43604125 * r + 0.38511291 * g + 0.14304584 * b) / 0.9642)
  let y = f(0.22248454 * r + 0.71690508 * g + 0.06061038 * b)
  let z = f((0.01392019 * r + 0.09706724 * g + 0.71391257 * b) / 0.8249)
  { l: 116.0 * y - 16.0, a: 500.0 * (x - y), b: 200.0 * (y - z), }
}

///|
/// CIEDE2000 with unit parametric factors. Equations 2–22 in Sharma, Wu
/// and Dalal (2005), https://doi.org/10.1002/col.20070. Angles in radians.
fn LookLab::difference(self : LookLab, other : LookLab) -> Double {
  fn scale(c : Double) -> Double {
    let x = c / 25.0
    let x3 = x * x * x
    let x7 = x3 * x3 * x
    (x7 / (1.0 + x7)).sqrt()
  }
  fn hue(a : Double, b : Double) -> Double {
    if a == 0.0 && b == 0.0 {
      return 0.0
    }
    let h = @math.atan2(b, a)
    if h < 0.0 {
      h + 2.0 * @math.PI
    } else {
      h
    }
  }
  let deg = @math.PI / 180.0
  let c1 = (self.a * self.a + self.b * self.b).sqrt()
  let c2 = (other.a * other.a + other.b * other.b).sqrt()
  let adjust = 1.5 - 0.5 * scale((c1 + c2) * 0.5)
  let a1 = self.a * adjust
  let a2 = other.a * adjust
  let c1 = (a1 * a1 + self.b * self.b).sqrt()
  let c2 = (a2 * a2 + other.b * other.b).sqrt()
  let h1 = hue(a1, self.b)
  let h2 = hue(a2, other.b)
  let mut dh = h2 - h1
  let mut h = (h1 + h2) * 0.5
  if c1 * c2 == 0.0 {
    dh = 0.0
    h = h1 + h2
  } else if dh.abs() > @math.PI {
    dh += if dh < 0.0 { 2.0 * @math.PI } else { -2.0 * @math.PI }
    h += if h < @math.PI { @math.PI } else { -@math.PI }
  }
  let l = (self.l + other.l) * 0.5 - 50.0
  let c = (c1 + c2) * 0.5
  let t = 1.0 -
    0.17 * @math.cos(h - 30.0 * deg) +
    0.24 * @math.cos(2.0 * h) +
    0.32 * @math.cos(3.0 * h + 6.0 * deg) -
    0.20 * @math.cos(4.0 * h - 63.0 * deg)
  let dl = (other.l - self.l) / (1.0 + 0.015 * l * l / (20.0 + l * l).sqrt())
  let dc = (c2 - c1) / (1.0 + 0.045 * c)
  let d = 2.0 * (c1 * c2).sqrt() * @math.sin(dh * 0.5) / (1.0 + 0.015 * c * t)
  let blue = (h - 275.0 * deg) / (25.0 * deg)
  let rotation = -2.0 *
    scale(c) *
    @math.sin(60.0 * deg * @math.exp(-blue * blue))
  (dl * dl + dc * dc + d * d + rotation * dc * d).sqrt()
}
