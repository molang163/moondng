// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A worker instantiates its own module and keeps one photo between edits.
/// The same exports work on Wasm-GC and JS. Only numbers and opaque handles
/// cross that boundary, with no assumptions about compiler object layouts.
let photo : Ref[@dng.RawImage?] = Ref(None)

///|
priv struct Frame {
  image : @dng.Image
  sensor : @dng.Rect
  orientation : Int32
  lens : Bool
  sample : Int32
  best_quality : Bool
}

///|
let frame : Ref[Frame?] = Ref(None)

///|
let draft_rgb : Ref[Bytes] = Ref(b"")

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
fn error_message(reason : String) -> Bytes {
  let error : Json = { "error": reason }
  @utf8.encode(error.stringify())
}

///|
#export_name("load")
pub fn load(input : FixedArray[Byte]) -> Bytes {
  draft_rgb.val = b""
  photo.val = None
  frame.val = None
  let bytes = Bytes::from_array(input[:input.length() - 3])
  let raw = @dng.decode(bytes) catch {
    e => return error_message(Show::to_string(e))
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
) -> Bytes {
  draft_rgb.val = b""
  frame.val = None
  guard photo.val is Some(raw) else { return error_message("open a DNG first") }
  let raw = if camera_profile == -1 {
    raw
  } else {
    raw.with_profile(camera_profile) catch {
      e => return error_message(Show::to_string(e))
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
    look=look != 0,
    icc~,
    highlights=highlights != 0,
    lens~,
    brightness~,
    saturation~,
    bits~,
    preview_edge~,
  ) catch {
    e => return error_message(Show::to_string(e))
  }
  let sensor = raw.sensor_bounds(lens~) catch {
    e => return error_message(Show::to_string(e))
  }
  frame.val = Some({ image, sensor, orientation, lens, sample, best_quality, })
  let preview = image.preview
  let size : Json = {
    "width": image.width,
    "height": image.height,
    "sensorBounds": ToJson::to_json(sensor),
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
    look=look != 0,
    brightness~,
    saturation~,
    tone=tone_mode(tone),
  ) catch {
    e => return error_message(Show::to_string(e))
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
#export_name("png")
pub fn png() -> Bytes {
  guard frame.val is Some({ image, .. }) else { return b"" }
  image.png()
}

///|
#export_name("samples")
pub fn samples() -> Bytes {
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
  guard photo.val is Some(raw) && frame.val is Some(f) else {
    return error_message("render a preview first")
  }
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
  let area = if optics == f.lens {
    f.sensor
  } else {
    raw.sensor_bounds(lens=optics) catch {
      e => return error_message(Show::to_string(e))
    }
  }
  let channel = meta.color_at(sx - area.x, sy - area.y).unwrap_or(-1)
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
    e => return error_message(Show::to_string(e))
  }
  @utf8.encode(ToJson::to_json(result).stringify())
}
