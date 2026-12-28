// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A worker instantiates its own module and keeps one photo between edits.
/// The same exports work on Wasm-GC and JS. Only numbers and opaque handles
/// cross that boundary, with no assumptions about compiler object layouts.
let photo : Ref[@dng.RawImage?] = Ref(None)

///|
// Switching images drops the previous decoded pixels and preview. The
// source is also needed for on-demand file checks and packet extraction.
let source : Ref[Bytes] = Ref(b"")

///|
let packets : Ref[Array[@dng.MetadataPacket]] = Ref([])

///|
let layer : Ref[@dng.AuxiliaryImage?] = Ref(None)

///|
let mask : Ref[@dng.AuxiliaryImage?] = Ref(None)

///|
priv struct Frame {
  image : @dng.Image
  sensor : @dng.Rect
  orientation : Int32
  lens : Bool
  sample : Int32
  best_quality : Bool
  aligned : Bool
}

///|
let frame : Ref[Frame?] = Ref(None)

///|
let draft_rgb : Ref[Bytes] = Ref(b"")

///|
/// Inspect the raw image assembled by Studio. A separate inspection frame
/// keeps the editor's working pixels and undo stack unchanged.
pub fn attach(raw : @dng.RawImage?, bytes : Bytes) -> Unit {
  draft_rgb.val = b""
  frame.val = None
  layer.val = None
  mask.val = None
  photo.val = raw
  source.val = bytes
  packets.val = []
}

///|
/// Add three bytes of padding so the host can always transfer whole words.
#export_name("allocate")
pub fn allocate(size : Int32) -> FixedArray[Byte] {
  FixedArray::make(size + 3, 0)
}

///|
#export_name("put32")
pub fn put32(data : FixedArray[Byte], offset : Int32, value : Int32) -> Unit {
  data[offset] = value.to_byte()
  data[offset + 1] = (value >> 8).to_byte()
  data[offset + 2] = (value >> 16).to_byte()
  data[offset + 3] = (value >> 24).to_byte()
}

///|
#export_name("length")
pub fn length(data : Bytes) -> Int32 {
  data.length()
}

///|
#export_name("get32")
pub fn get32(data : Bytes, offset : Int32) -> Int32 {
  if offset + 4 <= data.length() {
    data[offset].to_int() |
    (data[offset + 1].to_int() << 8) |
    (data[offset + 2].to_int() << 16) |
    (data[offset + 3].to_int() << 24)
  } else {
    let mut word = 0
    for i in offset..<data.length() {
      word = word | (data[i].to_int() << (8 * (i - offset)))
    }
    word
  }
}

///|
/// Keep a machine-readable category beside the original explanation. Only
/// inspect the prefix of a failed file, never the decoder's wording.
pub fn diagnostic(
  error : @dng.DngError,
  input? : Bytes,
  white_balance~ : Bool = false,
) -> Json {
  let code = match error {
    Unsupported(_) => "unsupported"
    InvalidOption(_) => if white_balance { "white-balance" } else { "option" }
    Invalid(_) =>
      match input {
        None => "invalid"
        Some(data) if data.length() < 8 => "short-header"
        Some(data) =>
          match data[:4] {
            b"II\x2a\x00" | b"MM\x00\x2a" => "invalid"
            b"II\x2b\x00" | b"MM\x00\x2b" =>
              if data.length() < 16 {
                "short-header"
              } else {
                "invalid"
              }
            _ => "format"
          }
      }
  }
  { "error": Show::to_string(error), "errorCode": code }
}

///|
fn decode_error(
  error : @dng.DngError,
  input? : Bytes,
  white_balance~ : Bool = false,
) -> Bytes {
  @utf8.encode(diagnostic(error, input?, white_balance~).stringify())
}

///|
fn error_message(reason : String) -> Bytes {
  let error : Json = { "error": reason }
  @utf8.encode(error.stringify())
}

///|
#export_name("load")
pub fn load(input : FixedArray[Byte]) -> Bytes {
  source.val = Bytes::from_array(input[:input.length() - 3])
  let result = select_layer(-1)
  packets.val = []
  if photo.val is Some(raw) {
    let c = raw.meta.capture
    packets.val = c.packets
    if raw.meta.auxiliary.is_empty() &&
      packets.val.is_empty() &&
      c.raw_image_digest is None &&
      c.new_raw_image_digest is None &&
      c.original_raw_file_digest is None {
      source.val = b""
    }
  } else {
    source.val = b""
  }
  result
}

///|
/// Verification always applies to the original file, even if another
/// image is selected. It must leave the current render and edits intact.
#export_name("verify")
pub fn verify() -> Bytes {
  if source.val.is_empty() {
    return b"[]"
  }
  let checks = @dng.verify_digests(source.val) catch {
    e => return decode_error(e)
  }
  @utf8.encode(ToJson::to_json(checks).stringify())
}

///|
/// Indices refer to the main image's capture.packets. The original-file
/// entry returns its validated, decompressed data fork. Other packets
/// retain their stored bytes. No path from the file is ever opened.
#export_name("attachment")
pub fn attachment(index : Int32) -> Bytes {
  guard packets.val.get(index) is Some(packet) else { return b"" }
  if packet.kind == "original" {
    let archive = @dng.embedded_original(source.val) catch { _ => return b"" }
    archive.raw
  } else {
    @dng.tag_bytes(source.val, packet.directory, packet.tag) catch {
      _ => b""
    }
  }
}

///|
/// Index -1 selects the main camera image. Other indices are those from info.
#export_name("select_layer")
pub fn select_layer(index : Int32) -> Bytes {
  draft_rgb.val = b""
  photo.val = None
  frame.val = None
  layer.val = None
  mask.val = None
  let bytes = source.val
  let raw = if index == -1 {
    @dng.decode(bytes) catch {
      e => return decode_error(e, input=bytes)
    }
  } else {
    let decoded = @dng.decode_auxiliary(bytes, index~) catch {
      e => return decode_error(e)
    }
    guard decoded.camera_image is Some(raw) else {
      layer.val = Some(decoded)
      return @utf8.encode(ToJson::to_json(decoded.info).stringify())
    }
    raw
  }
  photo.val = Some(raw)
  let info = raw.meta.info_json()
  if info is Object(fields) {
    fields["sof3_overrange"] = ToJson::to_json(raw.sof3_overrange)
  }
  @utf8.encode(info.stringify())
}

///|
fn tone_mode(tone : Int32) -> @dng.Tone {
  match tone {
    1 => Clip
    2 => Linear
    _ => Natural
  }
}

///|
fn look_mode(look : Int32) -> Bool? {
  if look < 0 {
    None
  } else {
    Some(look != 0)
  }
}

///|
fn kelvin(k : Double) -> Double? {
  if k == 0.0 {
    None
  } else {
    Some(k)
  }
}

///|
#export_name("render")
pub fn render(
  stage : Int32,
  exposure : Double,
  orientation : Int32,
  tone : Int32,
  algorithm : Int32,
  temperature : Double,
  tint : Double,
  single : Int32,
  lens : Int32,
  brightness : Double,
  saturation : Double,
  bits : Int32,
  preview_edge : Int32,
  hue_sat : Int32,
  highlights : Int32,
  profile_gain : Int32,
  sample : Int32,
  best_quality : Int32,
  camera_profile : Int32,
  look : Int32,
  icc : Int32,
  align : Int32,
  mask_index : Int32,
  background : Int32,
) -> Bytes {
  draft_rgb.val = b""
  frame.val = None
  if layer.val is Some(aux) {
    guard mask_index == -1 && background == 0 else {
      return error_message("a mask requires a RAW image")
    }
    let image = aux.develop(
      bits~,
      orientation?=if orientation == 0 { None } else { Some(orientation) },
      align=align != 0,
      best_quality=best_quality != 0,
      lens=lens != 0,
    ) catch {
      e => return decode_error(e)
    }
    let sensor = @dng.Rect::{
      x: 0,
      y: 0,
      width: aux.info.width,
      height: aux.info.height,
    }
    let orientation = if orientation == 0 {
      aux.info.orientation
    } else {
      orientation
    }
    return display({
      image,
      sensor,
      orientation,
      lens: lens != 0,
      sample: 0,
      best_quality: best_quality != 0,
      aligned: align != 0,
    })
  }
  guard photo.val is Some(raw) else { return error_message("open a DNG first") }
  guard align == 0 else {
    return error_message("alignment requires a mask or depth map")
  }
  let background : @dng.MaskBackground = match background {
    0 => Transparent
    1 => Black
    2 => White
    _ => return error_message("invalid mask background")
  }
  if mask_index == -1 {
    mask.val = None
  } else if !(mask.val is Some(m) && m.info.index == mask_index) {
    guard mask_index >= 0 &&
      mask_index < raw.meta.auxiliary.length() &&
      raw.meta.auxiliary[mask_index].role
      is (Transparency | ReducedTransparency | Semantic) else {
      return error_message("expected a transparency or semantic mask")
    }
    mask.val = None
    let decoded = @dng.decode_auxiliary(source.val, index=mask_index) catch {
      e => return decode_error(e)
    }
    mask.val = Some(decoded)
  }
  let raw = if camera_profile == -1 {
    raw
  } else {
    raw.with_profile(camera_profile) catch {
      e => return decode_error(e)
    }
  }
  let icc : @dng.IccMode = match icc {
    0 => Off
    1 => AsShot
    2 => Current
    _ => return error_message("invalid ICC selection")
  }
  let stage : @dng.Stage = match stage {
    0 => Sensor
    1 => Demosaic
    2 => Balanced
    _ => SRGB
  }
  let algorithm : @dng.Demosaicer = match algorithm {
    1 => Malvar
    2 => AHD
    _ => Bilinear
  }
  let lens = lens != 0
  let orientation = if orientation == 0 {
    raw.meta.orientation
  } else {
    orientation
  }
  let best_quality = best_quality != 0
  let image = raw.develop(
    sample~,
    best_quality~,
    stage~,
    exposure~,
    orientation~,
    tone=tone_mode(tone),
    algorithm~,
    temperature?=kelvin(temperature),
    tint~,
    single=single != 0,
    hue_sat=hue_sat != 0,
    profile_gain=profile_gain != 0,
    look?=look_mode(look),
    icc~,
    highlights=highlights != 0,
    lens~,
    brightness~,
    saturation~,
    bits~,
    preview_edge~,
    mask?=mask.val,
    background~,
  ) catch {
    e => {
      let balance = if e is @dng.DngError::InvalidOption(_) &&
        (temperature != 0.0 || tint != 0.0) &&
        icc == Off &&
        (stage == Balanced || stage == SRGB) {
        try {
          ignore(
            @dng.color_transform(
              raw.meta.camera,
              temperature?=kelvin(temperature),
              tint~,
              single=single != 0,
            ),
          )
          false
        } catch {
          InvalidOption(_) => true
          _ => false
        }
      } else {
        false
      }
      return decode_error(e, white_balance=balance)
    }
  }
  let sensor = raw.sensor_bounds(lens~) catch { e => return decode_error(e) }
  display({
    image,
    sensor,
    orientation,
    lens,
    sample,
    best_quality,
    aligned: false,
  })
}

///|
fn display(f : Frame) -> Bytes {
  frame.val = Some(f)
  let image = f.image
  let sensor = f.sensor
  let preview = image.preview
  let size : Json = {
    "width": image.width,
    "height": image.height,
    "sensorBounds": ToJson::to_json(sensor),
    "hasAlpha": image.alpha is Some(_),
    "draftWidth": preview.map(p => p.width).unwrap_or(0),
    "draftHeight": preview.map(p => p.height).unwrap_or(0),
    "profile": match preview.bind(p => p.profile) {
      None => Json::null()
      Some(t) => ToJson::to_json(t)
    },
  }
  @utf8.encode(size.stringify())
}

///|
/// An edit draft never replaces the exportable full-resolution frame.
#export_name("draft")
pub fn draft(
  exposure : Double,
  tone : Int32,
  temperature : Double,
  tint : Double,
  single : Int32,
  brightness : Double,
  saturation : Double,
  hue_sat : Int32,
  profile_gain : Int32,
  look : Int32,
) -> Bytes {
  draft_rgb.val = b""
  guard frame.val is Some(f) && f.image.preview is Some(p) else {
    return error_message("render an editable preview first")
  }
  draft_rgb.val = p.adjust(
    exposure~,
    temperature?=kelvin(temperature),
    tint~,
    single=single != 0,
    hue_sat=hue_sat != 0,
    profile_gain=profile_gain != 0,
    look?=look_mode(look),
    brightness~,
    saturation~,
    tone=tone_mode(tone),
  ) catch {
    e => return decode_error(e)
  }
  let size : Json = { "width": p.width, "height": p.height }
  @utf8.encode(size.stringify())
}

///|
#export_name("draft_pixels")
pub fn draft_pixels() -> Bytes {
  draft_rgb.val
}

///|
#export_name("pixels")
pub fn pixels() -> Bytes {
  guard frame.val is Some({ image, .. }) else { return b"" }
  image.preview_rgb8()
}

///|
#export_name("alpha")
pub fn alpha() -> Bytes {
  guard frame.val is Some({ image, .. }) && image.alpha is Some(a) else {
    return b""
  }
  if image.bits == 8 {
    return a
  }
  Bytes::makei(a.length() / 2, i => {
    let value = (a[i * 2].to_int() << 8) | a[i * 2 + 1].to_int()
    ((value + 128) / 257).to_byte()
  })
}

///|
#export_name("png")
pub fn png() -> Bytes {
  guard frame.val is Some({ image, .. }) else { return b"" }
  image.png()
}

///|
#export_name("samples")
pub fn samples() -> Bytes {
  if layer.val is Some(aux) {
    return aux.data.to_le_bytes()
  }
  guard photo.val is Some(raw) else { return b"" }
  raw.to_le_bytes()
}

///|
/// Pick a real, uncorrected sensor site even on an oriented RGB preview.
#export_name("probe")
pub fn probe(
  x : Int32,
  y : Int32,
  stage : Int32,
  lens : Int32,
  sample : Int32,
) -> Bytes {
  guard frame.val is Some(f) else {
    return error_message("render a preview first")
  }
  if layer.val is Some(aux) {
    if f.aligned {
      let image = f.image
      guard x >= 0 && y >= 0 && x < image.width && y < image.height else {
        return error_message("outside the image")
      }
      let j = (y * image.width + x) * 3
      let v = if image.bits == 8 {
        image.pixels[j].to_int()
      } else {
        (image.pixels[2 * j].to_int() << 8) | image.pixels[2 * j + 1].to_int()
      }
      let site : Json = { "x": x, "y": y, "aligned": v, "bits": image.bits }
      return @utf8.encode(site.stringify())
    }
    guard f.sensor.sensor_position(x, y, f.orientation) is Some((sx, sy)) else {
      return error_message("outside the image")
    }
    let n = aux.info.samples_per_pixel
    let start = (sy * aux.info.width + sx) * n
    let values = Array::makei(n, c => aux.data[start + c])
    let distance : Json = match aux.distance_at(sx, sy) {
      None => Json::null()
      Some(v) if v.is_inf() => Json::string("∞")
      Some(v) => ToJson::to_json(v)
    }
    let site : Json = {
      "x": sx,
      "y": sy,
      "codes": values,
      "distance": distance,
    }
    return @utf8.encode(site.stringify())
  }
  guard photo.val is Some(raw) else { return error_message("open a DNG first") }
  let meta = raw.meta
  let optics = if lens < 0 { f.lens } else { lens != 0 }
  guard raw.source_position(
      x,
      y,
      orientation=f.orientation,
      best_quality=f.best_quality,
      // A frozen comparison shares orientation, but may have different optics.
      stage=if stage < 0 {
        f.image.stage
      } else if stage == 0 {
        Sensor
      } else {
        SRGB
      },
      lens=optics,
      sample=if sample < 0 { f.sample } else { sample },
    )
    is Some((sx, sy)) else {
    return error_message("outside the image")
  }
  let i = (sy * meta.width + sx) * meta.samples_per_pixel
  let codes = raw.data
  let site : Json = if meta.color_planes == 1 {
    { "x": sx, "y": sy, "mono": codes[i] }
  } else if meta.bayer == NoCFA {
    let rgb = Array::makei(meta.samples_per_pixel, c => codes[i + c])
    { "x": sx, "y": sy, "rgb": rgb }
  } else {
    let c = if sample < 0 { f.sample } else { sample }
    guard c < meta.samples_per_pixel else {
      return error_message("invalid CFA sample index")
    }
    let pos = raw.mosaic_site(sx, sy, lens=optics) catch {
      e => return decode_error(e)
    }
    let channel = match pos {
      Some((mx, my)) => meta.color_at(mx, my).unwrap_or(-1)
      None => -1
    }
    { "x": sx, "y": sy, "channel": channel, "sample": c, "value": codes[i + c] }
  }
  @utf8.encode(site.stringify())
}

///|
/// Sample camera RGB before display processing, even on a very dark edit.
#export_name("sample_white")
pub fn sample_white(x : Int32, y : Int32, single : Int32) -> Bytes {
  guard frame.val is Some(f) && f.image.preview is Some(p) else {
    return error_message("render an editable preview first")
  }
  let result = p.sample_white(x, y, single=single != 0) catch {
    e => return decode_error(e)
  }
  @utf8.encode(ToJson::to_json(result).stringify())
}
