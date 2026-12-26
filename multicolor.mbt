// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Keep each camera plane through demosaicing and lens corrections.
// Only the final 3 x n color transform maps these samples to RGB.
fn Reconstruction::channel(
  self : Reconstruction,
  x : Int32,
  y : Int32,
  c : Int32,
) -> Double {
  match self {
    Buffered(planes, width) => planes[c][y * width + x]
    FullColor(p) => p.channel(x, y, c)
    Pattern(p) => {
      let phase = y % p.rows * p.cols + x % p.cols
      p.interpolate(x, y, phase, c).clamp(min=0.0, max=p.gains[c])
    }
    Gray(m) => m.values[y * m.width + x]
    Average(_) | Filter(_) | Adaptive(_) => {
      let (r, g, b) = self.pixel(x, y)
      if c == 0 {
        r
      } else if c == 1 {
        g
      } else {
        b
      }
    }
  }
}

///|
fn OutputTransform::project(
  self : OutputTransform,
  values : FixedArray[Double],
) -> (Double, Double, Double) {
  if self.icc is Some(icc) {
    return icc.apply(values)
  }
  let n = values.length()
  if n == 1 {
    return (values[0], values[0], values[0])
  }
  // Diagnostic RGB images show up to three camera planes. With two planes
  // leave the unused blue component at zero. RGB uses the fused path in apply.
  guard n != 3 && self.stage == SRGB && self.profile is Some(profile) else {
    return (values[0], values[1], if n == 2 { 0.0 } else { values[2] })
  }
  let m = profile.matrix
  let mut r = 0.0
  let mut g = 0.0
  let mut b = 0.0
  for c in 0..<n {
    let v = if self.clip_camera { values[c].min(1.0) } else { values[c] }
    r += m[c] * v
    g += m[c + n] * v
    b += m[c + 2 * n] * v
  }
  (r, g, b)
}
