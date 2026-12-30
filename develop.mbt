// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Choose a Bayer interpolation method. Bilinear averages nearby sites,
/// Malvar applies 5×5 gradient corrections, and AHD selects directions by
/// local homogeneity in green and color differences. All three preserve
/// the measured channel.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let image = raw.develop(algorithm=@moondng.Malvar, stage=@moondng.Demosaic)
///   assert_eq(image.width, 4)
/// }
/// ```
#derive(Eq, Debug)
pub(all) enum Demosaicer {
  Bilinear
  Malvar
  AHD
}

///|
priv enum Reconstruction {
  Gray(Mosaic)
  Average(Mosaic, BayerBand?)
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
    Bilinear => Average(plane, None)
    Malvar => Filter(plane)
    AHD => Adaptive(Ahd::new(plane))
  }
}

///|
fn Reconstruction::prepare(self : Reconstruction, y : Int32) -> Unit {
  if self is Adaptive(a) {
    a.prepare(y)
  } else if self is Average(plane, Some(band)) {
    band.prepare(plane, y)
  }
}

///|
#inline
fn Reconstruction::local_y(self : Reconstruction, y : Int32) -> Int32 {
  if self is Average(_, Some(band)) {
    y - band.top
  } else {
    y
  }
}

///|
fn Reconstruction::pixel(self : Reconstruction, x : Int32, y : Int32) -> RGB {
  match self {
    Gray(p) => {
      let v = p.values[y * p.width + x]
      RGB(v, v, v)
    }
    Average(p, _) => p.interpolate(x, self.local_y(y))
    Filter(p) => p.mhc(x, y)
    Adaptive(a) => a.pixel(x, y)
    FullColor(p) => p.pixel(x, y)
    Buffered(planes, width) => {
      let i = y * width + x
      RGB(planes[0][i], planes[1][i], planes[2][i])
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
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let gray = raw.develop(stage=@moondng.Sensor, tone=@moondng.Linear)
///   assert_true(gray.pixels.has_prefix(b"\x80\x80\x80"))
/// }
/// ```
#derive(Eq, Debug)
pub(all) enum Stage {
  Sensor
  Demosaic
  Balanced
  SRGB
}

///|
/// Natural lifts shadows and rolls bright colors towards white.
/// Clip skips this additional curve. Linear keeps baseline exposure linear
/// and omits the sRGB transfer and automatic display look.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let image = raw.develop(tone=@moondng.Linear, bits=16)
///   assert_eq(image.tone, @moondng.Linear)
/// }
/// ```
#derive(Eq, Debug)
pub(all) enum Tone {
  Natural
  Clip
  Linear
}

///|
/// Choose how to render a transparency or semantic mask. Transparent
/// keeps unassociated RGB and separate alpha for PNG, while Black and
/// White flatten the image and require a mask.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let result = Ok(raw.develop(background=@moondng.White)) catch { e => Err(e) }
///   assert_true(result is Err(@moondng.InvalidOption(_)))
/// }
/// ```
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
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let image = raw.develop(bits=16)
///   assert_eq(image.pixels.length(), image.width * image.height * 6)
/// }
/// ```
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
fn srgb_transfer(x : Double, quick~ : Bool = false) -> Double {
  if x <= 0.0031308 {
    12.92 * x
  } else {
    let v = if quick { encode24.value(x) } else { @math.pow(x, 1.0 / 2.4) }
    1.055 * v - 0.055
  }
}

///|
fn srgb_decode(code : Double, quick~ : Bool = false) -> Double {
  if code <= 0.04045 {
    code / 12.92
  } else {
    let v = (code + 0.055) / 1.055
    if quick {
      decode24.value(v)
    } else {
      @math.pow(v, 2.4)
    }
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
#inline
fn srgb8(x : Double) -> Int32 {
  if x <= 0.0 {
    return 0
  }
  if x >= 1.0 {
    return 255
  }
  let code = srgb_bins[(x * 4096.0).to_int()]
  if x >= srgb_thresholds[code] {
    code + 1
  } else {
    code
  }
}

///|
fn quantize(x : Double, linear : Bool, max_code : Int32) -> Int32 {
  if !linear && max_code == 255 {
    return srgb8(x)
  }
  if x <= 0.0 {
    return 0
  }
  if x >= 1.0 {
    return max_code
  }
  let value = if linear { x } else { srgb_transfer(x) }
  (value * max_code.to_double() + 0.5).to_int()
}

///|
/// RGB8 for a display that expects the sRGB transfer curve. Preserve the
/// selected stage's channels and leave the original export codes untouched.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let image = raw.develop(tone=@moondng.Linear, bits=16)
///   assert_eq(image.preview_rgb8().length(), image.width * image.height * 3)
/// }
/// ```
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
#inline
fn natural(r : Double, g : Double, b : Double) -> RGB {
  let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
  let y = if luminance <= 0.0 { 0.0 } else { luminance }
  if y >= 1.0 {
    return RGB(1.0, 1.0, 1.0)
  }
  let scale = (2.0 + y) / (1.0 + 2.0 * y)
  // The peak is only used in the highlight formula when positive.
  // Equal signed zeros take the same in-gamut branch.
  let rg = if r > g { r } else { g }
  let peak = if rg > b { rg } else { b }
  if peak * scale <= 1.0 {
    return RGB(r * scale, g * scale, b * scale)
  }
  let luma = y * scale
  let chroma = (1.0 - luma) / (peak - y)
  RGB(luma + chroma * (r - y), luma + chroma * (g - y), luma + chroma * (b - y))
}

///|
/// Camera, reconstruction and color choices shared by integer and float
/// development. Use a record update on DevelopSettings::new() to change
/// individual settings. See RawImage::develop for ranges. A missing look
/// follows the selected profile for SDR and stays off for linear output.
/// Missing temperature and orientation use the file metadata.
pub(all) struct DevelopSettings {
  exposure : Double
  brightness : Double
  saturation : Double
  temperature : Double?
  tint : Double
  single : Bool
  hue_sat : Bool
  profile_gain : Bool
  look : Bool?
  icc : IccMode
  highlights : Bool
  lens : Bool
  stage : Stage
  algorithm : Demosaicer
  orientation : Int32?
  sample : Int32
  best_quality : Bool
}

///|
/// The defaults used by RawImage::develop and RawImage::develop_float.
pub fn DevelopSettings::new() -> DevelopSettings {
  {
    exposure: 0.0,
    brightness: 0.0,
    saturation: 1.0,
    temperature: None,
    tint: 0.0,
    single: false,
    hue_sat: true,
    profile_gain: true,
    look: None,
    icc: Off,
    highlights: false,
    lens: true,
    stage: SRGB,
    algorithm: Bilinear,
    orientation: None,
    sample: 0,
    best_quality: false,
  }
}

///|
// The post-demosaic transform is shared with interactive previews. Keep
// signed values through matrix conversion, and quantize only at the end.
priv struct OutputTransform {
  profile : ColorTransform?
  look : ProfileLook?
  clip_camera : Bool
  preserve_ratios : Bool
  icc : IccProfile?
  hue_sat : HueSatTransform?
  matrix : RgbMatrix?
  profile_gain : (ProfileGainTable, RgbMatrix)?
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
  settings : DevelopSettings,
  tone : Tone,
  selected~ : CameraProfile,
  masks~ : Array[SemanticMask] = [],
  look~ : Bool = false,
  icc~ : IccProfile? = None,
  output_referred~ : Bool = false,
) -> OutputTransform raise DngError {
  let {
    stage,
    exposure,
    brightness,
    saturation,
    single,
    temperature,
    tint,
    hue_sat,
    profile_gain,
    ..
  } = settings
  guard exposure >= -16.0 && exposure <= 16.0 else {
    raise InvalidOption("exposure must be between -16 and +16 stops")
  }
  guard brightness >= -1.0 && brightness <= 1.0 else {
    raise InvalidOption("brightness must be between -1 and +1")
  }
  guard saturation >= 0.0 && saturation <= 2.0 else {
    raise InvalidOption("saturation must be between 0 and 2")
  }
  if icc is None &&
    stage is (Balanced | SRGB) &&
    selected.color_error is Some(e) {
    raise e
  }
  let display = stage == SRGB &&
    tone != Linear &&
    icc is None &&
    !selected.info.hdr
  let profile = if icc is Some(_) {
    guard stage == SRGB &&
      temperature is None &&
      tint == 0.0 &&
      !single &&
      !look else {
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
        Some(camera.transform(single, temperature, tint, display~))
      _ => {
        check_white_options(temperature, tint)
        None
      }
    }
  }
  let hue_sat = if stage == SRGB &&
    hue_sat &&
    profile is Some(t) &&
    selected.hue_sat is Some(m) {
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
  let matrix = if stage == SRGB &&
    gains.length() == 3 &&
    hue_sat is None &&
    profile is Some(t) {
    Some(RgbMatrix::new(t.matrix))
  } else {
    None
  }
  let profile_gain = if stage == SRGB &&
    icc is None &&
    profile_gain &&
    selected.gain is Some(map) {
    let baseline = @math.pow(2.0, ev)
    let to_rimm = inverse3(rimm_to_srgb(), "RIMM").map(v => v * baseline)
    Some((map, RgbMatrix::new(to_rimm)))
  } else {
    None
  }
  // Keep a negative camera baseline in the display curve. User EV is
  // always linear and does not move the spatial gain table's index.
  let protect_white = display && ev < 0.0
  let preserve_ratios = tone == Linear && look
  let look = selected.prepare_look(
    masks,
    enabled=look,
    display~,
    shadow_gain=if protect_white { @math.pow(2.0, ev) } else { 1.0 },
  )
  {
    profile,
    look,
    clip_camera: display,
    preserve_ratios,
    icc,
    hue_sat,
    matrix,
    profile_gain,
    stage,
    gains,
    gain: @math.pow(2.0, if protect_white { exposure } else { exposure + ev }),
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
// Load the nine coefficients once when transforming a scanline.
#valtype
priv struct RgbMatrix(RGB, RGB, RGB)

///|
fn RgbMatrix::new(m : Array[Double]) -> RgbMatrix {
  RgbMatrix(RGB(m[0], m[1], m[2]), RGB(m[3], m[4], m[5]), RGB(m[6], m[7], m[8]))
}

///|
#inline
fn RgbMatrix::apply(
  self : RgbMatrix,
  r : Double,
  g : Double,
  b : Double,
) -> RGB {
  let RgbMatrix(x, y, z) = self
  RGB(
    x.0 * r + x.1 * g + x.2 * b,
    y.0 * r + y.1 * g + y.2 * b,
    z.0 * r + z.1 * g + z.2 * b,
  )
}

///|
#inline
fn matrix_rgb(m : Array[Double], r : Double, g : Double, b : Double) -> RGB {
  // This runs per pixel. On Wasm-GC a temporary RgbMatrix allocates
  // four objects. Only prepare matrices that can be reused across a row.
  RGB(
    m[0] * r + m[1] * g + m[2] * b,
    m[3] * r + m[4] * g + m[5] * b,
    m[6] * r + m[7] * g + m[8] * b,
  )
}

///|
// Three unboxed channels, also used for camera values before conversion.
#valtype
priv struct RGB(Double, Double, Double)

///|
fn RGB::tuple(self : RGB) -> (Double, Double, Double) {
  (self.0, self.1, self.2)
}

///|
// Clip once, before interpolation with neighbouring pixels or edits.
// Camera rows retain recovered values in the units of the original white.
#inline
fn OutputTransform::camera_value(
  self : OutputTransform,
  r : Double,
  g : Double,
  b : Double,
  excess : Double,
) -> RGB {
  if self.clip_camera && self.gains.length() == 3 {
    let limit = 1.0 + excess
    RGB(r.min(limit), g.min(limit), b.min(limit))
  } else {
    RGB(r, g, b)
  }
}

///|
fn OutputTransform::linear_rgb(
  self : OutputTransform,
  x : Double,
  y : Double,
  r : Double,
  g : Double,
  b : Double,
  headroom : Double,
) -> RGB {
  // Calibrate recovered highlights within the table's normal range.
  let RGB(r, g, b) = if headroom > 1.0 {
    RGB(r / headroom, g / headroom, b / headroom)
  } else {
    RGB(r, g, b)
  }
  let RGB(r, g, b) = if self.hue_sat is Some(m) {
    m.apply(r, g, b, self.preserve_ratios)
  } else if self.matrix is Some(matrix) {
    matrix.apply(r, g, b)
  } else {
    RGB(r, g, b)
  }
  let RGB(r, g, b) = if headroom > 1.0 {
    RGB(r * headroom, g * headroom, b * headroom)
  } else {
    RGB(r, g, b)
  }
  // Look up the curve at baseline EV, independent of user edits. A scalar
  // gain commutes with a linear color matrix, so apply it directly in sRGB.
  let gain = if self.profile_gain is Some((m, to_rimm)) {
    let RGB(rr, gg, bb) = to_rimm.apply(r, g, b)
    self.gain * m.gain(x, y, rr, gg, bb)
  } else {
    self.gain
  }
  RGB(r * gain, g * gain, b * gain)
}

///|
fn OutputTransform::display_rgb(
  self : OutputTransform,
  x : Double,
  y : Double,
  r : Double,
  g : Double,
  b : Double,
  rounding~ : ProfileRounding = Exact,
) -> RGB {
  let RGB(r, g, b) = if self.look is Some(look) {
    look.apply(x, y, r, g, b, rounding~)
  } else {
    RGB(r, g, b)
  }
  let RGB(r, g, b) = if self.midtones == 1.0 && self.saturation == 1.0 {
    RGB(r, g, b)
  } else {
    // The rational midtone curve leaves black and white unchanged.
    // Scaling around luma adjusts chroma without shifting neutrals.
    let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
    let k = self.midtones
    let scale = k / (1.0 + (k - 1.0) * y.clamp(min=0.0, max=1.0))
    let s = self.saturation
    RGB(
      (y + s * (r - y)) * scale,
      (y + s * (g - y)) * scale,
      (y + s * (b - y)) * scale,
    )
  }
  if self.tone == Natural {
    natural(r, g, b)
  } else {
    RGB(r, g, b)
  }
}

///|
fn OutputTransform::apply(
  self : OutputTransform,
  x : Double,
  y : Double,
  r : Double,
  g : Double,
  b : Double,
  excess~ : Double = 0.0,
) -> RGB {
  let RGB(r, g, b) = self.camera_value(r, g, b, excess)
  let headroom = if self.clip_camera { 1.0 + excess } else { 1.0 }
  let RGB(r, g, b) = self.linear_rgb(x, y, r, g, b, headroom)
  self.display_rgb(x, y, r, g, b)
}

///|
// Camera values after interpolation, before the color transform. Both
// full-resolution and resampled output must run the same lens operations.
priv struct RenderSource {
  meta : Metadata
  channels : Int32
  source : Reconstruction
  origin_x : Int32
  origin_y : Int32
  rows : WarpRows?
  before : Array[Correction]
  after : Array[Correction]
  warp : Warp?
  recovered : Mosaic?
  geometry_ops : Array[Correction]
  gains : Array[Double]
  preview_gain : Double
}

///|
fn RawImage::preview_gain(self : RawImage) -> Double raise DngError {
  // RawToPreviewGain scales the stored preview samples (DNG p. 67).
  // Restore camera values before ICC, value-dependent HSV tables and the
  // edit cache. Keep the sensor and intermediate views in their own units.
  let preview_gain = self.chosen().preview_gain
  guard preview_gain >= 1.0 / 4294967296.0 && preview_gain <= 4294967296.0 else {
    raise Invalid("RawToPreviewGain exceeds the rendering range of ±32 stops")
  }
  preview_gain
}

///|
fn Metadata::buffers_rgb(self : Metadata, ops : Array[Correction]) -> Bool {
  let permuted = rgb_filters(self.cfa_plane_color) &&
    self.cfa_plane_color != [0, 1, 2]
  (permuted && !ops.is_empty()) ||
  ops.any(op => {
    op is (Trim(_) | Repair(_, _)) || (op is Deform(w, _) && !w.streaming)
  }) ||
  ops.filter(op => op is Deform(_, _)).length() > 1
}

///|
fn Warp::needs_rows(self : Warp, corrections_before : Bool) -> Bool {
  self.low != 1.0 || self.high != 1.0 || corrections_before
}

///|
// Both offline development and editable tiles read the same corrected,
// white-balanced camera planes, including any pre- and post-warp opcodes.
fn RawImage::render_source(
  self : RawImage,
  plan : OpcodePlan,
  output : OutputTransform,
  settings : DevelopSettings,
  opacity? : Opacity,
  region? : Rect,
) -> RenderSource raise DngError {
  let meta = self.meta
  let { stage, algorithm, lens, highlights, sample, .. } = settings
  let recover = highlights && stage == SRGB && meta.bayer.is_bayer()
  // Keep only the measured plane in CFA Sensor views. Other stages retain
  // the camera's actual plane count through correction, scaling and edits.
  let channels = if stage == Sensor && meta.bayer != NoCFA {
    1
  } else {
    meta.color_planes
  }
  let preview_gain = if stage == SRGB { self.preview_gain() } else { 1.0 }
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
  } else if stage != Sensor &&
    algorithm == Bilinear &&
    !recover &&
    self.bilinear_band(plan, gains, opacity, region) is Some(rows) {
    (rows, None)
  } else {
    let plane = self.mosaic(gains, lens, sample, opacity?, region?)
    let recovered = if recover {
      let shot = if settings.temperature is None &&
        settings.tint == 0.0 &&
        !settings.single {
        gains
      } else {
        color_transform(meta.camera).gains
      }
      if self.recover_green(plane, gains, shot, plan~, sample~, opacity?) {
        Some(plane)
      } else {
        None
      }
    } else {
      None
    }
    (Reconstruction::new(plane, stage, algorithm), recovered)
  }
  let ops = if stage == Sensor { [] } else { plan.rgb }
  let mut warp : Warp? = None
  let before = []
  let after = []
  let source = if meta.buffers_rgb(ops) {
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
  let rows = if warp is Some(op) && op.needs_rows(!before.is_empty()) {
    Some(
      WarpRows::new(
        op,
        plan.sensor.width,
        plan.sensor.height,
        channels~,
        opacity?,
        region?,
      ),
    )
  } else {
    None
  }
  RenderSource::{
    channels,
    meta: { ..meta, active: plan.sensor, },
    geometry_ops: ops,
    source,
    origin_x: region.map_or(0, a => a.x),
    origin_y: region.map_or(0, a => a.y),
    rows,
    before,
    after,
    warp,
    recovered,
    gains,
    preview_gain,
  }
}

///|
fn RenderSource::prepare(self : RenderSource, y : Int32) -> Unit {
  if self.rows is Some(cache) {
    cache.prepare(self.source, y, self.before, self.gains)
  } else {
    self.source.prepare(y - self.origin_y)
  }
}

///|
fn RenderSource::read(
  self : RenderSource,
  source_x : Int32,
  source_y : Int32,
  dst : FixedArray[Double],
  i : Int32,
) -> Double {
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
    return 0.0
  }
  let RGB(r, g, b) = if self.rows is Some(cache) {
    cache.pixel(source_x, source_y)
  } else {
    self.source.pixel(source_x - self.origin_x, source_y - self.origin_y)
  }
  let RGB(r, g, b) = if self.warp is Some(_) {
    RGB(
      r.clamp(min=0.0, max=gains[0]),
      g.clamp(min=0.0, max=gains[1]),
      b.clamp(min=0.0, max=gains[2]),
    )
  } else {
    RGB(r, g, b)
  }
  let RGB(r, g, b) = if !after.is_empty() {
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
    RGB(r, g, b)
  }
  // Malvar and AHD can overshoot even in a part of the image with no
  // clipped sites. Only grant headroom supported by nearby recovered
  // greens, using positive interpolation weights in sensor coordinates.
  let mut excess = 0.0
  let mut g = g
  if g >= gains[1] && self.recovered is Some(plane) {
    let estimate = if self.geometry_ops.is_empty() {
      plane.interpolate(source_x, source_y).1
    } else {
      plane.highlight_green(
        source_x,
        source_y,
        self.geometry_ops,
        meta.opcode_plane(1),
      )
    }
    // Reintroduce the optional estimate after the final clipping opcode.
    if !self.geometry_ops.is_empty() && g == gains[1] {
      g = g.max(estimate)
    }
    // Bound the estimate before any resampling. An average of a recovered
    // highlight and a dark pixel need not itself be above saturation.
    excess = (estimate.min(g).min(g / self.preview_gain) / gains[1] - 1.0).max(
      0.0,
    )
  }
  dst[i] = r
  dst[i + 1] = g
  dst[i + 2] = b
  excess
}

///|
/// Render cropped, oriented RGB at 8 or 16 bits per channel. Exposure ranges
/// from −16 to +16 stops relative to the camera baseline. Brightness (−1 to 1)
/// adjusts midtones. Saturation ranges from 0 (gray) through 1 (unchanged)
/// to 2. Use tone=Linear and bits=16 to inspect intermediate stages without
/// the sRGB transfer curve.
///
/// Balanced and SRGB use color_transform for white balance. Omit temperature
/// for as-shot white. SRGB applies HueSatMaps before exposure and spatial
/// ProfileGainTableMap corrections unless hue_sat=false or profile_gain=false,
/// respectively. An embedded SDR look table or tone curve also enables
/// accompanying RGB tables for display. Set look=false to bypass the look
/// or look=true for standalone RGB tables or a linear look. Explicit ICC
/// rendering replaces DNG white balance, matrix, gain and look.
///
/// Set lens=false to skip optional lens opcodes. DefaultScale corrects pixel
/// aspect ratio and best_quality=true adds BestQualityScale before orientation.
/// Override TIFF orientation with 1–8 or select a zero-based sample for a CFA
/// with multiple readings per site. In SRGB, highlights=true estimates clipped
/// green sites in near-neutral highlights before Bayer demosaicing.
///
/// Set preview_edge to 1–2048 pixels for an editable preview. The default
/// zero skips preview storage and is required for transparency or semantic
/// masks. Raises InvalidOption for missing pixels or incompatible settings,
/// Invalid for malformed image or profile data, and Unsupported for missing
/// calibration or unsupported corrections.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let image = raw.develop(exposure=0.5, saturation=0.0)
///   assert_eq(image.pixels[0], image.pixels[1])
/// }
/// ```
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
  look? : Bool,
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
  self.develop_with(
    {
      exposure,
      brightness,
      saturation,
      temperature,
      tint,
      single,
      hue_sat,
      profile_gain,
      look,
      icc,
      highlights,
      lens,
      stage,
      algorithm,
      orientation,
      sample,
      best_quality,
    },
    tone~,
    bits~,
    preview_edge~,
    mask?,
    background~,
  )
}

///|
/// Develop with reusable camera settings. Output depth, tone, previews
/// and mask compositing have the same defaults as RawImage::develop.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let settings = { ..@moondng.DevelopSettings::new(), exposure: 0.5, }
///   let image = raw.develop_with(settings)
///   assert_eq(image.pixels, raw.develop(exposure=0.5).pixels)
/// }
/// ```
pub fn RawImage::develop_with(
  self : RawImage,
  settings : DevelopSettings,
  tone~ : Tone = Natural,
  bits~ : Int32 = 8,
  preview_edge~ : Int32 = 0,
  mask? : AuxiliaryImage,
  background~ : MaskBackground = Transparent,
) -> Image raise DngError {
  guard bits == 8 || bits == 16 else {
    raise InvalidOption("output depth must be 8 or 16 bits")
  }
  let options = self.render_options(
    settings,
    tone~,
    bits~,
    preview_edge~,
    mask?,
    background~,
  )
  let result = self.render(options)
  {
    width: result.width,
    height: result.height,
    bits,
    pixels: result.pixels,
    stage: settings.stage,
    tone: result.tone,
    alpha: result.alpha,
    preview: result.preview,
  }
}

///|
/// Linear RGB as little-endian IEEE 754 binary32, left to right and top to
/// bottom. Negative components and highlights above display white survive.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let image = raw.develop_float()
///   assert_eq(image.pixels.length(), image.width * image.height * 12)
/// }
/// ```
pub struct FloatImage {
  width : Int32
  height : Int32
  pixels : Bytes
  stage : Stage
}

///|
/// Render linear RGB without a transfer curve, display clipping or integer
/// quantization. Exposure (−16 to +16 stops) and the optional camera look
/// still take effect. Raises InvalidOption for missing pixels or incompatible
/// options, Invalid for malformed data or output beyond finite Float32 range,
/// and Unsupported for missing calibration or unsupported corrections.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let image = raw.develop_float(stage=@moondng.Balanced)
///   assert_eq(image.stage, @moondng.Balanced)
/// }
/// ```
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
  self.develop_float_with({
    exposure,
    brightness,
    saturation,
    temperature,
    tint,
    single,
    hue_sat,
    profile_gain,
    look: Some(look),
    icc,
    highlights,
    lens,
    stage,
    algorithm,
    orientation,
    sample,
    best_quality,
  })
}

///|
/// Render linear floating-point RGB with the same camera settings as
/// RawImage::develop_with. Values below zero and above one are preserved.
pub fn RawImage::develop_float_with(
  self : RawImage,
  settings : DevelopSettings,
) -> FloatImage raise DngError {
  let options = self.render_options(settings, tone=Linear, bits=32)
  let result = self.render(options)
  {
    width: result.width,
    height: result.height,
    pixels: result.pixels,
    stage: settings.stage,
  }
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
// Float RGB has three four-byte components. Include the header space
// reserved by FloatImage::pfm and check before building the source planes.
fn check_float_output(width : Int32, height : Int32) -> Unit raise DngError {
  guard width <= (0x7fff_ffff - 40) / 12 / height else {
    raise Unsupported("floating-point RGB output too large")
  }
}

///|
// Resolve camera defaults and output constraints before starting the row loop.
// The preview uses the same orientation, profile coordinates and masks.
priv struct RenderOptions {
  scale : ScaleRows?
  rounding : ProfileRounding
  bits : Int32
  background : MaskBackground
  preview_edge : Int32
  orientation : Int32
  layout : Layout
  geometry : RenderGeometry
  profile_geometry : RenderGeometry
  output : OutputTransform
  frame : RenderSource
  masks : Array[SemanticMask]
  opacity : Opacity?
  selection : SemanticMask?
  edit_white : Array[Double]
}

///|
fn RawImage::render_options(
  self : RawImage,
  settings : DevelopSettings,
  tone~ : Tone,
  bits~ : Int32,
  preview_edge~ : Int32 = 0,
  mask? : AuxiliaryImage,
  background~ : MaskBackground = Transparent,
) -> RenderOptions raise DngError {
  guard self.data.length() > 0 else {
    raise InvalidOption("image has no decoded pixels")
  }
  let meta = self.meta
  let {
    sample,
    lens,
    stage,
    best_quality,
    orientation,
    icc,
    highlights,
    single,
    temperature,
    tint,
    ..
  } = settings
  let selected = self.chosen()
  let look = settings.look.unwrap_or(
    icc == Off && selected.default_look(stage, tone),
  )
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
  if bits == 32 {
    check_float_output(crop.width, crop.height)
  }
  let orientation = orientation.unwrap_or(meta.orientation)
  guard crop.layout(orientation) is Some(layout) else {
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
    settings,
    tone,
    icc~,
    output_referred=meta.colorimetric_reference != 0,
    selected~,
    masks~,
    look~,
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
  guard preview_edge >= 0 && preview_edge <= 2048 else {
    raise InvalidOption("preview_edge must be between 0 and 2048")
  }
  let frame = self.render_source(plan, output, settings, opacity?)
  let channels = frame.channels
  // An editable SDR preview can switch between display and linear tone.
  // Keep both averages when resizing, even if the first render is linear.
  let edit_white = if preview_edge == 0 ||
    stage != SRGB ||
    channels == 1 ||
    output.icc is Some(_) ||
    selected.info.hdr {
    []
  } else if !output.clip_camera {
    // Matrix normalization and projecting a measured neutral onto the
    // camera gamut can both change the SDR gains. Clip before averaging,
    // expressing the SDR saturation point in this linear render's units.
    try {
      let sdr = meta.camera.transform(single, temperature, tint, display=true)
      frame.gains.mapi((c, gain) => gain / sdr.gains[c])
    } catch {
      // An invalid SDR projection must not prevent linear output. An
      // actual switch to that profile will report the transform error.
      _ => []
    }
  } else {
    Array::make(channels, 1.0)
  }
  let scale = ScaleRows::new(
    meta,
    geometry,
    channels + (if frame.recovered is Some(_) { 1 } else { 0 }),
    opacity is Some(_),
    output.clip_camera && channels > 1,
    edit_white,
  )
  {
    scale,
    rounding: if bits == 8 && tone != Linear && background == Transparent {
      SrgbByte
    } else {
      Exact
    },
    bits,
    background,
    preview_edge,
    orientation,
    layout,
    geometry,
    profile_geometry,
    output,
    frame,
    masks,
    opacity,
    selection,
    edit_white,
  }
}

///|
fn RawImage::render(
  self : RawImage,
  options : RenderOptions,
) -> Rendered raise DngError {
  let {
    scale,
    bits,
    background,
    layout,
    geometry,
    profile_geometry,
    output,
    frame,
    opacity,
    selection,
    ..
  } = options
  let meta = self.meta
  let crop = geometry.bounds
  let channels = frame.channels
  let preview_gain = frame.preview_gain
  let masked = opacity is Some(_) || selection is Some(_)
  let edit_display = !options.edit_white.is_empty()
  let has_recovery = frame.recovered is Some(_)
  let preview = if options.preview_edge == 0 {
    None
  } else {
    Some(EditPreview::new(self, options))
  }
  let stride = 3 * (bits / 8)
  let max_code = if bits == 8 { 255 } else { 65535 }
  let linear = output.tone == Linear
  let pixels : FixedArray[Byte] = FixedArray::make(
    crop.width * crop.height * stride,
    0,
  )
  let values = FixedArray::make(channels, 0.0)
  let display = if scale is Some(_) && edit_display {
    FixedArray::make(channels, 0.0)
  } else {
    values
  }
  let alpha = if masked && background == Transparent {
    Some(FixedArray::make(crop.width * crop.height * (bits / 8), b'\x00'))
  } else {
    None
  }
  // Reuse one line even for rotated output. Alpha stays in linear light,
  // outside the profile, and recovery adds a channel only when needed.
  let colors = FixedArray::make(crop.width * 3, 0.0)
  let coverage_width = if background == Transparent { 0 } else { crop.width }
  let recovery_width = if has_recovery { crop.width } else { 0 }
  let coverage = FixedArray::make(coverage_width, 0.0)
  let recovered = FixedArray::make(recovery_width, 0.0)
  let balance = []
  let start_x = geometry.x.to_int() - meta.active.x
  let start_y = geometry.y.to_int() - meta.active.y
  let direct = scale is None &&
    !masked &&
    preview is None &&
    frame.direct_rgb(output)
  let repeat = if direct && bits == 8 {
    frame.repeated_colors(output, crop.width)
  } else {
    None
  }
  for y in 0..<crop.height {
    if scale is Some(s) {
      s.prepare(frame, y, opacity)
    } else {
      frame.prepare(start_y + y)
    }
    let row = layout.origin + y * layout.step_y
    let mut count = crop.width
    if repeat is Some(cache) {
      count = cache.gather(
        frame,
        output,
        start_x,
        start_y + y,
        row,
        layout.step_x,
        colors,
      )
    } else if direct {
      frame.camera_row(colors, 0, 1, start_x, start_y + y, crop.width, output)
    } else {
      for x in 0..<crop.width {
        let u = profile_geometry.x + (x.to_double() + 0.5) * geometry.step_x
        let v = profile_geometry.y + (y.to_double() + 0.5) * geometry.step_y
        let mut a = 1.0
        let mut excess = 0.0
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
            if edit_display {
              for c in 0..<channels {
                display[c] = s.values[base + s.display_offset + c] /
                  preview_gain
              }
            }
          }
          if has_recovery && a > 0.0 {
            excess = s.values[base + channels] / a
          }
        } else {
          excess = frame.read(start_x + x, start_y + y, values, 0)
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
          p.add(x, y, values, display, excess)
        }
        let RGB(r, g, b) = output.project(
          if output.clip_camera {
            display
          } else {
            values
          },
        )
        let RGB(r, g, b) = output.camera_value(r, g, b, excess)
        colors[3 * x] = r
        colors[3 * x + 1] = g
        colors[3 * x + 2] = b
        if has_recovery {
          recovered[x] = excess
        }
        if background != Transparent {
          coverage[x] = a
        }
        if alpha is Some(plane) {
          let code = quantize(a, true, max_code)
          let offset = (row + x * layout.step_x) * (bits / 8)
          if bits == 8 {
            plane[offset] = code.to_byte()
          } else {
            plane[offset] = (code >> 8).to_byte()
            plane[offset + 1] = code.to_byte()
          }
        }
      }
    }
    let line : PixelLine = { x: 0.5, y: y.to_double() + 0.5, dx: 1.0, dy: 0.0, }
    output.linear_row(
      colors,
      count,
      profile_geometry,
      line,
      balance,
      recovered[:],
    )
    output.display_row(
      colors,
      count,
      profile_geometry,
      line,
      rounding=options.rounding,
    )
    if repeat is Some(cache) {
      cache.scatter(colors, pixels, row, layout.step_x, linear)
      continue
    }
    options.store_row(pixels, row, colors, coverage)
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
fn RenderOptions::store_row(
  self : RenderOptions,
  pixels : FixedArray[Byte],
  row : Int32,
  colors : FixedArray[Double],
  coverage : FixedArray[Double],
) -> Unit raise DngError {
  let { bits, background, layout, .. } = self
  let crop = self.geometry.bounds
  // Keep the common transfer loop independent of compositing and the
  // higher precision encoders. The destination step still handles EXIF.
  if self.rounding is SrgbByte {
    for x in 0..<crop.width {
      let i = (row + x * layout.step_x) * 3
      pixels[i] = srgb8(colors[3 * x]).to_byte()
      pixels[i + 1] = srgb8(colors[3 * x + 1]).to_byte()
      pixels[i + 2] = srgb8(colors[3 * x + 2]).to_byte()
    }
    return
  }
  let stride = 3 * (bits / 8)
  let max_code = if bits == 8 { 255 } else { 65535 }
  let linear = self.output.tone == Linear
  for x in 0..<crop.width {
    let r = colors[3 * x]
    let g = colors[3 * x + 1]
    let b = colors[3 * x + 2]
    let i = (row + x * layout.step_x) * stride
    if bits == 32 {
      store_float(pixels, i, r)
      store_float(pixels, i + 4, g)
      store_float(pixels, i + 8, b)
      continue
    }
    if background != Transparent {
      let a = coverage[x]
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

///|
#inline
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
