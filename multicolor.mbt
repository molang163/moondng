// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// More than three camera planes must survive demosaicing and lens
// corrections before the 3 x n color transform reduces them to RGB.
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
  // Diagnostic RGB images show the first three camera planes. Raw export
  // and edit previews keep all channels, as does the final color transform.
  guard values.length() > 3 &&
    self.stage == SRGB &&
    self.profile is Some(profile) else {
    return (values[0], values[1], values[2])
  }
  let n = values.length()
  let m = profile.matrix
  let mut r = 0.0
  let mut g = 0.0
  let mut b = 0.0
  for c in 0..<n {
    r += m[c] * values[c]
    g += m[c + n] * values[c]
    b += m[c + 2 * n] * values[c]
  }
  (r, g, b)
}
