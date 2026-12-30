// SPDX-License-Identifier: Apache-2.0

///|
/// The uncropped photograph's pixel dimensions, color transforms, noise sample
/// and named masks. Reuse it across edits of the same photograph.
///
/// ```mbt check
/// test {
///   let sky = @edit.Bitmap::new(1, 2, [1.0, 0.0])
///   let photo = @edit.Photo::new(400, 800, masks={ "sky": sky })
///   assert_true(photo.masks.get("sky") is Some(_))
/// }
/// ```
pub struct Photo {
  width : Int32
  height : Int32
  /// Scene values to linear sRGB, including the camera's baseline exposure.
  to_linear : Rows?
  /// Linear sRGB of the scene to linear sRGB of a display, in [0, 1].
  to_display : Rows
  /// Without it noise reduction does nothing.
  noise : NoiseSample?
  masks : Map[String, Bitmap]
  /// Painted bitmaps by position in the list of local adjustments.
  priv painters : Array[Painter]
}

///|
/// Describe a full-size photograph in pixels and supply its optional color
/// transforms, noise sample and masks. The defaults expect linear sRGB input
/// and use the same natural display curve as `RawImage::develop`.
///
/// ```mbt check
/// test {
///   let photo = @edit.Photo::new(800, 600)
///   let pixel : FixedArray[Float] = [0.25, 0.25, 0.25]
///   (photo.to_display)(pixel, 1, 0.5, 0.5, 1.0, 0.0)
///   assert_true(pixel[0] > 0.25F)
/// }
/// ```
pub fn Photo::new(
  width : Int32,
  height : Int32,
  to_linear? : Rows,
  to_display? : Rows,
  noise? : NoiseSample,
  masks~ : Map[String, Bitmap] = {},
) -> Photo {
  {
    width,
    height,
    to_linear,
    to_display: to_display.unwrap_or(natural),
    noise,
    masks,
    painters: [],
  }
}

///|
/// Apply the default Natural display curve to `count` linear sRGB pixels in
/// place, ignoring the position and step. It roughly doubles deep shadows,
/// eases toward white and desaturates bright colors only as needed.
///
/// ```mbt check
/// test {
///   let row : FixedArray[Float] = [0.25, 0.25, 0.25, 2.0, 2.0, 2.0]
///   @edit.natural(row, 2, 0.5, 0.5, 1.0, 0.0)
///   assert_true(row[0] > 0.25F)
///   assert_eq(row[3], 1.0F)
/// }
/// ```
pub fn natural(
  row : FixedArray[Float],
  count : Int32,
  _x : Double,
  _y : Double,
  _dx : Double,
  _dy : Double,
) -> Unit {
  for p in 0..<count {
    let i = p * 3
    let r = row[i]
    let g = row[i + 1]
    let b = row[i + 2]
    let y = 0.2126F * r + 0.7152F * g + 0.0722F * b
    if y >= 1.0F {
      row[i] = 1.0F
      row[i + 1] = 1.0F
      row[i + 2] = 1.0F
      continue
    }
    let y = if y > 0.0F { y } else { 0.0F }
    let scale = (2.0F + y) / (1.0F + 2.0F * y)
    let peak = r.max(g).max(b)
    if peak * scale <= 1.0F {
      row[i] = r * scale
      row[i + 1] = g * scale
      row[i + 2] = b * scale
    } else {
      let luma = y * scale
      let chroma = (1.0F - luma) / (peak - y)
      row[i] = luma + chroma * (r - y)
      row[i + 1] = luma + chroma * (g - y)
      row[i + 2] = luma + chroma * (b - y)
    }
  }
}

///|
/// A rendered rectangle with three sRGB code values from 0 to 1 per pixel.
/// Call `bytes` to keep a copy across renders.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(1, 1, [1.0, 1.0, 1.0])
///   let photo = @edit.Photo::new(1, 1)
///   let maps = @edit.Analysis::new(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 1, 1)
///   let raster = renderer.render(@edit.Edits::new())
///   assert_eq(raster.bytes(), b"\xff\xff\xff")
/// }
/// ```
pub struct Raster {
  width : Int32
  height : Int32
  /// Additional pixels on every side that later steps need.
  priv margin : Int32
  priv data : FixedArray[Float]
}

///|
/// Values per row, with the margins.
fn Raster::stride(self : Raster) -> Int32 {
  (self.width + 2 * self.margin) * 3
}

///|
/// Index of a pixel.
fn Raster::index(self : Raster, x : Int32, y : Int32) -> Int32 {
  (y + self.margin) * self.stride() + (x + self.margin) * 3
}

///|
/// Renders the same rectangle as the edits change. It reuses intermediate
/// results and pixel buffers across calls so that moving a slider avoids
/// allocating a new image each time.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(1, 1, [0.25, 0.25, 0.25])
///   let photo = @edit.Photo::new(1, 1)
///   let maps = @edit.Analysis::new(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 1, 1)
///   let base = @edit.Edits::new()
///   let before = renderer.render(base).bytes()
///   let after = renderer.render({ ..base, exposure: 1.0, }).bytes()
///   assert_true(after[0] > before[0])
/// }
/// ```
pub struct Renderer {
  priv mut photo : Photo
  priv mut analysis : Analysis
  priv scene : Scene
  width : Int32
  height : Int32
  /// Upper left corner in finished pixels.
  x : Double
  y : Double
  /// Raster pixels per finished pixel.
  scale : Double
  priv noise_window : (Double, Int32)?
  /// Pixels of the scene with the margins that noise reduction needs.
  priv mut view : (Geometry, Int32, Bool, View)?
  /// Linear pixels and the settings they were made with.
  priv mut linear : ((Geometry, Int32, Double, Double), View)?
  priv mut buffers : Buffers?
}

///|
priv struct Buffers {
  output : Raster
  row : FixedArray[Float]
  region : Region
  local_row : LocalRow
  scratch : FixedArray[Float]
}

///|
/// Prepare a raster of the given dimensions at finished coordinates `(x, y)`,
/// with `scale` raster pixels per finished pixel. Use analysis from the same
/// photograph and a scene covering the rectangle plus `Edits::margin`.
/// For bands within a strip, pass its `noise_window` (finished y, raster
/// rows) and cover that larger area to match the strip's denoising.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(4, 2, FixedArray::make(24, 0.5F))
///   let photo = @edit.Photo::new(4, 2)
///   let maps = @edit.Analysis::new(scene, photo)
///   let preview = @edit.Renderer::new(photo, maps, scene, 2, 1, scale=0.5)
///   assert_eq(preview.render(@edit.Edits::new()).bytes().length(), 6)
/// }
/// ```
pub fn Renderer::new(
  photo : Photo,
  analysis : Analysis,
  scene : Scene,
  width : Int32,
  height : Int32,
  x~ : Double = 0.0,
  y~ : Double = 0.0,
  scale~ : Double = 1.0,
  noise_window? : (Double, Int32),
) -> Renderer {
  {
    photo,
    analysis,
    scene,
    width,
    height,
    x,
    y,
    scale,
    noise_window,
    view: None,
    linear: None,
    buffers: None,
  }
}

///|
/// Switch to new color transforms and matching analysis for the same
/// photograph, for example after changing the white balance.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(1, 1, [0.25, 0.25, 0.25])
///   let photo = @edit.Photo::new(1, 1)
///   let maps = @edit.Analysis::new(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 1, 1)
///   let edits = @edit.Edits::new()
///   let before = renderer.render(edits).bytes()
///   let linear = @edit.Photo::new(1, 1, to_display=(_, _, _, _, _, _) => ())
///   renderer.update(linear, @edit.Analysis::new(scene, linear))
///   assert_true(renderer.render(edits).bytes()[0] < before[0])
/// }
/// ```
pub fn Renderer::update(
  self : Renderer,
  photo : Photo,
  analysis : Analysis,
) -> Unit {
  if !physical_equal(self.photo, photo) {
    self.photo = photo
    self.linear = None
  }
  if !physical_equal(self.analysis, analysis) {
    self.analysis = analysis
    self.buffers = None
  }
}

///|
/// Sums of the local adjustments for each pixel of a row.
priv struct LocalRow {
  exposure : FixedArray[Float]
  highlights : FixedArray[Float]
  shadows : FixedArray[Float]
  clarity : FixedArray[Float]
  warmth : FixedArray[Float]
  tint : FixedArray[Float]
  saturation : FixedArray[Float]
}

///|
fn LocalRow::new(width : Int32) -> LocalRow {
  fn plane() {
    FixedArray::make(width, 0.0F)
  }

  {
    exposure: plane(),
    highlights: plane(),
    shadows: plane(),
    clarity: plane(),
    warmth: plane(),
    tint: plane(),
    saturation: plane(),
  }
}

///|
/// Add the weighted amounts of every mask. Saturation multiplies.
fn LocalRow::prepare(
  self : LocalRow,
  masks : Array[MaskPlan],
  weights : FixedArray[Float],
  count : Int32,
  x : Double,
  y : Double,
  dx : Double,
  dy : Double,
) -> Unit {
  for
    plane in [
      self.exposure,
      self.highlights,
      self.shadows,
      self.clarity,
      self.warmth,
      self.tint,
    ] {
    plane.fill(0.0F, start=0, end=count)
  }
  self.saturation.fill(1.0F, start=0, end=count)
  fn add(plane : FixedArray[Float], amount : Double) {
    if amount != 0.0 {
      let amount = Float::from_double(amount)
      for p in 0..<count {
        plane[p] += weights[p] * amount
      }
    }
  }

  for mask in masks {
    let l = mask.local_edit
    mask.weights(weights, count, x, y, dx, dy)
    add(self.exposure, l.exposure)
    add(self.highlights, l.highlights / 100.0)
    add(self.shadows, l.shadows / 100.0)
    add(self.clarity, l.clarity / 100.0)
    add(self.warmth, l.warmth / 100.0)
    add(self.tint, l.tint / 100.0)
    if l.saturation != 0.0 {
      let amount = Float::from_double(l.saturation / 100.0)
      for p in 0..<count {
        self.saturation[p] *= 1.0F + weights[p] * amount
      }
    }
  }
}

///|
/// Scene adjustments of one set of edits.
priv struct TonePlan {
  exposure : Float
  highlights : Float
  shadows : Float
  zones : Zones
  local_zones : LocalZones?
  clarity : Float
  dehaze : Float
  regional : Bool
  local_active : Bool
}

///|
fn Zones::combined(
  highlights : Float,
  shadows : Float,
  whites : Float,
) -> Zones {
  let zones = Zones::new(b => {
    let b = Float::from_double(b)
    (Zones::pair(highlights_down, highlights_up, highlights, b) +
    Zones::pair(shadows_down, shadows_up, shadows, b) +
    Zones::pair(whites_down, whites_up, whites, b)).to_double()
  })
  // Opposite extremes together could make a brighter region darker than its
  // neighbour. Keep at least a sixth of the original contrast.
  let table = zones.values
  for i in 1..<table.length() {
    let least = table[i - 1] - 5.0F / 6.0F / 32.0F
    if table[i] < least {
      table[i] = least
    }
  }
  zones
}

///|
/// Blend contrast-limited curves, not unbounded mask deltas. At any fixed
/// mask weight this preserves the same minimum slope as the global curve.
/// Build only the combinations used by this strip.
priv struct LocalZones {
  highlights : Array[Float]
  shadows : Array[Float]
  whites : Float
  curves : FixedArray[Zones?]
}

///|
/// Include the exact global setting so the feather reaches the original
/// curve continuously. Zero separates the two signs of each adjustment.
fn zone_levels(global : Float) -> Array[Float] {
  let values = Array::makei(13, i => Float::from_int(i - 6) / 4.0F)
  if !values.contains(global) {
    values.push(global)
    values.sort()
  }
  values
}

///|
fn zone_interval(values : Array[Float], amount : Float) -> (Int32, Float) {
  let amount = amount.clamp(min=-1.5F, max=1.5F)
  let mut i = 0
  while values[i] < amount {
    i += 1
  }
  if values[i] == amount {
    (i, 0.0F)
  } else {
    (i - 1, (amount - values[i - 1]) / (values[i] - values[i - 1]))
  }
}

///|
fn LocalZones::at(
  self : LocalZones,
  h : Float,
  s : Float,
  level : Float,
) -> Float {
  let (x, u) = zone_interval(self.highlights, h)
  let (y, v) = zone_interval(self.shadows, s)
  fn sample(i : Int32, j : Int32) -> Float {
    let k = j * self.highlights.length() + i
    let curve = match self.curves[k] {
      Some(c) => c
      None => {
        let c = Zones::combined(
          self.highlights[i],
          self.shadows[j],
          self.whites,
        )
        self.curves[k] = Some(c)
        c
      }
    }
    curve.at(level)
  }
  fn row(j : Int32) -> Float {
    let a = sample(x, j)
    if u == 0.0F {
      a
    } else {
      a + u * (sample(x + 1, j) - a)
    }
  }
  let a = row(y)
  if v == 0.0F {
    a
  } else {
    a + v * (row(y + 1) - a)
  }
}

///|
fn Edits::tone_plan(self : Edits, masks : Array[MaskPlan]) -> TonePlan {
  let whites = Float::from_double(self.whites / 100.0)
  let highlights = Float::from_double(self.highlights / 100.0)
  let shadows = Float::from_double(self.shadows / 100.0)
  let local_zones : LocalZones? = if masks
    .iter()
    .any(m => m.local_edit.highlights != 0.0 || m.local_edit.shadows != 0.0) {
    let h = zone_levels(highlights)
    let s = zone_levels(shadows)
    Some({
      highlights: h,
      shadows: s,
      whites,
      curves: FixedArray::make(h.length() * s.length(), None),
    })
  } else {
    None
  }
  {
    exposure: Float::from_double(self.exposure),
    highlights,
    shadows,
    zones: Zones::combined(highlights, shadows, whites),
    local_zones,
    clarity: Float::from_double(self.clarity / 100.0),
    dehaze: Float::from_double(self.dehaze / 100.0),
    regional: self.highlights != 0.0 ||
    self.shadows != 0.0 ||
    self.whites != 0.0 ||
    self.clarity != 0.0 ||
    self.dehaze != 0.0,
    local_active: !masks.is_empty(),
  }
}

///|
/// Exposure and the regional adjustments on scene-linear sRGB in place.
fn TonePlan::apply(
  self : TonePlan,
  row : FixedArray[Float],
  count : Int32,
  region : Region,
  adjust : LocalRow,
) -> Unit {
  if !self.regional && !self.local_active {
    if self.exposure != 0.0F {
      let gain = exp2f(self.exposure)
      for i in 0..<(count * 3) {
        row[i] *= gain
      }
    }
    return
  }
  let air = region.analysis.maps(self.dehaze != 0.0F).air
  let air_r = air[0]
  let air_g = air[1]
  let air_b = air[2]
  let use_local = self.local_active
  let dehaze = self.dehaze
  for p in 0..<count {
    let i = p * 3
    let mut r = row[i]
    let mut g = row[i + 1]
    let mut b = row[i + 2]
    let y = 0.2126F * r + 0.7152F * g + 0.0722F * b
    let mut stops = log2f((if y > 0.0F { y } else { 0.0F }) + LOG_FLOOR)
    let mut base = region.slope[p] * stops + region.offset[p]
    if dehaze != 0.0F {
      let share = unit(region.haze_slope[p] * stops + region.haze_offset[p])
      if dehaze > 0.0F {
        // Subtract the light of the haze and restore the lost contrast.
        let t = 1.0F - 0.9F * dehaze * share
        let k = 1.0F / (if t > 0.12F { t } else { 0.12F })
        let veil = 1.0F - t
        r = (r - air_r * veil) * k
        g = (g - air_g * veil) * k
        b = (b - air_b * veil) * k
      } else {
        let veil = -dehaze * (0.2F + 0.45F * share)
        r += (air_r - r) * veil
        g += (air_g - g) * veil
        b += (air_b - b) * veil
      }
      let y = 0.2126F * r + 0.7152F * g + 0.0722F * b
      let after = log2f((if y > 0.0F { y } else { 0.0F }) + LOG_FLOOR)
      base += after - stops
      stops = after
    }
    let detail = stops - base
    let detail = detail / (1.0F + 0.25F * detail.abs())
    let mut change = self.exposure
    let mut clarity = self.clarity
    if use_local {
      change += adjust.exposure[p]
      clarity += adjust.clarity[p]
    }
    let level = base + change
    if self.local_zones is Some(zones) &&
      (adjust.highlights[p] != 0.0F || adjust.shadows[p] != 0.0F) {
      change += zones.at(
        self.highlights + adjust.highlights[p],
        self.shadows + adjust.shadows[p],
        level,
      )
    } else {
      change += self.zones.at(level)
    }
    if clarity != 0.0F {
      change += (if clarity > 0.0F { clarity } else { 0.7F * clarity }) *
        clarity_zone.at(level) *
        detail
    }
    if use_local {
      let warm = adjust.warmth[p]
      let tint = adjust.tint[p]
      if warm != 0.0F || tint != 0.0F {
        // Balanced so that grays keep their luminance to first order.
        r *= exp2f(0.45F * warm + 0.1F * tint)
        g *= exp2f(-0.08F * warm - 0.16F * tint)
        b *= exp2f(-0.55F * warm + 0.18F * tint)
      }
    }
    let gain = exp2f(change)
    row[i] = r * gain
    row[i + 1] = g * gain
    row[i + 2] = b * gain
  }
}

///|
/// Apply the edits to this rectangle and return the renderer's output buffer.
/// The next render can overwrite it, so copy the pixels with `bytes` before
/// rendering again.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(1, 1, [0.25, 0.25, 0.25])
///   let photo = @edit.Photo::new(1, 1)
///   let maps = @edit.Analysis::new(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 1, 1)
///   let raster = renderer.render({ ..@edit.Edits::new(), exposure: 2.0, })
///   assert_eq(raster.bytes()[0], b'\xff')
/// }
/// ```
pub fn Renderer::render(self : Renderer, edits : Edits) -> Raster {
  self.draw(edits, cache=true)
}

///|
/// Render an export strip in the buffer that held its linear pixels.
/// Later renders rebuild the linear pixels and leave this raster intact.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(1, 1, [0.5, 0.5, 0.5])
///   let photo = @edit.Photo::new(1, 1)
///   let maps = @edit.Analysis::new(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 1, 1)
///   let base = @edit.Edits::new()
///   let saved = renderer.render_once({ ..base, brightness: 50.0, })
///   let preview = renderer.render(base)
///   assert_true(saved.bytes()[0] > preview.bytes()[0])
/// }
/// ```
pub fn Renderer::render_once(self : Renderer, edits : Edits) -> Raster {
  self.draw(edits, cache=false)
}

///|
/// Like render_once, also return the signed linear sRGB luminance just
/// before the display transform, after exposure and local adjustments.
/// The packed plane excludes the extra margin used by sharpening.
///
/// Supply a separate `linear` photo and scene if the ordinary rendition
/// clipped camera values or uses a different profile. Its final row
/// transform must return linear RGB, including any HDR camera look.
pub fn Renderer::render_with_luma(
  self : Renderer,
  edits : Edits,
  linear? : (Photo, Scene),
) -> (Raster, FixedArray[Float]) {
  let light = FixedArray::make(self.width * self.height, 0.0F)
  if linear is Some((photo, scene)) {
    let other = Renderer::new(
      photo,
      self.analysis,
      scene,
      self.width,
      self.height,
      x=self.x,
      y=self.y,
      scale=self.scale,
      noise_window?=self.noise_window,
    )
    ignore(other.draw(edits, cache=false, light~, light_only=true))
    return (self.render_once(edits), light)
  }
  (self.draw(edits, cache=false, light~), light)
}

///|
fn Renderer::draw(
  self : Renderer,
  edits : Edits,
  cache~ : Bool,
  light? : FixedArray[Float],
  light_only~ : Bool = false,
  display? : (FixedArray[Float], Bool),
) -> Raster {
  let photo = self.photo
  let view = self.linear_view(edits)
  let source = view.data
  let width = view.width
  let height = view.height
  let m = view.mapping
  let unit_step = 1.0 / view.scale
  let dx = m.a * unit_step
  let dy = m.c * unit_step
  let { output, row, region, local_row, scratch, } = self.buffers_for(
    view,
    cache~,
  )
  let out = output.data
  let masks = edits.mask_plans(photo)
  let tone = edits.tone_plan(masks)
  let curve = edits.master_curve()
  let channels = [edits.red_curve, edits.green_curve, edits.blue_curve]
  let split = if channels.iter().all(c => c.is_empty()) {
    None
  } else {
    Some(channels.map(channel_curve))
  }
  let local_saturation = masks.iter().any(k => k.local_edit.saturation != 0.0)
  let color = edits.color_plan(local_saturation~)
  let vignette = Vignette::new(edits, photo, view)
  let midtones = Float::from_double(@math.pow(2.0, edits.brightness / 50.0))
  for y in 0..<height {
    let at = y * width * 3
    if display is Some((pixels, true)) {
      pixels.blit_to(row, len=width * 3, src_offset=at)
    } else {
      source.blit_to(row, len=width * 3, src_offset=at)
      // Photograph position of the first pixel center.
      let ox = view.x + 0.5 * unit_step
      let oy = view.y + (y.to_double() + 0.5) * unit_step
      let px = m.a * ox + m.b * oy + m.tx
      let py = m.c * ox + m.d * oy + m.ty
      if tone.regional || tone.local_active {
        region.prepare(width, px, py, dx, dy, tone.dehaze != 0.0F)
      }
      if tone.local_active {
        local_row.prepare(masks, scratch, width, px, py, dx, dy)
      }
      tone.apply(row, width, region, local_row)
      if vignette is Some(v) {
        v.apply(row, width, y)
      }
      // Same midtone curve as develop --brightness, in scene-linear RGB.
      if midtones != 1.0F {
        for p in 0..<width {
          let i = p * 3
          let scale = midtones /
            (1.0F + (midtones - 1.0F) * unit(luminance(row, i)))
          row[i] *= scale
          row[i + 1] *= scale
          row[i + 2] *= scale
        }
      }
      if light is Some(plane) {
        if light_only {
          (photo.to_display)(row, width, px, py, dx, dy)
        }
        let j = y - output.margin
        if j >= 0 && j < self.height {
          for x in 0..<self.width {
            plane[j * self.width + x] = luminance(row, (x + output.margin) * 3)
          }
        }
        if light_only {
          continue
        }
      }
      (photo.to_display)(row, width, px, py, dx, dy)
      if display is Some((pixels, _)) {
        row.blit_to(pixels, len=width * 3, dst_offset=at)
      }
    }
    if curve is Some(table) {
      table.map_rgb(row, width)
    }
    if split is Some(tables) {
      for c, table in tables {
        for p in 0..<width {
          row[p * 3 + c] = table.at(row[p * 3 + c])
        }
      }
    }
    if color is Some(plan) {
      plan.apply(row, width, local_row.saturation, local_saturation)
    }
    let table = encode_table
    for i in 0..<(width * 3) {
      out[at + i] = table.at(row[i])
    }
  }
  if light_only {
    return output
  }
  let sigma = edits.sharpen_radius * view.scale
  if edits.sharpen > 0.0 && sigma > 0.2 {
    output.sharpen(edits.sharpen, sigma, edits.sharpen_masking)
  }
  if edits.grain > 0.0 {
    output.add_grain(edits.grain, view)
  }
  output
}

///|
fn Renderer::buffers_for(
  self : Renderer,
  view : View,
  cache~ : Bool,
) -> Buffers {
  let margin = (view.width - self.width) / 2
  if cache && self.buffers is Some(b) && b.output.margin == margin {
    return b
  }
  // Each row is loaded before its output is written. Both caches can
  // reference the same pixels when the input is already linear RGB.
  let data = if cache {
    FixedArray::make(view.width * view.height * 3, 0.0F)
  } else {
    self.view = None
    self.linear = None
    view.data
  }
  let buffers = {
    output: { width: self.width, height: self.height, margin, data, },
    row: FixedArray::make(view.width * 3, 0.0F),
    region: Region::new(self.analysis, view.width),
    local_row: LocalRow::new(view.width),
    scratch: FixedArray::make(view.width, 0.0F),
  }
  if cache {
    self.buffers = Some(buffers)
  }
  buffers
}

///|
/// Call this after `render` to tint its raster in place for the local
/// adjustment at zero-based `index`. It has no effect after `render_once`
/// or when the mask is missing or the index is invalid.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(1, 1, [0.0, 0.0, 0.0])
///   let photo = @edit.Photo::new(1, 1)
///   let maps = @edit.Analysis::new(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 1, 1)
///   let top = @edit.Local::new(Linear({ x: 0.5, y: 0.0, }, { x: 0.5, y: 1.0, }))
///   let edits = { ..@edit.Edits::new(), locals: [top], }
///   let raster = renderer.render(edits)
///   renderer.show_mask(edits, 0)
///   assert_true(raster.bytes()[0] > 0)
/// }
/// ```
pub fn Renderer::show_mask(
  self : Renderer,
  edits : Edits,
  index : Int32,
) -> Unit {
  guard edits.locals.get(index) is Some(l) else { return }
  guard self.photo.mask_shape(l, index) is Some(shape) else { return }
  guard self.linear is Some((_, view)) && self.buffers is Some(buffers) else {
    return
  }
  let plan : MaskPlan = { local_edit: l, shape, }
  let m = view.mapping
  let step = 1.0 / view.scale
  let data = buffers.output.data
  let weights = buffers.scratch
  for y in 0..<view.height {
    let ox = view.x + 0.5 * step
    let oy = view.y + (y.to_double() + 0.5) * step
    plan.weights(
      weights,
      view.width,
      m.a * ox + m.b * oy + m.tx,
      m.c * ox + m.d * oy + m.ty,
      m.a * step,
      m.c * step,
    )
    for x in 0..<view.width {
      let i = (y * view.width + x) * 3
      let k = 0.6F * weights[x]
      data[i] += k * (1.0F - data[i])
      data[i + 1] += k * (0.42F - data[i + 1])
      data[i + 2] += k * (0.12F - data[i + 2])
    }
  }
}

///|
/// Return the extra scene coverage needed on each side of a tile, in raster
/// pixels, so its edges match a full render. Use the same `scale` as the
/// renderer.
///
/// ```mbt check
/// test {
///   let base = @edit.Edits::new()
///   let sharp = { ..base, sharpen: 50.0, }
///   assert_true(sharp.margin(1.0) > base.margin(1.0))
/// }
/// ```
pub fn Edits::margin(self : Edits, scale : Double) -> Int32 {
  // Leave room to align the coarsest block grid and resample at the edges.
  let noise = self.noise_margin(scale)
  noise.max(self.sharpen_margin(scale)) + (noise / 8).max(8) + 4
}

///|
fn Edits::sharpen_margin(self : Edits, scale : Double) -> Int32 {
  if self.sharpen > 0.0 {
    // Two steps, so that changes of the radius reuse most results.
    let radius = if self.sharpen_radius <= 1.0 { 1.0 } else { 3.0 }
    sharpen_reach(radius * scale) + 1
  } else {
    0
  }
}

///|
fn Edits::noise_margin(self : Edits, scale : Double) -> Int32 {
  if self.noise > 0.0 || self.color_noise > 0.0 {
    // Beyond this, coarse blocks change the picture by less than one level.
    8 << noise_scales(scale, color=self.color_noise > 0.0)
  } else {
    0
  }
}

///|
/// The pixels after noise reduction and the camera's color transform, with
/// the margin that sharpening needs.
fn Renderer::linear_view(self : Renderer, edits : Edits) -> View {
  let { photo, scale, .. } = self
  let margin = edits.sharpen_margin(scale)
  let noise = if edits.noise > 0.0 || edits.color_noise > 0.0 {
    photo.noise
  } else {
    None
  }
  let key = if noise is None {
    (edits.geometry, margin, 0.0, 0.0)
  } else {
    (edits.geometry, margin, edits.noise, edits.color_noise)
  }
  if self.linear is Some((k, view)) && k == key {
    return view
  }
  let view = match noise {
    None => {
      let view = self.scene_view(edits.geometry, margin)
      if photo.to_linear is None {
        view
      } else if scale == 1.0 &&
        self.scene.step == 1.0 &&
        edits.geometry.angle == 0.0 &&
        edits.geometry.quarter_turns == 0 &&
        !edits.geometry.mirror {
        // Full-size rows are cheap to read again on a white balance change.
        // Give this copy to the color transform instead of keeping two.
        self.view = None
        view
      } else {
        { ..view, data: view.data.copy(), }
      }
    }
    Some(sample) => {
      let around = edits.noise_margin(scale).max(margin)
      let view = self.scene_view(edits.geometry, around, aligned=true)
      view.quiet(
        sample,
        edits.noise,
        edits.color_noise,
        ((self.x - view.x) * scale).round().to_int() - margin,
        ((self.y - view.y) * scale).round().to_int() - margin,
        self.width + 2 * margin,
        self.height + 2 * margin,
      )
    }
  }
  if photo.to_linear is Some(transform) {
    let { width, data, mapping: m, .. } = view
    let row = FixedArray::make(width * 3, 0.0F)
    let step = 1.0 / scale
    for y in 0..<view.height {
      let ox = view.x + 0.5 * step
      let oy = view.y + (y.to_double() + 0.5) * step
      let at = y * width * 3
      data.blit_to(row, len=width * 3, src_offset=at)
      transform(
        row,
        width,
        m.a * ox + m.b * oy + m.tx,
        m.c * ox + m.d * oy + m.ty,
        m.a * step,
        m.c * step,
      )
      row.blit_to(data, len=width * 3, dst_offset=at)
    }
  }
  self.linear = Some((key, view))
  view
}

///|
/// Resample the scene for the rectangle and `margin` pixels around it. All
/// `aligned` parts of a picture share one grid of blocks for noise reduction.
/// They start at multiples of eight, up to seven pixels further out.
fn Renderer::scene_view(
  self : Renderer,
  geometry : Geometry,
  margin : Int32,
  aligned~ : Bool = false,
) -> View {
  if self.view is Some((g, m, a, view)) &&
    g == geometry &&
    m == margin &&
    a == aligned {
    return view
  }
  let { photo, scale, .. } = self
  fn before(at : Double) -> Int32 {
    if aligned {
      margin +
      modulo((at * scale).round().to_int() - margin, (margin / 8).max(8))
    } else {
      margin
    }
  }

  let left = before(self.x)
  let (y, rows) = if aligned && self.noise_window is Some(window) {
    window
  } else {
    (self.y, self.height)
  }
  let top = before(y)
  self.view = None
  let view = self.scene.view(
    geometry.mapping(photo.width, photo.height),
    self.width + left + margin,
    rows + top + margin,
    x=self.x - left.to_double() / scale,
    y=y - top.to_double() / scale,
    scale~,
  )
  self.view = Some((geometry, margin, aligned, view))
  view
}

///|
/// Darker or brighter corners around the center of the finished picture.
priv struct Vignette {
  amount : Float
  start_x : Float
  start_y : Float
  step_x : Float
  step_y : Float
}

///|
fn Vignette::new(edits : Edits, photo : Photo, view : View) -> Vignette? {
  if edits.vignette == 0.0 {
    return None
  }
  let (w, h) = edits.geometry.output_size(photo.width, photo.height)
  // Distance from the center in units of half the diagonal.
  let w = w.to_double()
  let h = h.to_double()
  let half = (w * w + h * h).sqrt() * 0.5
  let step = 1.0 / (view.scale * half)
  Some({
    amount: Float::from_double(edits.vignette * 0.018),
    start_x: Float::from_double((view.x - w * 0.5) / half + 0.5 * step),
    start_y: Float::from_double((view.y - h * 0.5) / half + 0.5 * step),
    step_x: Float::from_double(step),
    step_y: Float::from_double(step),
  })
}

///|
fn Vignette::apply(
  self : Vignette,
  row : FixedArray[Float],
  count : Int32,
  y : Int32,
) -> Unit {
  let v = self.start_y + self.step_y * Float::from_int(y)
  for p in 0..<count {
    let u = self.start_x + self.step_x * Float::from_int(p)
    let gain = exp2f(
      self.amount * smoothstep((u * u + v * v).sqrt(), 0.3F, 1.05F),
    )
    let i = p * 3
    row[i] *= gain
    row[i + 1] *= gain
    row[i + 2] *= gain
  }
}

///|
/// Call `store` for each pixel in row order with its zero-based index and a
/// packed 32-bit word. In little-endian memory the bytes are red, green, blue
/// and alpha, with alpha always 255.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(1, 1, [0.0, 0.0, 0.0])
///   let photo = @edit.Photo::new(1, 1)
///   let maps = @edit.Analysis::new(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 1, 1)
///   let raster = renderer.render(@edit.Edits::new())
///   let words = FixedArray::make(raster.width * raster.height, 0)
///   raster.rgba((i, rgba) => words[i] = rgba)
///   assert_eq(words[0], 255 << 24)
/// }
/// ```
pub fn Raster::rgba(self : Raster, store : (Int32, Int32) -> Unit) -> Unit {
  let data = self.data
  for y in 0..<self.height {
    let mut i = self.index(0, y)
    for x in 0..<self.width {
      let r = (data[i] * 255.0F + 0.5F).to_int()
      let g = (data[i + 1] * 255.0F + 0.5F).to_int()
      let b = (data[i + 2] * 255.0F + 0.5F).to_int()
      store(y * self.width + x, r | (g << 8) | (b << 16) | (0xff << 24))
      i += 3
    }
  }
}

///|
/// Copy the pixels as interleaved RGB in row order. Each channel uses one byte
/// by default or two bytes, most significant first, with `bits=16`.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(1, 1, [1.0, 1.0, 1.0])
///   let photo = @edit.Photo::new(1, 1)
///   let maps = @edit.Analysis::new(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 1, 1)
///   let raster = renderer.render(@edit.Edits::new())
///   assert_eq(raster.bytes().length(), 3)
///   assert_eq(raster.bytes(bits=16).length(), 6)
/// }
/// ```
pub fn Raster::bytes(self : Raster, bits~ : Int32 = 8) -> Bytes {
  let line = self.width * 3
  fn value(i : Int32) -> Float {
    self.data[self.index(0, i / line) + i % line]
  }

  if bits == 16 {
    return Bytes::makei(self.height * line * 2, i => {
      let v = (value(i / 2) * 65535.0F + 0.5F).to_int()
      (if i % 2 == 0 { v >> 8 } else { v & 255 }).to_byte()
    })
  }
  Bytes::makei(self.height * line, i => {
    (value(i) * 255.0F + 0.5F).to_int().to_byte()
  })
}
