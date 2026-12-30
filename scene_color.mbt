// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Reusable color settings for scene rows, independent of the RAW samples.
/// Temperature in kelvins and tint are zero when no camera white is available.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let color = raw.scene_color(temperature=5000.0, tint=10.0)
///   assert_eq((color.temperature, color.tint), (5000.0, 10.0))
/// }
/// ```
pub struct SceneColor {
  temperature : Double
  tint : Double
  priv out : OutputTransform
  priv balance : Array[Double]
  priv geometry : RenderGeometry
  priv transpose : Bool
}

///|
fn RawImage::scene_output(
  self : RawImage,
  plan : OpcodePlan,
  temperature? : Double,
  tint~ : Double = 0.0,
  look? : Bool,
  tone~ : Tone = Natural,
) -> OutputTransform raise DngError {
  let selected = self.chosen()
  let enabled = look.unwrap_or(selected.default_look(SRGB, tone))
  let masks = if enabled {
    self.masks.map(m => m.for_output(self.meta, plan, false, 0))
  } else {
    self.masks
  }
  OutputTransform::new(
    self.meta.camera,
    { ..DevelopSettings::new(), temperature, tint, },
    tone,
    output_referred=self.meta.colorimetric_reference != 0,
    selected~,
    masks~,
    look=enabled,
  )
}

///|
/// Prepare the two row transforms for a shot-balanced scene. Changing
/// temperature, tint, profile or look does not re-run reconstruction.
/// Use the same lens setting as scene to align spatial profiles and masks.
/// A camera with more or fewer than three planes has already been projected
/// to RGB, so its original planes cannot be rebalanced here.
/// Raises InvalidOption for invalid white settings, profile indices or
/// changes requiring three camera planes, Invalid for malformed metadata,
/// and Unsupported for missing calibration or unsupported corrections.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let daylight = raw.scene_color(profile=0, temperature=5500.0)
///   assert_eq(daylight.temperature, 5500.0)
/// }
/// ```
pub fn RawImage::scene_color(
  self : RawImage,
  temperature? : Double,
  tint~ : Double = 0.0,
  profile? : Int32,
  look? : Bool,
  lens~ : Bool = true,
) -> SceneColor raise DngError {
  self.prepare_scene_color(Natural, temperature?, tint~, profile?, look?, lens~)
}

///|
/// Color passes for `scene(linear=true)` from the same profile. Call
/// `to_linear` before edits and `to_display` after them. The latter applies
/// the optional camera look without a display tone curve. The default
/// enables the look for HDR camera profiles only. White balance follows
/// the same rules as `scene_color`.
pub fn RawImage::scene_linear_color(
  self : RawImage,
  temperature? : Double,
  tint~ : Double = 0.0,
  look? : Bool,
  lens~ : Bool = true,
) -> SceneColor raise DngError {
  self.prepare_scene_color(
    Linear,
    temperature?,
    tint~,
    look=look.unwrap_or(self.chosen().info.hdr),
    lens~,
  )
}

///|
fn RawImage::prepare_scene_color(
  self : RawImage,
  tone : Tone,
  temperature? : Double,
  tint~ : Double,
  profile? : Int32,
  look? : Bool,
  lens~ : Bool,
) -> SceneColor raise DngError {
  let selected = match profile {
    Some(p) => self.with_profile(p)
    None => self
  }
  let meta = self.meta
  let change = temperature is Some(_) ||
    tint != 0.0 ||
    selected.meta.selected_profile != meta.selected_profile
  guard !change || meta.color_planes == 3 else {
    raise InvalidOption(
      "scene white balance and profile changes need three camera planes",
    )
  }
  let plan = self.lens.select(lens)
  let out = selected.scene_output(plan, temperature?, tint~, look?, tone~)
  let balance = if change {
    let shot = self.scene_output(plan, look=false, tone~)
    out.gains.mapi((i, gain) => gain / shot.gains[i])
  } else {
    []
  }
  guard meta.render_geometry(false, lens~) is Some(g) &&
    g.bounds.layout(meta.orientation) is Some(layout) else {
    raise Invalid("invalid render geometry")
  }
  // The editor addresses pixel centers in the oriented picture. Spatial
  // maps instead use unrotated locations relative to the ActiveArea.
  let flip_x = layout.step_x < 0
  let flip_y = layout.step_y < 0
  let geometry = {
    ..g,
    x: g.x + plan.bounds.x.to_double() + (if flip_x { g.width } else { 0.0 }),
    y: g.y + plan.bounds.y.to_double() + (if flip_y { g.height } else { 0.0 }),
    step_x: if flip_x {
      -g.step_x
    } else {
      g.step_x
    },
    step_y: if flip_y {
      -g.step_y
    } else {
      g.step_y
    },
  }
  let (temperature, tint) = match out.profile {
    Some(p) => (p.temperature, p.tint)
    None => (0.0, 0.0)
  }
  {
    temperature,
    tint,
    out,
    balance,
    geometry,
    transpose: meta.orientation >= 5,
  }
}

///|
/// True when the display pass is just the built-in Natural tone curve.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   assert_true(raw.scene_color(look=false).plain())
/// }
/// ```
pub fn SceneColor::plain(self : SceneColor) -> Bool {
  self.out.look is None && self.out.tone == Natural
}

///|
/// Convert count interleaved RGB triples to signed linear sRGB in place.
/// The first center is (x, y), with the top-left pixel at (0.5, 0.5).
/// Move by (dx, dy) per pixel, in the original oriented image's coordinates.
/// The row must have room for at least count triples. If highlights
/// were recovered, pass the corresponding SceneTile::recovery_row.
/// Without that information only values still above white are visible.
/// The call aborts for a negative count, a short row or a nonempty
/// recovery view with fewer than count entries.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let row = raw.scene(height=1)
///   raw.scene_color().to_linear(row.data, row.width, 0.5, 0.5, 1.0, 0.0)
///   assert_true(row.data[0] > 0.0F)
/// }
/// ```
pub fn SceneColor::to_linear(
  self : SceneColor,
  row : FixedArray[Float],
  count : Int32,
  x : Double,
  y : Double,
  dx : Double,
  dy : Double,
  recovery~ : ArrayView[Float] = [],
) -> Unit {
  guard recovery.is_empty() || recovery.length() >= count else {
    abort("scene recovery needs one value per pixel")
  }
  let line = self.line(row, count, x, y, dx, dy)
  self.out.linear_row(
    row,
    count,
    self.geometry,
    line,
    self.balance,
    recovery,
    scene=true,
  )
}

///|
/// Apply the display look and tone curve after linear edits, in place.
/// The position and count have the same meaning as for to_linear. The
/// result still needs the sRGB transfer function before byte encoding.
/// The call aborts for a negative count or fewer than count RGB triples.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let color = raw.scene_color()
///   let row = raw.scene(height=1)
///   color.to_linear(row.data, row.width, 0.5, 0.5, 1.0, 0.0)
///   color.to_display(row.data, row.width, 0.5, 0.5, 1.0, 0.0)
///   assert_true(row.data[0] > 0.0F && row.data[0] <= 1.0F)
/// }
/// ```
pub fn SceneColor::to_display(
  self : SceneColor,
  row : FixedArray[Float],
  count : Int32,
  x : Double,
  y : Double,
  dx : Double,
  dy : Double,
) -> Unit {
  let line = self.line(row, count, x, y, dx, dy)
  self.out.display_row(row, count, self.geometry, line, rounding=SceneFloat)
}

///|
#valtype
priv struct PixelLine {
  x : Double
  y : Double
  dx : Double
  dy : Double
}

///|
fn SceneColor::line(
  self : SceneColor,
  row : FixedArray[Float],
  count : Int32,
  x : Double,
  y : Double,
  dx : Double,
  dy : Double,
) -> PixelLine {
  guard count >= 0 && count <= row.length() / 3 else {
    abort("scene row needs three values per pixel")
  }
  if self.transpose {
    { x: y, y: x, dx: dy, dy: dx, }
  } else {
    { x, y, dx, dy, }
  }
}

///|
// Specialize the same two passes for a compact scene (Float) and for
// full-precision development (Double). Neither needs a converted copy.
priv trait RowChannel {
  fn read(Self) -> Double
  fn write(Double) -> Self
}

///|
impl RowChannel for Float with fn read(v) {
  v.to_double()
}

///|
impl RowChannel for Float with fn write(v) {
  Float::from_double(v)
}

///|
impl RowChannel for Double with fn read(v) {
  v
}

///|
impl RowChannel for Double with fn write(v) {
  v
}

///|
// Three camera channels can be written directly if they need no further
// projection. Scaling, post-warp corrections and recovery use read().
fn RenderSource::direct_rgb(self : RenderSource, out : OutputTransform) -> Bool {
  self.channels == 3 &&
  (self.warp is None || self.preview_gain == 1.0) &&
  self.after.is_empty() &&
  self.recovered is None &&
  out.icc is None
}

///|
fn RenderSource::camera_pixel(
  self : RenderSource,
  x : Int32,
  y : Int32,
  out : OutputTransform,
) -> RGB {
  let RGB(r, g, b) = self.source.pixel(x, y)
  let gain = self.preview_gain
  if gain == 1.0 {
    out.camera_value(r, g, b, 0.0)
  } else {
    out.camera_value(r / gain, g / gain, b / gain, 0.0)
  }
}

///|
// An identity warp still clips the camera channels. Within the Bayer
// border write red/blue and green sites in separate passes, so each pass
// has fixed channel offsets and needs no RGB allocation per pixel.
fn[T : RowChannel] Mosaic::clipped_row(
  self : Mosaic,
  dst : FixedArray[T],
  start : Int32,
  stride : Int32,
  x : Int32,
  y : Int32,
  count : Int32,
  limits : RGB,
) -> Unit {
  let RGB(hr, hg, hb) = limits
  let base = y * self.width + x
  let phase = self.bayer.phase(x, y)
  let color = phase & 2 // red row (0) or blue row (2)
  let other = 2 - color
  let color_limit = if color == 0 { hr } else { hb }
  let other_limit = if color == 0 { hb } else { hr }
  let first = if phase is (1 | 2) { 1 } else { 0 }
  for p = first; p < count; p = p + 2 {
    let i = base + p
    let k = (start + p * stride) * 3
    dst[k + color] = T::write(self.values[i].clamp(min=0.0, max=color_limit))
    dst[k + 1] = T::write(self.adjacent_mean(i).clamp(min=0.0, max=hg))
    dst[k + other] = T::write(
      self.diagonal_mean(i).clamp(min=0.0, max=other_limit),
    )
  }
  for p = 1 - first; p < count; p = p + 2 {
    let i = base + p
    let k = (start + p * stride) * 3
    let h = self.pair_sum(i, 1) * 0.5
    let v = self.pair_sum(i, self.width) * 0.5
    dst[k + color] = T::write(h.clamp(min=0.0, max=color_limit))
    dst[k + 1] = T::write(self.values[i].clamp(min=0.0, max=hg))
    dst[k + other] = T::write(v.clamp(min=0.0, max=other_limit))
  }
}

///|
fn[T : RowChannel] RenderSource::camera_row(
  self : RenderSource,
  dst : FixedArray[T],
  start : Int32,
  stride : Int32,
  left : Int32,
  top : Int32,
  count : Int32,
  out : OutputTransform,
) -> Unit {
  let x = left - self.origin_x
  let y = top - self.origin_y
  let j = self.source.local_y(y)
  if self.warp is Some(_) {
    // Clamping after a warp precedes camera clipping. With no intervening
    // operations we can combine the two upper bounds once for this row.
    let gains = self.gains
    let limits = out.camera_value(gains[0], gains[1], gains[2], 0.0)
    if self.rows is None &&
      self.source is Average(m, _) &&
      x > 0 &&
      x + count < m.width &&
      j > 0 &&
      j + 1 < m.height {
      m.clipped_row(dst, start, stride, x, j, count, limits)
      return
    }
    let RGB(hr, hg, hb) = limits
    for p in 0..<count {
      let RGB(r, g, b) = if self.rows is Some(cache) {
        cache.pixel(left + p, top)
      } else {
        self.source.pixel(x + p, y)
      }
      let i = (start + p * stride) * 3
      dst[i] = T::write(r.clamp(min=0.0, max=hr))
      dst[i + 1] = T::write(g.clamp(min=0.0, max=hg))
      dst[i + 2] = T::write(b.clamp(min=0.0, max=hb))
    }
    return
  }
  // Most default crops leave a full interpolation border. Resolve the
  // reconstruction and the start of the alternating CFA row only once.
  if self.source is Average(m, _) &&
    self.preview_gain == 1.0 &&
    x > 0 &&
    x + count < m.width &&
    j > 0 &&
    j + 1 < m.height {
    let site = m.bayer.phase(x, j)
    let base = j * m.width + x
    for p in 0..<count {
      let RGB(r, g, b) = m.interior(base + p, site ^ (p & 1))
      let RGB(r, g, b) = out.camera_value(r, g, b, 0.0)
      let i = (start + p * stride) * 3
      dst[i] = T::write(r)
      dst[i + 1] = T::write(g)
      dst[i + 2] = T::write(b)
    }
    return
  }
  for p in 0..<count {
    let RGB(r, g, b) = self.camera_pixel(x + p, y, out)
    let i = (start + p * stride) * 3
    dst[i] = T::write(r)
    dst[i + 1] = T::write(g)
    dst[i + 2] = T::write(b)
  }
}

///|
fn[T : RowChannel] OutputTransform::linear_row(
  self : OutputTransform,
  row : FixedArray[T],
  count : Int32,
  g : RenderGeometry,
  line : PixelLine,
  balance : Array[Double],
  excess : ArrayView[T],
  scene~ : Bool = false,
) -> Unit {
  // Resolve the common matrix-only transform once per row. Preserve the
  // original multiplication order, including the final exposure scalar.
  if excess.length() == 0 &&
    self.profile_gain is None &&
    self.matrix is Some(matrix) {
    let gain = self.gain
    if !balance.is_empty() {
      let red = balance[0]
      let green = balance[1]
      let blue = balance[2]
      let recover = scene && self.clip_camera
      for p in 0..<count {
        let i = p * 3
        let r = T::read(row[i])
        let g = T::read(row[i + 1])
        let b = T::read(row[i + 2])
        // Recovered highlights use the original white as their limit.
        let extra = if recover { r.max(g).max(b).max(1.0) - 1.0 } else { 0.0 }
        let RGB(r, g, b) = self.camera_value(
          r * red,
          g * green,
          b * blue,
          extra,
        )
        let RGB(r, g, b) = if extra > 0.0 {
          self.linear_rgb(0.0, 0.0, r, g, b, 1.0 + extra)
        } else {
          let RGB(r, g, b) = matrix.apply(r, g, b)
          RGB(r * gain, g * gain, b * gain)
        }
        row[i] = T::write(r)
        row[i + 1] = T::write(g)
        row[i + 2] = T::write(b)
      }
      return
    }
    for p in 0..<count {
      let i = p * 3
      let RGB(r, g, b) = matrix.apply(
        T::read(row[i]),
        T::read(row[i + 1]),
        T::read(row[i + 2]),
      )
      row[i] = T::write(r * gain)
      row[i + 1] = T::write(g * gain)
      row[i + 2] = T::write(b * gain)
    }
    return
  }
  let { x, y, dx, dy, } = line
  for p in 0..<count {
    let i = p * 3
    let u = g.x + (x + p.to_double() * dx) * g.step_x
    let v = g.y + (y + p.to_double() * dy) * g.step_y
    let r = T::read(row[i])
    let green = T::read(row[i + 1])
    let b = T::read(row[i + 2])
    let extra = if !self.clip_camera {
      0.0
    } else if !excess.is_empty() {
      T::read(excess[p])
    } else if scene && self.gains.length() == 3 {
      // An RGB-only editor can still preserve unscaled recovered values.
      r.max(green).max(b).max(1.0) - 1.0
    } else {
      0.0
    }
    let RGB(r, green, b) = if balance.is_empty() {
      RGB(r, green, b)
    } else {
      self.camera_value(
        r * balance[0],
        green * balance[1],
        b * balance[2],
        extra,
      )
    }
    let headroom = 1.0 + extra
    let RGB(r, green, b) = self.linear_rgb(u, v, r, green, b, headroom)
    row[i] = T::write(r)
    row[i + 1] = T::write(green)
    row[i + 2] = T::write(b)
  }
}

///|
fn[T : RowChannel] OutputTransform::display_row(
  self : OutputTransform,
  row : FixedArray[T],
  count : Int32,
  g : RenderGeometry,
  line : PixelLine,
  rounding~ : ProfileRounding = Exact,
) -> Unit {
  if self.look is None && self.midtones == 1.0 && self.saturation == 1.0 {
    if self.tone == Natural {
      for p in 0..<count {
        let i = p * 3
        let RGB(r, g, b) = natural(
          T::read(row[i]),
          T::read(row[i + 1]),
          T::read(row[i + 2]),
        )
        row[i] = T::write(r)
        row[i + 1] = T::write(g)
        row[i + 2] = T::write(b)
      }
    }
    return
  }
  // With only negative BaselineExposure the display curve has no table,
  // masks or coordinates. Select it once for the whole row.
  if self.tone == Natural &&
    self.midtones == 1.0 &&
    self.saturation == 1.0 &&
    self.look is Some(look) &&
    !look.hdr &&
    look.shadow_gain < 1.0 &&
    look.table is None &&
    look.curve is None &&
    look.rgb is None {
    let to_rimm = look.to_rimm
    let to_srgb = look.to_srgb
    let gain = look.shadow_gain
    for p in 0..<count {
      let i = p * 3
      let RGB(r, g, b) = to_rimm.apply(
        T::read(row[i]),
        T::read(row[i + 1]),
        T::read(row[i + 2]),
      )
      let RGB(r, g, b) = tone_channels(false, gain, None, r, g, b)
      let RGB(r, g, b) = to_srgb.apply(r, g, b)
      let RGB(r, g, b) = natural(r, g, b)
      row[i] = T::write(r)
      row[i + 1] = T::write(g)
      row[i + 2] = T::write(b)
    }
    return
  }
  // Guard rounding only when the profile is the last operation
  // before the indicated conversion.
  let rounding = if self.tone == Clip &&
    self.midtones == 1.0 &&
    self.saturation == 1.0 &&
    self.look is Some(look) &&
    !look.hdr &&
    (
      look.quick_srgb ||
      (
        look.rgb is Some(tables) &&
        tables.shared_grid &&
        tables.tables[0].gamma == 3
      )
    ) {
    rounding
  } else {
    Exact
  }
  let { x, y, dx, dy, } = line
  for p in 0..<count {
    let i = p * 3
    let u = g.x + (x + p.to_double() * dx) * g.step_x
    let v = g.y + (y + p.to_double() * dy) * g.step_y
    let RGB(r, green, b) = self.display_rgb(
      u,
      v,
      T::read(row[i]),
      T::read(row[i + 1]),
      T::read(row[i + 2]),
      rounding~,
    )
    row[i] = T::write(r)
    row[i + 1] = T::write(green)
    row[i + 2] = T::write(b)
  }
}
