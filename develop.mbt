// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Bilinear estimates missing channels from adjacent sites. Malvar applies
/// 5x5 gradient corrections. AHD selects directions by local homogeneity
/// in green and color differences. All three preserve the measured site.
#derive(Eq, Debug)
pub(all) enum Demosaicer {
  Bilinear
  Malvar
  AHD
}

///|
priv enum Reconstruction {
  Gray(Mosaic)
  Average(Mosaic)
  Filter(Mosaic)
  Adaptive(Ahd)
  FullColor(LinearSource)
  Pattern(PatternSource)
  Buffered(Array[FixedArray[Double]], Int32)
}

///|
fn Reconstruction::new(
  plane : Mosaic,
  stage : Stage,
  algorithm : Demosaicer,
) -> Reconstruction {
  if stage == Sensor {
    return Gray(plane)
  }
  match algorithm {
    Bilinear => Average(plane)
    Malvar => Filter(plane)
    AHD => Adaptive(Ahd::new(plane))
  }
}

///|
fn Reconstruction::prepare(self : Reconstruction, y : Int32) -> Unit {
  if self is Adaptive(a) {
    a.prepare(y)
  }
}

///|
fn Reconstruction::pixel(
  self : Reconstruction,
  x : Int32,
  y : Int32,
) -> (Double, Double, Double) {
  match self {
    Gray(p) => {
      let v = p.values[y * p.width + x]
      (v, v, v)
    }
    Average(p) => p.interpolate(x, y)
    Filter(p) => p.mhc(x, y)
    Adaptive(a) => a.pixel(x, y)
    FullColor(p) => p.pixel(x, y)
    Buffered(planes, width) => {
      let i = y * width + x
      (planes[0][i], planes[1][i], planes[2][i])
    }
    Pattern(p) => p.pixel(x, y)
  }
}

///|
/// Diagnostic stages retain the final crop and orientation for comparison.
/// LinearRaw uses unbalanced camera values for Sensor and Demosaic.
/// Two-plane diagnostics use R and G for the two camera planes and zero B.
/// A CFA Sensor view always shows the measured value in gray.
/// Only SRGB applies the camera matrix, profile tables and BaselineExposure.
#derive(Eq, Debug)
pub(all) enum Stage {
  Sensor
  Demosaic
  Balanced
  SRGB
}

///|
/// Natural lifts shadows and rolls bright colors towards white.
/// Clip applies only the sRGB transfer. Linear omits the transfer as well.
#derive(Eq, Debug)
pub(all) enum Tone {
  Natural
  Clip
  Linear
}

///|
/// Background for a selected transparency or semantic mask. Transparent
/// preserves unassociated RGB and a separate alpha plane for PNG export.
#derive(Eq, Debug)
pub(all) enum MaskBackground {
  Transparent
  Black
  White
}

///|
/// Interleaved RGB in display order. Alpha, if present, uses the same bit depth.
/// PPM carries only the color planes. For 16-bit output the high byte comes
/// first, matching the PNG and PPM file formats.
pub struct Image {
  width : Int32
  height : Int32
  bits : Int32
  pixels : Bytes
  alpha : Bytes?
  stage : Stage
  tone : Tone
  preview : EditPreview?
}

///|
fn srgb_transfer(x : Double) -> Double {
  if x <= 0.0031308 {
    12.92 * x
  } else {
    1.055 * @math.pow(x, 1.0 / 2.4) - 0.055
  }
}

///|
fn srgb_decode(code : Double) -> Double {
  if code <= 0.04045 {
    code / 12.92
  } else {
    @math.pow((code + 0.055) / 1.055, 2.4)
  }
}

///|
// Invert each RGB8 rounding boundary once. Even on the steepest part of
// the sRGB curve, successive boundaries are at least 1/(255*12.92) apart.
// A 1/4096 bin can therefore cross at most one. The final comparison uses
// the original double, not a quantized linear sample.
let srgb_thresholds : FixedArray[Double] = FixedArray::makei(256, i => {
  let code = (i.to_double() + 0.5) / 255.0
  if i == 255 {
    1.0
  } else {
    srgb_decode(code)
  }
})

///|
let srgb_bins : FixedArray[Int32] = {
  let mut code = 0
  FixedArray::makei(4096, i => {
    if i.to_double() / 4096.0 >= srgb_thresholds[code] {
      code += 1
    }
    code
  })
}

///|
fn quantize(x : Double, linear : Bool, max_code : Int32) -> Int32 {
  if x <= 0.0 {
    return 0
  }
  if x >= 1.0 {
    return max_code
  }
  if !linear && max_code == 255 {
    let code = srgb_bins[(x * 4096.0).to_int()]
    return if x >= srgb_thresholds[code] { code + 1 } else { code }
  }
  let value = if linear { x } else { srgb_transfer(x) }
  (value * max_code.to_double() + 0.5).to_int()
}

///|
/// RGB8 for a display that expects the sRGB transfer curve. Preserve the
/// selected stage's channels and leave the original export codes untouched.
pub fn Image::preview_rgb8(self : Image) -> Bytes {
  if self.bits == 8 {
    if self.tone != Linear {
      return self.pixels
    }
    let display = FixedArray::makei(256, i => {
      quantize(i.to_double() / 255.0, false, 255).to_byte()
    })
    return Bytes::makei(self.pixels.length(), i => {
      display[self.pixels[i].to_int()]
    })
  }
  Bytes::makei(self.pixels.length() / 2, i => {
    let v = (self.pixels[i * 2].to_int() << 8) | self.pixels[i * 2 + 1].to_int()
    if self.tone == Linear {
      quantize(v.to_double() / 65535.0, false, 255).to_byte()
    } else {
      ((v + 128) / 257).to_byte()
    }
  })
}

///|
/// A luminance-based curve with a slope of 2 at black, crossing (1, 1).
/// When a highlight would overflow, reduce chroma around the mapped luma
/// by the least amount that brings the brightest channel back in gamut.
fn natural(r : Double, g : Double, b : Double) -> (Double, Double, Double) {
  let y = (0.2126 * r + 0.7152 * g + 0.0722 * b).max(0.0)
  if y >= 1.0 {
    return (1.0, 1.0, 1.0)
  }
  let scale = (2.0 + y) / (1.0 + 2.0 * y)
  let peak = r.max(g).max(b)
  if peak * scale <= 1.0 {
    return (r * scale, g * scale, b * scale)
  }
  let luma = y * scale
  let chroma = (1.0 - luma) / (peak - y)
  (luma + chroma * (r - y), luma + chroma * (g - y), luma + chroma * (b - y))
}

///|
// The post-demosaic transform is shared with interactive previews. Keep
// signed values through matrix conversion, and quantize only at the end.
priv struct OutputTransform {
  profile : ColorTransform?
  look : ProfileLook?
  icc : IccProfile?
  hue_sat : HueSatTransform?
  profile_gain : ProfileGainTable?
  to_rimm : Array[Double]
  stage : Stage
  gains : Array[Double]
  gain : Double
  midtones : Double
  saturation : Double
  tone : Tone
}

///|
fn OutputTransform::new(
  camera : Camera,
  stage : Stage,
  tone : Tone,
  exposure : Double,
  brightness : Double,
  saturation : Double,
  single : Bool,
  temperature : Double?,
  tint : Double,
  maps~ : HueSatMaps? = None,
  profile_gain~ : ProfileGainTable? = None,
  look~ : ProfileLook? = None,
  icc~ : IccProfile? = None,
  output_referred~ : Bool = false,
) -> OutputTransform raise DngError {
  guard exposure >= -16.0 && exposure <= 16.0 else {
    raise InvalidOption("exposure must be between -16 and +16 stops")
  }
  guard brightness >= -1.0 && brightness <= 1.0 else {
    raise InvalidOption("brightness must be between -1 and +1")
  }
  guard saturation >= 0.0 && saturation <= 2.0 else {
    raise InvalidOption("saturation must be between 0 and 2")
  }
  let profile = if icc is Some(_) {
    guard stage == SRGB &&
      temperature is None &&
      tint == 0.0 &&
      !single &&
      look is None else {
      raise InvalidOption(
        "ICC requires sRGB without a DNG look or white balance override",
      )
    }
    None
  } else if camera.analog.length() == 1 {
    guard temperature is None && tint == 0.0 else {
      raise InvalidOption("monochrome data has no white balance")
    }
    None
  } else {
    match stage {
      Balanced | SRGB =>
        Some(color_transform(camera, single~, temperature?, tint~))
      _ => {
        check_white_options(temperature, tint)
        None
      }
    }
  }
  let hue_sat = if stage == SRGB && profile is Some(t) && maps is Some(m) {
    Some(m.prepare(t))
  } else {
    None
  }
  let gains = match profile {
    Some(t) => t.gains
    None => Array::make(camera.analog.length(), 1.0)
  }
  let ev = if stage == SRGB && icc is None { camera.baseline_ev } else { 0.0 }
  guard ev >= -32.0 && ev <= 32.0 else {
    raise Invalid("BaselineExposure out of range")
  }
  let profile_gain = if stage == SRGB && icc is None {
    profile_gain
  } else {
    None
  }
  let to_rimm = if profile_gain is Some(_) {
    let baseline = @math.pow(2.0, ev)
    inverse3(rimm_to_srgb(), "RIMM").map(v => v * baseline)
  } else {
    []
  }
  {
    profile,
    look,
    icc,
    hue_sat,
    profile_gain,
    to_rimm,
    stage,
    gains,
    gain: @math.pow(2.0, exposure + ev),
    midtones: @math.pow(2.0, 2.0 * brightness),
    saturation,
    // A profile curve or device transform supplies its own rendering.
    // Output-referred XYZ (DNG p. 47) also needs no scene tone mapping.
    tone: if tone == Natural &&
      (
        (stage == SRGB && output_referred) ||
        icc is Some(_) ||
        (look is Some(l) && l.curve is Some(_))
      ) {
      Clip
    } else {
      tone
    },
  }
}

///|
fn matrix_rgb(
  m : Array[Double],
  r : Double,
  g : Double,
  b : Double,
) -> (Double, Double, Double) {
  (
    m[0] * r + m[1] * g + m[2] * b,
    m[3] * r + m[4] * g + m[5] * b,
    m[6] * r + m[7] * g + m[8] * b,
  )
}

///|
fn OutputTransform::apply(
  self : OutputTransform,
  x : Double,
  y : Double,
  r : Double,
  g : Double,
  b : Double,
) -> (Double, Double, Double) {
  let (r, g, b) = if self.hue_sat is Some(m) {
    m.apply(r, g, b, self.look is Some(_))
  } else if self.stage == SRGB &&
    self.gains.length() == 3 &&
    self.profile is Some(t) {
    matrix_rgb(t.matrix, r, g, b)
  } else {
    (r, g, b)
  }
  // Look up the curve at baseline EV, independent of user edits. A scalar
  // gain commutes with a linear color matrix, so apply it directly in sRGB.
  let gain = if self.profile_gain is Some(m) {
    let (rr, gg, bb) = matrix_rgb(self.to_rimm, r, g, b)
    self.gain * m.gain(x, y, rr, gg, bb)
  } else {
    self.gain
  }
  let (r, g, b) = if self.look is Some(look) {
    look.apply(x, y, r * gain, g * gain, b * gain)
  } else {
    (r * gain, g * gain, b * gain)
  }
  let (r, g, b) = if self.midtones == 1.0 && self.saturation == 1.0 {
    (r, g, b)
  } else {
    // The rational midtone curve leaves black and white unchanged.
    // Scaling around luma adjusts chroma without shifting neutrals.
    let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
    let k = self.midtones
    let scale = k / (1.0 + (k - 1.0) * y.clamp(min=0.0, max=1.0))
    let s = self.saturation
    (
      (y + s * (r - y)) * scale,
      (y + s * (g - y)) * scale,
      (y + s * (b - y)) * scale,
    )
  }
  if self.tone == Natural {
    natural(r, g, b)
  } else {
    (r, g, b)
  }
}

///|
// Camera values after interpolation, before the color transform. Both
// full-resolution and resampled output must run the same lens operations.
priv struct RenderSource {
  meta : Metadata
  channels : Int32
  source : Reconstruction
  rows : WarpRows?
  before : Array[Correction]
  after : Array[Correction]
  warp : Warp?
  restore_green : Mosaic?
  geometry_ops : Array[Correction]
  gains : Array[Double]
}

///|
fn RenderSource::prepare(self : RenderSource, y : Int32) -> Unit {
  if self.rows is Some(cache) {
    cache.prepare(self.source, y, self.before, self.gains)
  } else {
    self.source.prepare(y)
  }
}

///|
fn RenderSource::read(
  self : RenderSource,
  source_x : Int32,
  source_y : Int32,
  dst : FixedArray[Double],
  i : Int32,
) -> Unit {
  let meta = self.meta
  let gains = self.gains
  let after = self.after
  if self.channels != 3 {
    for c in 0..<self.channels {
      let value = if self.rows is Some(cache) {
        cache.sample(cache.filter(source_x, source_y, c), c)
      } else {
        self.source.channel(source_x, source_y, c)
      }
      let value = if self.warp is Some(_) {
        value.clamp(min=0.0, max=gains[c])
      } else {
        value
      }
      dst[i + c] = correct_channel(
        after,
        source_x,
        source_y,
        meta.active.width,
        meta.active.height,
        c,
        gains[c],
        value,
      )
    }
    return
  }
  let (r, g, b) = if self.rows is Some(cache) {
    cache.pixel(source_x, source_y)
  } else {
    self.source.pixel(source_x, source_y)
  }
  let (r, g, b) = if self.warp is Some(_) {
    (
      r.clamp(min=0.0, max=gains[0]),
      g.clamp(min=0.0, max=gains[1]),
      b.clamp(min=0.0, max=gains[2]),
    )
  } else {
    (r, g, b)
  }
  let (r, g, b) = if !after.is_empty() {
    correct_rgb(
      after,
      source_x,
      source_y,
      meta.active.width,
      meta.active.height,
      gains,
      r,
      g,
      b,
    )
  } else {
    (r, g, b)
  }
  // Fuse the optional estimate only after the final DNG opcode.
  let g = if g == gains[1] && self.restore_green is Some(plane) {
    g.max(
      plane.highlight_green(
        source_x,
        source_y,
        self.geometry_ops,
        meta.opcode_plane(1),
      ),
    )
  } else {
    g
  }
  dst[i] = r
  dst[i + 1] = g
  dst[i + 2] = b
}

///|
/// Render a cropped, oriented RGB image. Exposure is measured in stops
/// relative to the camera baseline. Brightness (-1..1) adjusts midtones.
/// Saturation ranges from 0 (gray) through 1 (unchanged) to 2.
/// Use tone=Linear and bits=16 to inspect
/// the linear intermediate stages without an sRGB transfer curve.
/// Balanced and SRGB use color_transform with the supplied temperature,
/// tint and profile selection. Omit temperature for as-shot white balance.
/// Setting lens=false bypasses optional lens opcodes only.
/// SRGB applies embedded HueSatMaps before exposure unless hue_sat=false.
/// Set look=true to apply the embedded look table, tone curve and RGB tables.
/// An explicit ICC transform replaces DNG white balance, matrix, gain and look.
/// Set profile_gain=false to omit the spatial ProfileGainTableMap in SRGB.
/// Set highlights=true to estimate clipped green sites in near-neutral
/// highlights before demosaicing. Only the SRGB stage uses this estimate.
/// Set preview_edge to 1..2048 to retain an editable, downsampled view.
/// The default of zero requires no preview storage.
/// DefaultScale corrects the pixel aspect ratio. Set best_quality=true
/// to also apply the suggested BestQualityScale before orientation.
/// Select a zero-based sample for a CFA with more than one reading per site.
/// Pass a TIFF orientation (1–8) to override an incorrect camera tag.
pub fn RawImage::develop(
  self : RawImage,
  exposure~ : Double = 0.0,
  brightness~ : Double = 0.0,
  saturation~ : Double = 1.0,
  temperature? : Double,
  tint~ : Double = 0.0,
  single~ : Bool = false,
  hue_sat~ : Bool = true,
  profile_gain~ : Bool = true,
  look~ : Bool = false,
  icc~ : IccMode = Off,
  highlights~ : Bool = false,
  lens~ : Bool = true,
  stage~ : Stage = SRGB,
  algorithm~ : Demosaicer = Bilinear,
  tone~ : Tone = Natural,
  bits~ : Int32 = 8,
  orientation? : Int32,
  sample~ : Int32 = 0,
  best_quality~ : Bool = false,
  preview_edge~ : Int32 = 0,
  mask? : AuxiliaryImage,
  background~ : MaskBackground = Transparent,
) -> Image raise DngError {
  guard bits == 8 || bits == 16 else {
    raise InvalidOption("output depth must be 8 or 16 bits")
  }
  let result = self.render(
    exposure~,
    brightness~,
    saturation~,
    temperature?,
    tint~,
    single~,
    hue_sat~,
    profile_gain~,
    look~,
    icc~,
    highlights~,
    lens~,
    stage~,
    algorithm~,
    orientation?,
    sample~,
    best_quality~,
    tone~,
    bits~,
    preview_edge~,
    mask?,
    background~,
  )
  {
    width: result.width,
    height: result.height,
    bits,
    pixels: result.pixels,
    stage,
    tone: result.tone,
    alpha: result.alpha,
    preview: result.preview,
  }
}

///|
/// Linear RGB as little-endian IEEE 754 binary32, left to right and top to
/// bottom. Negative components and highlights above display white survive.
pub struct FloatImage {
  width : Int32
  height : Int32
  pixels : Bytes
  stage : Stage
}

///|
/// Render without an output transfer curve, display clipping or integer
/// quantization. Exposure and the optional camera look still take effect.
pub fn RawImage::develop_float(
  self : RawImage,
  exposure~ : Double = 0.0,
  brightness~ : Double = 0.0,
  saturation~ : Double = 1.0,
  temperature? : Double,
  tint~ : Double = 0.0,
  single~ : Bool = false,
  hue_sat~ : Bool = true,
  profile_gain~ : Bool = true,
  look~ : Bool = false,
  icc~ : IccMode = Off,
  highlights~ : Bool = false,
  lens~ : Bool = true,
  stage~ : Stage = SRGB,
  algorithm~ : Demosaicer = Bilinear,
  orientation? : Int32,
  sample~ : Int32 = 0,
  best_quality~ : Bool = false,
) -> FloatImage raise DngError {
  let result = self.render(
    exposure~,
    brightness~,
    saturation~,
    temperature?,
    tint~,
    single~,
    hue_sat~,
    profile_gain~,
    look~,
    icc~,
    highlights~,
    lens~,
    stage~,
    algorithm~,
    orientation?,
    sample~,
    best_quality~,
    tone=Linear,
    bits=32,
    preview_edge=0,
  )
  { width: result.width, height: result.height, pixels: result.pixels, stage, }
}

///|
priv struct Rendered {
  width : Int32
  height : Int32
  pixels : Bytes
  alpha : Bytes?
  tone : Tone
  preview : EditPreview?
}

///|
fn store_float(
  pixels : FixedArray[Byte],
  i : Int32,
  value : Double,
) -> Unit raise DngError {
  let bits = Float::from_double(value).reinterpret_as_int()
  guard (bits & 0x7f800000) != 0x7f800000 else {
    raise Invalid("linear output exceeds finite Float32 range")
  }
  pixels[i] = bits.to_byte()
  pixels[i + 1] = (bits >> 8).to_byte()
  pixels[i + 2] = (bits >> 16).to_byte()
  pixels[i + 3] = (bits >> 24).to_byte()
}

///|
fn RawImage::render(
  self : RawImage,
  exposure~ : Double,
  brightness~ : Double,
  saturation~ : Double,
  temperature? : Double,
  tint~ : Double,
  single~ : Bool,
  hue_sat~ : Bool,
  profile_gain~ : Bool,
  look~ : Bool,
  icc~ : IccMode,
  highlights~ : Bool,
  lens~ : Bool,
  stage~ : Stage,
  algorithm~ : Demosaicer,
  tone~ : Tone,
  bits~ : Int32,
  orientation? : Int32,
  sample~ : Int32,
  best_quality~ : Bool,
  preview_edge~ : Int32,
  mask? : AuxiliaryImage,
  background~ : MaskBackground = Transparent,
) -> Rendered raise DngError {
  let meta = self.meta
  guard sample == 0 ||
    (meta.bayer != NoCFA && sample > 0 && sample < meta.samples_per_pixel) else {
    raise InvalidOption("expected a valid CFA sample plane")
  }
  let plan = self.lens.select(lens, sensor=stage == Sensor)
  guard meta.render_geometry(best_quality, lens~) is Some(g) else {
    raise Invalid("invalid render geometry")
  }
  // Diagnostic stages share the final field of view. In the sensor view
  // account for list-3 trims, but do not apply its RGB mappings or warps.
  let geometry = if stage == Sensor {
    {
      ..g,
      x: g.x + (plan.bounds.x - plan.sensor.x).to_double(),
      y: g.y + (plan.bounds.y - plan.sensor.y).to_double(),
    }
  } else {
    g
  }
  let crop = geometry.bounds
  guard crop.layout(orientation.unwrap_or(meta.orientation)) is Some(layout) else {
    raise InvalidOption("orientation must be between 1 and 8")
  }
  guard icc == Off || (!highlights && !look) else {
    raise InvalidOption(
      "ICC cannot be combined with highlight recovery or a DNG look",
    )
  }
  guard stage == SRGB || !look else {
    raise InvalidOption("a camera look requires the sRGB stage")
  }
  let icc = self.icc.select(icc)
  let masks = if look || preview_edge != 0 {
    self.masks.map(m => m.for_output(meta, plan, stage == Sensor, sample))
  } else {
    self.masks
  }
  let output = OutputTransform::new(
    meta.camera,
    stage,
    tone,
    exposure,
    brightness,
    saturation,
    single,
    temperature,
    tint,
    icc~,
    output_referred=meta.colorimetric_reference != 0,
    look=if look { self.chosen().prepare_look(masks) } else { None },
    maps=if hue_sat { self.chosen().hue_sat } else { None },
    profile_gain=if profile_gain { self.chosen().gain } else { None },
  )
  // The reconstruction buffer starts at the trimmed origin. Spatial
  // profiles and semantic masks remain registered to ActiveArea after
  // List 2 and 3 trims (DNG pp. 18, 72). Do not shift the sample reads.
  let profile_geometry = {
    ..g,
    x: g.x + plan.bounds.x.to_double(),
    y: g.y + plan.bounds.y.to_double(),
  }
  guard mask is Some(_) || background == Transparent else {
    raise InvalidOption("a background requires a mask")
  }
  guard mask is None || preview_edge == 0 else {
    raise InvalidOption("a masked render requires full resolution")
  }
  let (opacity, selection) = match mask {
    None => (None, None)
    Some(layer) =>
      match layer.info.role {
        Transparency | ReducedTransparency =>
          (Some(Opacity::new(layer, meta, plan, stage == Sensor, sample)), None)
        Semantic =>
          (
            None,
            Some(
              layer.plane(meta).for_output(meta, plan, stage == Sensor, sample),
            ),
          )
        _ => raise InvalidOption("expected a transparency or semantic mask")
      }
  }
  // Keep only the measured plane in CFA Sensor views. Other stages retain
  // the camera's actual plane count through correction, scaling and edits.
  let channels = if stage == Sensor && meta.bayer != NoCFA {
    1
  } else {
    meta.color_planes
  }
  let preview = if preview_edge == 0 {
    None
  } else {
    Some(
      EditPreview::new(
        self,
        output,
        orientation.unwrap_or(meta.orientation),
        preview_edge,
        profile_geometry,
        masks,
        channels,
      ),
    )
  }
  // RawToPreviewGain scales the stored preview samples (DNG p. 67).
  // Restore camera values before ICC, value-dependent HSV tables and the
  // edit cache. Keep the sensor and intermediate views in their own units.
  let preview_gain = if stage == SRGB {
    self.chosen().preview_gain
  } else {
    1.0
  }
  guard preview_gain >= 1.0 / 4294967296.0 && preview_gain <= 4294967296.0 else {
    raise Invalid("RawToPreviewGain exceeds the rendering range of ±32 stops")
  }
  let gains = output.gains
  let (source, recovered) = if !meta.bayer.is_bayer() {
    guard algorithm == Bilinear && !highlights else {
      raise InvalidOption(
        "Malvar, AHD and green highlight recovery require a Bayer mosaic",
      )
    }
    if meta.bayer == NoCFA {
      (
        Reconstruction::FullColor(
          LinearSource::new(self, gains, lens, opacity?),
        ),
        None,
      )
    } else {
      let plane = self.mosaic(gains, lens, sample, opacity?)
      if stage == Sensor {
        (Reconstruction::Gray(plane), None)
      } else {
        (
          Reconstruction::Pattern(
            PatternSource::new({ ..meta, active: plan.sensor, }, plane, gains),
          ),
          None,
        )
      }
    }
  } else {
    let plane = self.mosaic(gains, lens, sample, opacity?)
    let recovered = if highlights && stage == SRGB {
      let shot = if (temperature is None && tint == 0.0 && !single) ||
        (meta.camera.neutral.is_empty() && meta.camera.white_xy.is_empty()) {
        gains
      } else {
        color_transform(meta.camera).gains
      }
      self.recover_green(plane, gains, shot, plan~, sample~, opacity?)
      Some(plane)
    } else {
      None
    }
    (Reconstruction::new(plane, stage, algorithm), recovered)
  }
  let ops = if stage == Sensor { [] } else { plan.rgb }
  let permuted = rgb_filters(meta.cfa_plane_color) &&
    meta.cfa_plane_color != [0, 1, 2]
  let buffered = (permuted && !ops.is_empty()) ||
    ops.any(op => op is Trim(_) || (op is Deform(w, _) && !w.streaming)) ||
    ops.filter(op => op is Deform(_, _)).length() > 1
  let mut warp : Warp? = None
  let before = []
  let after = []
  let source = if buffered {
    source.corrected(plan, meta, gains, opacity?)
  } else {
    let has_warp = ops.any(op => op is Deform(_, _))
    for op in ops {
      if op is Deform(w, _) {
        warp = Some(w)
      } else if has_warp && warp is None {
        before.push(op)
      } else {
        after.push(op)
      }
    }
    source
  }
  let rows = if warp is Some(op) &&
    (op.low != 1.0 || op.high != 1.0 || !before.is_empty()) {
    Some(
      WarpRows::new(
        op,
        plan.sensor.width,
        plan.sensor.height,
        channels~,
        opacity?,
      ),
    )
  } else {
    None
  }
  let restore_green = if !ops.is_empty() { recovered } else { None }
  let stride = 3 * (bits / 8)
  let max_code = if bits == 8 { 255 } else { 65535 }
  let linear = tone == Linear
  let pixels : FixedArray[Byte] = FixedArray::make(
    crop.width * crop.height * stride,
    0,
  )
  let frame = RenderSource::{
    channels,
    meta: { ..meta, active: plan.sensor, },
    geometry_ops: ops,
    source,
    rows,
    before,
    after,
    warp,
    restore_green,
    gains,
  }
  let values = FixedArray::make(channels, 0.0)
  let alpha = if mask is Some(_) && background == Transparent {
    Some(FixedArray::make(crop.width * crop.height * (bits / 8), b'\x00'))
  } else {
    None
  }
  let scale = ScaleRows::new(meta, geometry, channels, opacity is Some(_))
  let start_x = geometry.x.to_int() - meta.active.x
  let start_y = geometry.y.to_int() - meta.active.y
  for y in 0..<crop.height {
    if scale is Some(s) {
      s.prepare(frame, y, opacity)
    } else {
      frame.prepare(start_y + y)
    }
    let row = layout.origin + y * layout.step_y
    for x in 0..<crop.width {
      let u = profile_geometry.x + (x.to_double() + 0.5) * geometry.step_x
      let v = profile_geometry.y + (y.to_double() + 0.5) * geometry.step_y
      let mut a = 1.0
      if scale is Some(s) {
        let base = x * s.channels
        if opacity is Some(_) {
          a = s.values[base + s.channels - 1]
          for c in 0..<values.length() {
            values[c] = if a > 0.0 { s.values[base + c] / a } else { 0.0 }
          }
        } else {
          for c in 0..<values.length() {
            values[c] = s.values[base + c]
          }
        }
      } else {
        frame.read(start_x + x, start_y + y, values, 0)
        if opacity is Some(layer) {
          a = layer.at(start_x + x, start_y + y)
        }
      }
      if selection is Some(plane) {
        a = plane.weight(u, v)
      }
      if preview_gain != 1.0 {
        for c in 0..<values.length() {
          values[c] /= preview_gain
        }
      }
      if preview is Some(p) {
        p.add(x, y, values)
      }
      let (r, g, b) = output.project(values)
      let (r, g, b) = output.apply(u, v, r, g, b)
      let i = (row + x * layout.step_x) * stride
      if bits == 32 {
        store_float(pixels, i, r)
        store_float(pixels, i + 4, g)
        store_float(pixels, i + 8, b)
        continue
      }
      if alpha is Some(plane) {
        let code = quantize(a, true, max_code)
        let offset = i / 3
        if bits == 8 {
          plane[offset] = code.to_byte()
        } else {
          plane[offset] = (code >> 8).to_byte()
          plane[offset + 1] = code.to_byte()
        }
      } else if background != Transparent {
        // Composite in linear light, before the sRGB transfer function.
        let bg = if background == White { 1.0 - a } else { 0.0 }
        store_rgb(
          pixels,
          i,
          bits,
          linear,
          max_code,
          r.clamp(min=0.0, max=1.0) * a + bg,
          g.clamp(min=0.0, max=1.0) * a + bg,
          b.clamp(min=0.0, max=1.0) * a + bg,
        )
        continue
      }
      store_rgb(pixels, i, bits, linear, max_code, r, g, b)
    }
  }
  {
    width: layout.width,
    height: layout.height,
    pixels: Bytes::from_array(pixels[:]),
    tone: output.tone,
    alpha: alpha.map(a => Bytes::from_array(a[:])),
    preview,
  }
}

///|
fn store_rgb(
  pixels : FixedArray[Byte],
  i : Int32,
  bits : Int32,
  linear : Bool,
  max_code : Int32,
  r : Double,
  g : Double,
  b : Double,
) -> Unit {
  let ri = quantize(r, linear, max_code)
  let gi = quantize(g, linear, max_code)
  let bi = quantize(b, linear, max_code)
  if bits == 8 {
    pixels[i] = ri.to_byte()
    pixels[i + 1] = gi.to_byte()
    pixels[i + 2] = bi.to_byte()
  } else {
    pixels[i] = (ri >> 8).to_byte()
    pixels[i + 1] = ri.to_byte()
    pixels[i + 2] = (gi >> 8).to_byte()
    pixels[i + 3] = gi.to_byte()
    pixels[i + 4] = (bi >> 8).to_byte()
    pixels[i + 5] = bi.to_byte()
  }
}
