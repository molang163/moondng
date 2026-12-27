// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Linear Bayer samples in row-major order after the first two opcode
/// lists and before DefaultCrop. White balance can raise values above 1.
///
/// ```mbt check
/// test {
///   let mosaic = @moondng.decode(example_dng()).linearize()
///   let sample = mosaic.values[1 * mosaic.width + 2]
///   assert_eq(sample, 128.0 / 255.0)
/// }
/// ```
pub struct Mosaic {
  width : Int32
  height : Int32
  bayer : Bayer
  values : FixedArray[Double]
}

///|
/// Linearize sample zero of a decoded Bayer mosaic with one gain per RGB
/// channel. Run OpcodeList1, then apply any LinearizationTable without
/// changing stored samples. Subtract each site's black level and normalize
/// in double precision. DNG 1.7.1 chapter 5 uses one scale per sample plane,
/// so all four Bayer sites share WhiteLevel minus the maximum black.
/// Run OpcodeList2 after clipping and before white balance.
/// Setting lens=false skips only optional opcodes.
///
/// Raises InvalidOption for missing pixels, a non-Bayer layout or anything
/// other than three positive finite gains. A Bayer area smaller than
/// 2×2 raises Unsupported. Bad corrections can raise Invalid or Unsupported.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let mosaic = raw.linearize(gains=[2.0, 1.0, 1.0])
///   assert_true(mosaic.values[0] > 1.0)
///   assert_eq(mosaic.values[1], 128.0 / 255.0)
/// }
/// ```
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
/// With lens=false, a required correction can raise Invalid or Unsupported.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let area = raw.sensor_bounds()
///   assert_eq(raw.sensor_plane().length(), area.width * area.height)
/// }
/// ```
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
/// Translate a stored CFA site to local coordinates for sensor_plane or
/// linearize. Returns None for LinearRaw, sites outside the trimmed area
/// or early warps, where the nearest stored site can have a different CFA
/// color. With lens=false, a required correction can raise Invalid or Unsupported.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let (x, y) = raw.mosaic_site(1, 0).unwrap()
///   assert_eq(raw.meta.color_at(x, y), Some(1))
/// }
/// ```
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
/// Return the selected zero-based CFA sample as a normalized row-major
/// raster after OpcodeList2, before white balance and interpolation.
/// Use sensor_bounds for its dimensions. This also works with X-Trans.
/// Raises InvalidOption for missing pixels, LinearRaw or a bad sample index,
/// Unsupported for a Bayer area smaller than 2×2, and Invalid or Unsupported
/// for unusable corrections.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let samples = raw.sensor_plane(sample=0)
///   assert_eq(samples[0], 128.0 / 255.0)
/// }
/// ```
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
  region? : Rect,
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
  let area = region.unwrap_or(plan.sensor)
  let width = area.width
  let height = area.height
  let bayer = meta.bayer
  guard !bayer.is_bayer() || (width >= 2 && height >= 2) else {
    raise Unsupported(
      "Bayer reconstruction needs an active area of at least 2x2",
    )
  }
  // With no intervening opcodes we can load, normalize and white-balance
  // a Bayer site in one pass. Use sensor parity, including in subwindows.
  if bayer.is_bayer() &&
    meta.samples_per_pixel == 1 &&
    plan.stored.is_empty() &&
    plan.linear.is_empty() &&
    opacity is None &&
    self.cell_levels() &&
    self.data is U16(samples) {
    let scale = 1.0 / (meta.white_levels[0] - meta.black_max[0])
    let black = meta.black
    let factors = meta.plane_pattern().map(c => gains[c])
    let values = FixedArray::make(width * height, 0.0)
    let first = meta.active.x + area.x
    for j in 0..<height {
      let y = area.y + j
      let src = (meta.active.y + y) * meta.width + first
      let dst = j * width
      let phase = (y & 1) * 2
      let a = phase + (area.x & 1)
      let b = a ^ 1
      let black0 = black[a]
      let black1 = black[b]
      let gain0 = factors[a]
      let gain1 = factors[b]
      for i = 0; i < width - 1; i = i + 2 {
        values[dst + i] = normalize_site(
            samples[src + i].to_double(),
            black0,
            scale,
          ) *
          gain0
        values[dst + i + 1] = normalize_site(
            samples[src + i + 1].to_double(),
            black1,
            scale,
          ) *
          gain1
      }
      if (width & 1) != 0 {
        values[dst + width - 1] = normalize_site(
            samples[src + width - 1].to_double(),
            black0,
            scale,
          ) *
          gain0
      }
    }
    return { width, height, bayer, values, }
  }
  let values = self.normalized(plan, sample, opacity?, region?)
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
/// Estimate camera RGB at a mosaic pixel from neighboring sites, including
/// those outside the default crop. Returns None outside the mosaic.
///
/// ```mbt check
/// test {
///   let mosaic = @moondng.decode(example_dng()).linearize()
///   let (r, g, b) = mosaic.bilinear(0, 0).unwrap()
///   assert_eq(r, mosaic.values[0])
///   assert_eq(g, (mosaic.values[1] + mosaic.values[mosaic.width]) / 2.0)
///   assert_eq(b, mosaic.values[mosaic.width + 1])
/// }
/// ```
pub fn Mosaic::bilinear(
  self : Mosaic,
  x : Int32,
  y : Int32,
) -> (Double, Double, Double)? {
  guard x >= 0 && x < self.width && y >= 0 && y < self.height else {
    return None
  }
  Some(self.interpolate(x, y).tuple())
}

///|
/// At the sensor boundary use only available samples of each missing color.
/// In particular, green at a non-corner edge uses three equal weights.
fn Mosaic::edge(self : Mosaic, x : Int32, y : Int32) -> RGB {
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
  RGB(r / nr.to_double(), g / ng.to_double(), b / nb.to_double())
}

///|
#inline
fn Mosaic::interpolate(self : Mosaic, x : Int32, y : Int32) -> RGB {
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
      RGB(horizontal * 0.5, center, vertical * 0.5)
    } else {
      RGB(vertical * 0.5, center, horizontal * 0.5)
    }
  } else {
    let green = (horizontal + vertical) * 0.25
    let opposite = (p[i - w - 1] + p[i - w + 1] + p[i + w - 1] + p[i + w + 1]) *
      0.25
    if color == 0 {
      RGB(center, green, opposite)
    } else {
      RGB(opposite, green, center)
    }
  }
}
