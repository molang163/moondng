// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Linear sensor samples in ActiveArea coordinates, prior to DefaultCrop.
/// Values above 1 after white balance are intentional.
pub struct Mosaic {
  width : Int32
  height : Int32
  bayer : Bayer
  values : FixedArray[Double]
}

///|
/// Subtract the site-specific black level and normalize in double precision.
/// DNG 1.7.1, chapter 5 uses one scale per *sample plane*. A Bayer image
/// has one plane, so all four sites use WhiteLevel minus the maximum black.
/// Optionally apply RGB gains (usually from color_transform) after clipping.
pub fn RawImage::linearize(
  self : RawImage,
  gains~ : Array[Double] = [1.0, 1.0, 1.0],
) -> Mosaic raise DngError {
  guard gains.length() == 3 && gains.all(v => v.is_finite() && v > 0.0) else {
    raise InvalidOption("expected three positive finite white balance gains")
  }
  let meta = self.meta
  let black = meta.black
  guard black.length() == 4 && black.all(v => v >= 0.0 && v < meta.white) else {
    raise Invalid("invalid 2x2 black levels")
  }
  let max_black = black.fold(init=0.0, (a, b) => a.max(b))
  let scale = 1.0 / (meta.white - max_black)
  let area = meta.active
  guard area.width >= 2 && area.height >= 2 else {
    raise Unsupported(
      "Bayer reconstruction needs an active area of at least 2x2",
    )
  }
  let width = area.width
  let height = area.height
  let bayer = meta.bayer
  let factors = FixedArray::makei(4, i => gains[bayer.channel(i % 2, i / 2)])
  let values = FixedArray::make(width * height, 0.0)
  for y in 0..<height {
    let source = (y + area.y) * meta.width + area.x
    let dest = y * width
    let row = (y & 1) * 2
    for x in 0..<width {
      let site = row + (x & 1)
      let v = (self.samples[source + x].to_double() - black[site]) * scale
      values[dest + x] = v.clamp(min=0.0, max=1.0) * factors[site]
    }
  }
  { width, height, bayer, values, }
}

///|
/// Reconstruct one pixel in the active area. Coordinates outside it return None.
/// The neighbors of a crop-edge pixel may lie outside the default crop.
pub fn Mosaic::bilinear(
  self : Mosaic,
  x : Int32,
  y : Int32,
) -> (Double, Double, Double)? {
  guard x >= 0 && x < self.width && y >= 0 && y < self.height else {
    return None
  }
  Some(self.interpolate(x, y))
}

///|
/// At the sensor boundary use only available samples of each missing color.
/// In particular, green at a non-corner edge uses three equal weights.
fn Mosaic::edge(
  self : Mosaic,
  x : Int32,
  y : Int32,
) -> (Double, Double, Double) {
  let mut r = 0.0
  let mut g = 0.0
  let mut b = 0.0
  let mut nr = 0
  let mut ng = 0
  let mut nb = 0
  let own = self.bayer.channel(x, y)
  for yy in (y - 1).max(0)..<(y + 2).min(self.height) {
    for xx in (x - 1).max(0)..<(x + 2).min(self.width) {
      let color = self.bayer.channel(xx, yy)
      if color == own && (xx != x || yy != y) {
        continue
      }
      let v = self.values[yy * self.width + xx]
      match color {
        0 => {
          r += v
          nr += 1
        }
        1 => {
          g += v
          ng += 1
        }
        _ => {
          b += v
          nb += 1
        }
      }
    }
  }
  (r / nr.to_double(), g / ng.to_double(), b / nb.to_double())
}

///|
fn Mosaic::interpolate(
  self : Mosaic,
  x : Int32,
  y : Int32,
) -> (Double, Double, Double) {
  let w = self.width
  if x == 0 || x == w - 1 || y == 0 || y == self.height - 1 {
    return self.edge(x, y)
  }
  let p = self.values
  let i = y * w + x
  let center = p[i]
  let horizontal = p[i - 1] + p[i + 1]
  let vertical = p[i - w] + p[i + w]
  let color = self.bayer.channel(x, y)
  if color == 1 {
    if self.bayer.channel(x - 1, y) == 0 {
      (horizontal * 0.5, center, vertical * 0.5)
    } else {
      (vertical * 0.5, center, horizontal * 0.5)
    }
  } else {
    let green = (horizontal + vertical) * 0.25
    let opposite = (p[i - w - 1] + p[i - w + 1] + p[i + w - 1] + p[i + w + 1]) *
      0.25
    if color == 0 {
      (center, green, opposite)
    } else {
      (opposite, green, center)
    }
  }
}
