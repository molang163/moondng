// SPDX-License-Identifier: Apache-2.0

///|
/// A rectangle in finished pixels.
#derive(Eq)
pub(all) struct Area {
  x : Double
  y : Double
  width : Double
  height : Double
}

///|
/// Finished position to photograph position.
pub fn to_photo(m : @edit.Mapping, x : Double, y : Double) -> (Double, Double) {
  (m.a * x + m.b * y + m.tx, m.c * x + m.d * y + m.ty)
}

///|
/// The pixels of the photograph needed for a rectangle of the raster, as
/// position and size aligned to `step`.
pub fn tile_for(
  source : (Int32, Int32),
  m : @edit.Mapping,
  area : Area,
  step : Int32,
) -> (Int32, Int32, Int32, Int32) {
  let (width, height) = source
  let corners = [
    to_photo(m, area.x, area.y),
    to_photo(m, area.x + area.width, area.y),
    to_photo(m, area.x, area.y + area.height),
    to_photo(m, area.x + area.width, area.y + area.height),
  ]
  fn range(values : Array[Double], size : Int32) -> (Int32, Int32) {
    let low = values.fold(init=values[0], (a, b) => a.min(b))
    let high = values.fold(init=values[0], (a, b) => a.max(b))
    let low = (low.floor().to_int() / step - 2) * step
    let high = (high.ceil().to_int() / step + 3) * step
    let low = low.clamp(min=0, max=(size - 1) / step * step)
    (low, high.clamp(min=low + 1, max=size) - low)
  }

  let (x, w) = range(corners.map(p => p.0), width)
  let (y, h) = range(corners.map(p => p.1), height)
  (x, y, w, h)
}

///|
pub fn output_size(
  geometry : @edit.Geometry,
  source : (Int32, Int32),
  limit : Int32,
) -> (Int32, Int32) {
  let (w, h, _) = raster_size(geometry, source, limit)
  (w, h)
}

///|
// Preserve the scale of the long edge. Reconstructing it from a rounded
// short edge can cut off entire rows at the bottom of a portrait.
fn raster_size(
  geometry : @edit.Geometry,
  source : (Int32, Int32),
  limit : Int32,
) -> (Int32, Int32, Double) {
  let (w, h) = geometry.output_size(source.0, source.1)
  let edge = w.max(h)
  if limit == 0 || limit >= edge {
    return (w, h, 1.0)
  }
  let k = limit.to_double() / edge.to_double()
  (
    (w.to_double() * k).round().to_int().max(1),
    (h.to_double() * k).round().to_int().max(1),
    k,
  )
}

///|
/// A strip has the same source extent and restart interval whether it
/// runs on one native thread or several browser workers.
pub struct Plan {
  width : Int32
  height : Int32
  step : Int32
  scale : Double
  // Keep the JPEG restart interval even when one worker renders it in bands.
  strip : Int32
  band : Int32
  count : Int32
  edits : @edit.Edits
  priv source : (Int32, Int32)
  priv margin : Double
  priv mapping : @edit.Mapping
}

///|
/// Apply the same camera restrictions when pasting a style in the
/// studio or replaying a recipe on a folder with different sensors.
pub fn for_photo(e : @edit.Edits, planes : Int32) -> @edit.Edits {
  if planes != 1 {
    return if planes == 3 { e } else { { ..e, temperature: None, tint: 0.0, } }
  }
  let plain = @edit.Edits::new()
  {
    ..e,
    temperature: None,
    tint: 0.0,
    vibrance: 0.0,
    saturation: 0.0,
    red_curve: [],
    green_curve: [],
    blue_curve: [],
    mixer: plain.mixer,
    monochrome: false,
    shadow_tint: plain.shadow_tint,
    midtone_tint: plain.midtone_tint,
    highlight_tint: plain.highlight_tint,
    color_noise: 0.0,
    locals: e.locals.map(mask => {
      ..mask,
      warmth: 0.0,
      tint: 0.0,
      saturation: 0.0,
    }),
  }
}

///|
/// Browsers and libjpeg reject larger JPEGs even though the frame header
/// has room for 65535. Apply the limit after cropping and resizing.
pub const JPEG_MAX_SIDE : Int32 = 65_500

///|
pub const JPEG_SIZE_ERROR : String = "JPEG is limited to 65,500 pixels per side. Reduce the size or use PNG."

///|
pub fn Settings::plan(
  self : Settings,
  source : (Int32, Int32),
  planes~ : Int32 = 3,
  small_bands~ : Bool = false,
) -> Plan? {
  let edits = for_photo(@edit.Edits::parse(self.edits), planes)
  let (width, height, scale) = raster_size(edits.geometry, source, self.edge)
  let mapping = edits.geometry.mapping(source.0, source.1)
  let step = if scale > 0.5 { 1 } else { (1.0 / scale + 0.001).to_int() }
  // tile_for already allows for interpolation. Only sharpening and noise
  // reduction need additional rows outside the output strip.
  let margin = if edits.sharpen > 0.0 ||
    edits.noise > 0.0 ||
    edits.color_noise > 0.0 {
    edits.margin(scale).to_double() / scale
  } else {
    0.0
  }
  let { quality, format, .. } = self
  // Each hand needs the source, linear and output pixels of a strip at
  // once. Keep them small on phones, even for panoramas.
  let rows = if self.sampling.touch {
    (393216 / width / 16).clamp(min=1, max=8) * 16
  } else {
    256
  }
  let strip = if format == "jpg" {
    if width.max(height) > JPEG_MAX_SIDE {
      return None
    }
    @edit.JpegWriter::new(
      width,
      height,
      quality~,
      subsampled=quality < 90,
      strip=rows,
    ).strip
  } else {
    rows
  }
  let band = if small_bands { 16 } else { strip }
  let count = (height + band - 1) / band
  Some({
    width,
    height,
    step,
    scale,
    strip,
    band,
    count,
    edits,
    source,
    margin,
    mapping,
  })
}

///|
/// A coarse color block depends on the ends of its input, even beyond
/// the usual margins. Sample the enclosing strip when writing small bands.
pub fn Plan::noise_window(self : Plan, index : Int32) -> (Double, Int32)? {
  guard self.band < self.strip && self.edits.color_noise > 0.0 else {
    return None
  }
  let first = index * self.band / self.strip * self.strip
  Some((first.to_double() / self.scale, self.strip.min(self.height - first)))
}

///|
/// Top in finished coordinates, raster rows and source rectangle.
pub fn Plan::part(
  self : Plan,
  index : Int32,
) -> (Double, Int32, (Int32, Int32, Int32, Int32)) {
  let { band, height, mapping, width, step, margin, scale, source, .. } = self
  let top = index * band
  let rows = band.min(height - top)
  let y = top.to_double() / scale
  let (start, extent) = self.noise_window(index).unwrap_or((y, rows))
  let part = tile_for(
    source,
    mapping,
    {
      x: -margin,
      y: start - margin,
      width: width.to_double() / scale + 2.0 * margin,
      height: extent.to_double() / scale + 2.0 * margin,
    },
    step,
  )
  (y, rows, part)
}
