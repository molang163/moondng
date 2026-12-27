// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Linear samples after the first two opcode lists, prior to DefaultCrop.
/// Values above 1 after white balance are intentional.
pub struct Mosaic {
  width : Int32
  height : Int32
  bayer : Bayer
  values : FixedArray[Double]
}

///|
/// Run OpcodeList1, then apply any LinearizationTable.
/// These operations leave stored samples untouched.
/// Subtract the site-specific black level and normalize in double precision.
/// DNG 1.7.1, chapter 5 uses one scale per *sample plane*. A Bayer image
/// has one plane, so all four sites use WhiteLevel minus the maximum black.
/// Run OpcodeList2 after clipping and before white balance.
/// Setting lens=false skips only optional opcodes.
pub fn RawImage::linearize(
  self : RawImage,
  lens~ : Bool = true,
  gains~ : Array[Double] = [1.0, 1.0, 1.0],
) -> Mosaic raise DngError {
  guard self.meta.bayer.is_bayer() else {
    raise InvalidOption("linearize requires rectangular 2x2 Bayer data")
  }
  self.mosaic(gains, lens, 0)
}

///|
/// Dimensions and origin of sensor_plane after OpcodeList2. The origin
/// includes all list 1 and 2 trims. For warps use source_position to
/// resolve the original stored site of a displayed pixel.
pub fn RawImage::sensor_bounds(
  self : RawImage,
  lens~ : Bool = true,
) -> Rect raise DngError {
  let plan = self.lens.select(lens, sensor=true)
  plan.sensor_bounds(self.meta.active)
}

///|
fn OpcodePlan::sensor_bounds(plan : OpcodePlan, active : Rect) -> Rect {
  {
    ..plan.sensor,
    x: active.x + plan.raw.x + plan.sensor.x,
    y: active.y + plan.raw.y + plan.sensor.y,
  }
}

///|
/// Translate a stored CFA site to coordinates in sensor_plane and linearize.
/// A trimmed site or an early warp has no one-to-one mapping. In particular,
/// the nearest stored code under a warp need not carry the output CFA color.
pub fn RawImage::mosaic_site(
  self : RawImage,
  x : Int32,
  y : Int32,
  lens~ : Bool = true,
) -> (Int32, Int32)? raise DngError {
  guard self.meta.bayer != NoCFA else { return None }
  let plan = self.lens.select(lens, sensor=true)
  if plan.stored.any(op => op is Deform(_, _)) ||
    plan.linear.any(op => op is Deform(_, _)) {
    return None
  }
  let area = plan.sensor_bounds(self.meta.active)
  guard x >= area.x &&
    x < area.x + area.width &&
    y >= area.y &&
    y < area.y + area.height else {
    return None
  }
  Some((x - area.x, y - area.y))
}

///|
/// A normalized single-channel raster after OpcodeList2, before white
/// balance and interpolation. Applies to every CFA, including X-Trans.
pub fn RawImage::sensor_plane(
  self : RawImage,
  lens~ : Bool = true,
  sample~ : Int32 = 0,
) -> FixedArray[Double] raise DngError {
  self.mosaic(Array::make(self.meta.color_planes, 1.0), lens, sample).values
}

///|
fn RawImage::mosaic(
  self : RawImage,
  gains : Array[Double],
  lens : Bool,
  sample : Int32,
  opacity? : Opacity,
) -> Mosaic raise DngError {
  guard self.data.length() > 0 else {
    raise InvalidOption("image has no decoded pixels")
  }
  let meta = self.meta
  guard meta.bayer != NoCFA && sample >= 0 && sample < meta.samples_per_pixel else {
    raise InvalidOption("expected a valid CFA sample plane")
  }
  guard gains.length() == meta.color_planes &&
    gains.all(v => v.is_finite() && v > 0.0) else {
    raise InvalidOption("expected a positive finite gain for each CFA color")
  }
  let plan = self.lens.select(lens, sensor=true)
  let area = plan.sensor
  let width = area.width
  let height = area.height
  let bayer = meta.bayer
  guard !bayer.is_bayer() || (width >= 2 && height >= 2) else {
    raise Unsupported(
      "Bayer reconstruction needs an active area of at least 2x2",
    )
  }
  let values = self.normalized(plan, sample, opacity?)
  if opacity is Some(a) && !a.sensor {
    a.extend_cfa(values)
  }
  if gains.any(g => g != 1.0) {
    let factors = meta.plane_pattern().map(c => gains[c])
    let rows = meta.cfa_repeat_dim[0]
    let cols = meta.cfa_repeat_dim[1]
    for y in 0..<height {
      let row = y % rows * cols
      for x in 0..<width {
        values[y * width + x] *= factors[row + x % cols]
      }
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
