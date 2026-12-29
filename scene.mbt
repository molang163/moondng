// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A rectangular part of an oriented photo. x and y are full-size pixel
/// coordinates. Each output pixel is an interleaved, shot-balanced Float
/// triple before color rendering. The last block can be smaller than step.
/// Recovered highlights may exceed 1. Pass recovery_row to to_linear
/// when developing such a tile.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let tile = raw.scene(width=2, height=1)
///   assert_eq(tile.data.length(), tile.width * tile.height * 3)
/// }
/// ```
pub struct SceneTile {
  width : Int32
  height : Int32
  x : Int32
  y : Int32
  step : Int32
  data : FixedArray[Float]
  priv recovery : FixedArray[Float]
}

///|
/// Extra headroom above white for a local row of this tile. After
/// resampling, a recovered highlight mixed with shadows can fall below
/// white in all three channels. Pass this view alongside the RGB row
/// to SceneColor::to_linear. It is empty when no recovery was needed.
/// The zero-based row index must be less than the tile height or the call aborts.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let tile = raw.scene(height=1, highlights=true)
///   let recovery = tile.recovery_row(0)
///   let color = raw.scene_color()
///   color.to_linear(tile.data, tile.width, 0.5, 0.5, 1.0, 0.0, recovery~)
/// }
/// ```
pub fn SceneTile::recovery_row(self : SceneTile, y : Int32) -> ArrayView[Float] {
  guard y >= 0 && y < self.height else { abort("row outside scene tile") }
  if self.recovery.is_empty() {
    []
  } else {
    self.recovery[y * self.width:(y + 1) * self.width]
  }
}

///|
/// Size of the default crop after scaling and orientation. Use the same
/// lens setting as scene and scene_color. This does not read pixels.
/// Returns (0, 0) if the display geometry is invalid.
///
/// ```mbt check
/// test {
///   let header = @moondng.decode_header(example_dng())
///   assert_eq(header.scene_size(), (4, 4))
/// }
/// ```
pub fn RawImage::scene_size(
  self : RawImage,
  lens~ : Bool = true,
) -> (Int32, Int32) {
  self.meta.display_size(lens~).unwrap_or((0, 0))
}

///|
/// Whether the default scene renderer resamples pixels for a lens warp.
/// This works on a header, so a caller can plan parallel work before
/// decoding. A leading identity warp can skip resampling, even when
/// `meta.warp_planes` is nonzero. Gain maps alone do not require it.
///
/// ```mbt check
/// test {
///   let header = @moondng.decode_header(example_dng())
///   assert_false(header.scene_needs_warp())
/// }
/// ```
pub fn RawImage::scene_needs_warp(self : RawImage) -> Bool {
  let plan = self.lens.full
  if plan.stored.any(op => op is Deform(_, _)) ||
    plan.linear.any(op => op is Deform(_, _)) {
    return true
  }
  for i, op in plan.rgb {
    if op is Deform(w, _) {
      return self.meta.buffers_rgb(plan.rgb) || w.needs_rows(i > 0)
    }
  }
  false
}

///|
// Expand in sensor space after locating the first and last resampling
// footprints. Start on a complete Bayer cell so that the mosaic phase and
// the original black-level pattern never depend on the tile origin.
fn RenderGeometry::mosaic_region(
  self : RenderGeometry,
  area : Rect,
  meta : Metadata,
  plan : OpcodePlan,
  algorithm : Demosaicer,
  highlights : Bool,
) -> Rect? {
  guard meta.bayer.is_bayer() &&
    !highlights &&
    (
      plan.stored.is_empty() ||
      (meta.sample_format == 1 && plan.stored is [Repair(_, _)])
    ) &&
    !plan.linear.any(op => op is (Deform(_, _) | Trim(_) | Repair(_, _))) &&
    !plan.rgb.any(op => op is Trim(_)) &&
    (plan.rgb.is_empty() || meta.cfa_plane_color == [0, 1, 2]) else {
    return None
  }
  let mut warp : Warp? = None
  for op in plan.rgb {
    if op is Deform(w, _) {
      guard w.streaming && warp is None else { return None }
      warp = Some(w)
    }
  }
  let radius = match algorithm {
    Bilinear => 1
    Malvar => 2
    AHD => 6
  }
  fn span(
    origin : Double,
    extent : Double,
    count : Int32,
    limit : Int32,
    first : Int32,
    length : Int32,
  ) -> (Int32, Int32) {
    let a = footprint(origin, extent, count, limit, first)
    let b = footprint(origin, extent, count, limit, first + length - 1)
    (a.first, b.end - a.first)
  }
  let (x, width) = span(
    self.x - meta.active.x.to_double(),
    self.width,
    self.bounds.width,
    meta.active.width,
    area.x,
    area.width,
  )
  let (y, height) = span(
    self.y - meta.active.y.to_double(),
    self.height,
    self.bounds.height,
    meta.active.height,
    area.y,
    area.height,
  )
  let taps : Rect = { x, y, width, height, }
  let sites = if warp is Some(w) {
    w.source_span(taps, meta.active.width, meta.active.height)
  } else {
    taps
  }
  let x = (sites.x - radius).max(0) / 2 * 2
  let y = (sites.y - radius).max(0) / 2 * 2
  let width = (sites.x + sites.width + radius).min(meta.active.width) - x
  let height = (sites.y + sites.height + radius).min(meta.active.height) - y
  if width == meta.active.width && height == meta.active.height {
    None
  } else {
    Some({ x, y, width, height, })
  }
}

///|
/// Reconstruct a tile, with dimensions and offset in full-size display
/// pixels. Omit width or height to extend to the corresponding image edge.
/// Raises InvalidOption for missing pixels, invalid bounds, a nonpositive
/// step or incompatible options, Invalid for malformed image data, and
/// Unsupported for unavailable calibration or unsupported corrections.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let top = raw.scene(height=2)
///   let bottom = raw.scene(y=2, height=2, reuse=top.data)
///   assert_true(physical_equal(bottom.data, top.data))
/// }
/// ```
///
/// At step 1, demosaicing can use measured neighbors outside the requested
/// area. Larger steps reduce the image for interactive previews. When the
/// crop aligns with a Bayer grid and the corrections are pointwise, each
/// block averages the measured sites of each color directly, independent
/// of the demosaicer. The final partial block can borrow missing colors
/// from adjacent sites. Other geometries reduce the reconstructed scene.
/// Apply `scene_color().to_linear` before making linear-light edits.
///
/// At step 1, `reuse` lets the tile overwrite a buffer of exactly
/// width × height × 3 floats. The call allocates a new buffer if the step
/// is larger, the length differs or the buffer holds the source samples.
///
/// For a scene-linear export, set `linear=true` to retain values above
/// camera white before interpolation and binning. Use `scene_linear_color`
/// on the same image and profile to convert these samples.
pub fn RawImage::scene(
  self : RawImage,
  x~ : Int32 = 0,
  y~ : Int32 = 0,
  width? : Int32,
  height? : Int32,
  step~ : Int32 = 1,
  algorithm~ : Demosaicer = Bilinear,
  lens~ : Bool = true,
  highlights~ : Bool = false,
  reuse? : FixedArray[Float],
  linear~ : Bool = false,
) -> SceneTile raise DngError {
  self.scene_tiles(
    x~,
    y~,
    width?,
    height?,
    step~,
    algorithm~,
    lens~,
    highlights~,
    reuse?,
    linear~,
  ).0
}

///|
/// Two full-width overviews of the same display rows. Each is identical to
/// a separate call to `scene`. Corrected RGB rows can feed both grids before
/// the lens resampler discards them. For bands that will be joined, split
/// at multiples of both steps.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let (a, b) = raw.scene_pair(step=2, other_step=3)
///   assert_eq(a.data, raw.scene(step=2).data)
///   assert_eq(b.data, raw.scene(step=3).data)
/// }
/// ```
pub fn RawImage::scene_pair(
  self : RawImage,
  step~ : Int32,
  other_step~ : Int32,
  y~ : Int32 = 0,
  height? : Int32,
) -> (SceneTile, SceneTile) raise DngError {
  guard other_step > 0 else { raise InvalidOption("invalid scene step") }
  let (first, second) = self.scene_tiles(
    x=0,
    y~,
    height?,
    step~,
    algorithm=Bilinear,
    lens=true,
    highlights=false,
    linear=false,
    other_step~,
  )
  match second {
    Some(tile) => (first, tile)
    None => (first, self.scene(y~, height?, step=other_step))
  }
}

///|
fn RawImage::scene_tiles(
  self : RawImage,
  x~ : Int32,
  y~ : Int32,
  width? : Int32,
  height? : Int32,
  step~ : Int32,
  algorithm~ : Demosaicer,
  lens~ : Bool,
  highlights~ : Bool,
  reuse? : FixedArray[Float],
  linear~ : Bool,
  other_step? : Int32,
) -> (SceneTile, SceneTile?) raise DngError {
  guard self.data.length() > 0 else {
    raise InvalidOption("image has no decoded pixels")
  }
  let meta = self.meta
  let orientation = meta.orientation
  guard meta.render_geometry(false, lens~) is Some(g) &&
    g.bounds.layout(orientation) is Some(full) else {
    raise Invalid("invalid render geometry")
  }
  guard step > 0 && x >= 0 && x < full.width && y >= 0 && y < full.height else {
    raise InvalidOption("invalid scene origin or step")
  }
  let w = width.unwrap_or(full.width - x)
  let h = height.unwrap_or(full.height - y)
  guard w > 0 && w <= full.width - x && h > 0 && h <= full.height - y else {
    raise InvalidOption("scene rectangle exceeds the displayed image")
  }
  guard g.bounds.sensor_position(x, y, orientation) is Some((x0, y0)) &&
    g.bounds.sensor_position(x + w - 1, y + h - 1, orientation)
    is Some((x1, y1)) else {
    raise InvalidOption("invalid scene rectangle")
  }
  let area = Rect::{
    x: x0.min(x1),
    y: y0.min(y1),
    width: (x1 - x0).abs() + 1,
    height: (y1 - y0).abs() + 1,
  }
  guard area.layout(orientation) is Some(layout) else {
    raise Invalid("invalid scene layout")
  }
  let plan = self.lens.select(lens)
  let output = self.scene_output(
    plan,
    look=false,
    tone=if linear { Linear } else { Natural },
  )
  let across = (w - 1) / step + 1
  let down = (h - 1) / step + 1
  check_float_output(across, down)
  let size = across * down * 3
  let data = match reuse {
    Some(buffer) if step == 1 &&
      buffer.length() == size &&
      !(self.data is F32(src) && physical_equal(buffer, src)) => buffer
    _ => FixedArray::make(size, 0.0F)
  }
  let tile = SceneTile::{
    width: across,
    height: down,
    x,
    y,
    step,
    data,
    recovery: [],
  }
  let start_x = g.x.to_int() - meta.active.x + area.x
  let start_y = g.y.to_int() - meta.active.y + area.y
  // A Float sum of equal samples can stop growing after 2^24 additions.
  // Keep the usual preview rounding for bins up to 256 x 256. Larger
  // RGB bins share the scalar path below. Bayer site sums are already Double.
  fn large_bins(s : Int32) -> Bool {
    s.min(w) > 65536 / s.min(h)
  }
  let wide = large_bins(step)
  if step > 1 &&
    !highlights &&
    output.icc is None &&
    g.step_x == 1.0 &&
    g.step_y == 1.0 &&
    g.x == g.x.floor() &&
    g.y == g.y.floor() &&
    plan.stored.is_empty() &&
    plan.rgb.is_empty() &&
    !plan.linear.any(op => op is (Deform(_, _) | Trim(_) | Repair(_, _))) &&
    (
      (
        meta.bayer.is_bayer() &&
        meta.active.width >= 2 &&
        meta.active.height >= 2
      ) ||
      (
        !wide &&
        meta.bayer == NoCFA &&
        meta.color_planes == 3 &&
        algorithm == Bilinear
      )
    ) {
    let source = LinearSource::new(
      self,
      if meta.bayer == NoCFA {
        output.gains
      } else {
        unity_rgb
      },
      lens,
    )
    source.bin(tile, layout, area, start_x, start_y, output)
    return (tile, None)
  }
  let region = g.mosaic_region(area, meta, plan, algorithm, highlights)
  let frame = self.render_source(
    plan,
    output,
    { ..DevelopSettings::new(), algorithm, lens, highlights, },
    region?,
  )
  let scale = ScaleRows::new(
    meta,
    g,
    frame.channels + (if frame.recovered is Some(_) { 1 } else { 0 }),
    false,
    output.clip_camera && frame.channels > 1,
    [],
    window=area,
  )
  let direct = !wide && scale is None && frame.direct_rgb(output)
  if step == 1 && direct {
    for j in 0..<area.height {
      frame.prepare(start_y + j)
      frame.camera_row(
        data,
        layout.origin + j * layout.step_y,
        layout.step_x,
        start_x,
        start_y + j,
        area.width,
        output,
      )
    }
    return (tile, None)
  }
  let recovery = if frame.recovered is Some(_) && output.clip_camera {
    FixedArray::make(across * down, 0.0F)
  } else {
    []
  }
  let sums = if wide {
    FixedArray::make(size + recovery.length(), 0.0)
  } else {
    []
  }
  // A corrected overview still needs every full-resolution camera pixel.
  // Reuse the row conversion and round to Float before summing, as below.
  let pixels = if direct { FixedArray::make(area.width * 3, 0.0F) } else { [] }
  let bins = if direct {
    bin_spans(0, area.width, step, layout.step_x < 0)
  } else {
    []
  }
  let other = if direct && other_step is Some(s) && s > 1 && !large_bins(s) {
    let width = (w - 1) / s + 1
    let height = (h - 1) / s + 1
    check_float_output(width, height)
    let second = SceneTile::{
      width,
      height,
      x,
      y,
      step: s,
      data: FixedArray::make(width * height * 3, 0.0F),
      recovery: [],
    }
    Some((second, bin_spans(0, area.width, s, layout.step_x < 0)))
  } else {
    None
  }
  let values = FixedArray::make(frame.channels, 0.0)
  for j in 0..<area.height {
    if scale is Some(s) {
      s.prepare(frame, j, None)
    } else {
      frame.prepare(start_y + j)
    }
    let row = layout.origin + j * layout.step_y
    if direct {
      frame.camera_row(pixels, 0, 1, start_x, start_y + j, area.width, output)
      let row = if layout.step_y < 0 { area.height - 1 - j } else { j }
      tile.add_row(pixels, bins, row, orientation >= 5)
      if other is Some((second, spans)) {
        second.add_row(pixels, spans, row, orientation >= 5)
      }
      continue
    }
    for i in 0..<area.width {
      let excess = if scale is Some(s) {
        let base = i * s.channels
        for c in 0..<frame.channels {
          values[c] = s.values[base + c]
        }
        if frame.recovered is Some(_) {
          s.values[base + frame.channels]
        } else {
          0.0
        }
      } else {
        frame.read(start_x + i, start_y + j, values, 0)
      }
      if frame.preview_gain != 1.0 {
        for c in 0..<frame.channels {
          values[c] /= frame.preview_gain
        }
      }
      let RGB(r, g, b) = output.project(values)
      let RGB(r, g, b) = output.camera_value(r, g, b, excess)
      let p = row + i * layout.step_x
      if step == 1 {
        if !recovery.is_empty() {
          recovery[p] = Float::from_double(excess)
        }
        data[3 * p] = Float::from_double(r)
        data[3 * p + 1] = Float::from_double(g)
        data[3 * p + 2] = Float::from_double(b)
      } else {
        let block = p / w / step * across + p % w / step
        let k = block * 3
        if wide {
          if !recovery.is_empty() {
            sums[size + block] += excess
          }
          sums[k] += r
          sums[k + 1] += g
          sums[k + 2] += b
        } else {
          if !recovery.is_empty() {
            recovery[block] += Float::from_double(excess)
          }
          data[k] += Float::from_double(r)
          data[k + 1] += Float::from_double(g)
          data[k + 2] += Float::from_double(b)
        }
      }
    }
  }
  let first = { ..tile, recovery, }
  if step > 1 {
    first.finish_bins(w, h, sums)
  }
  if other is Some((second, _)) {
    second.finish_bins(w, h, [])
    return (first, Some(second))
  }
  (first, None)
}

///|
fn SceneTile::add_row(
  self : SceneTile,
  pixels : FixedArray[Float],
  bins : FixedArray[BinSpan],
  row : Int32,
  transpose : Bool,
) -> Unit {
  let v = row / self.step
  let data = self.data
  for u, xs in bins {
    let k = 3 *
      (if transpose { u * self.width + v } else { v * self.width + u })
    let mut r = data[k]
    let mut g = data[k + 1]
    let mut b = data[k + 2]
    for x in xs.start..<xs.end {
      r += pixels[3 * x]
      g += pixels[3 * x + 1]
      b += pixels[3 * x + 2]
    }
    data[k] = r
    data[k + 1] = g
    data[k + 2] = b
  }
}

///|
fn SceneTile::finish_bins(
  self : SceneTile,
  w : Int32,
  h : Int32,
  sums : FixedArray[Double],
) -> Unit {
  let step = self.step
  for j in 0..<self.height {
    let rows = step.min(h - j * step)
    for i in 0..<self.width {
      let cols = step.min(w - i * step)
      let block = j * self.width + i
      let k = block * 3
      if sums.is_empty() {
        let n = Float::from_int(rows * cols)
        if !self.recovery.is_empty() {
          self.recovery[block] /= n
        }
        for c in 0..<3 {
          self.data[k + c] /= n
        }
      } else {
        let n = (rows * cols).to_double()
        if !self.recovery.is_empty() {
          self.recovery[block] = Float::from_double(
            sums[self.data.length() + block] / n,
          )
        }
        for c in 0..<3 {
          self.data[k + c] = Float::from_double(sums[k + c] / n)
        }
      }
    }
  }
}
