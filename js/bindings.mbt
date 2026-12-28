// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
#external
type Js

///|
extern "js" fn failure(code : String, message : String) -> Js =
  #|(code, message) => ({ code, message })

///|
fn error(e : Error) -> Js {
  match e {
    @dng.Invalid(message) => failure("invalid", message)
    @dng.Unsupported(message) => failure("unsupported", message)
    @dng.InvalidOption(message) | Failure(message) =>
      failure("invalid_option", message)
    other => failure("invalid", Show::to_string(other))
  }
}

///|
extern "js" fn document(
  info : String,
  preview : () -> Js,
  raw : () -> Js,
  replay : (String) -> Js,
  develop : (Double, Double, Double, Double, Int32, Int32) -> Js,
) -> Js =
  #|(info, preview, raw, replay, develop) => ({ info: Object.freeze(JSON.parse(info)), preview, raw, replay, develop })

///|
extern "js" fn none() -> Js =
  #|() => null

///|
extern "js" fn preview_file(
  mime : String,
  width : Int32,
  height : Int32,
  bytes : Bytes,
) -> Js =
  #|(type, width, height, bytes) => ({ type, width, height, bytes })

///|
fn preview(data : Bytes, meta : @dng.Metadata) -> Js raise @dng.DngError {
  guard meta.preferred_preview() is Some(index) else { return none() }
  let info = meta.auxiliary[index]
  if info.compression == 7 && @dng.jpeg_preview(data, index~) is Some(bytes) {
    return preview_file("image/jpeg", info.width, info.height, bytes)
  }
  let image = @dng.decode_auxiliary(data, index~).develop()
  preview_file("image/png", image.width, image.height, image.png())
}

///|
fn description(meta : @dng.Metadata, width : Int32, height : Int32) -> String {
  let fields : Map[String, Json] = {
    "make": Json(meta.make),
    "model": Json(meta.model),
    "version": Json(meta.version),
    "width": Json(width),
    "height": Json(height),
  }
  let c = meta.capture
  if c.iso is Some(n) {
    fields["iso"] = Json(n)
  }
  if c.exposure_time is Some(t) {
    fields["exposureTime"] = Json(t)
  }
  if c.f_number is Some(f) {
    fields["fNumber"] = Json(f)
  }
  if c.focal_length is Some(mm) {
    fields["focalLength"] = Json(mm)
  }
  match c.date_time_original {
    Some(s) => fields["dateTime"] = Json(s)
    None => if c.date_time is Some(s) { fields["dateTime"] = Json(s) }
  }
  Json::object(fields).stringify()
}

///|
fn filters(meta : @dng.Metadata) -> Json {
  guard meta.cfa_repeat_dim is [rows, cols] && meta.bayer != NoCFA else {
    return Json::null()
  }
  let colors = ['R', 'G', 'B', 'C', 'M', 'Y', 'W']
  Json(
    Array::makei(rows, y => {
      let row = StringBuilder()
      for x in 0..<cols {
        row.write_char(colors[meta.cfa_pattern[y * cols + x]])
      }
      row.to_string()
    }),
  )
}

///|
// to_le_bytes has already copied the JS backend's little-endian pairs.
extern "js" fn u16_bytes(bytes : Bytes) -> Js =
  #|bytes => bytes

///|
extern "js" fn u32(samples : FixedArray[UInt32]) -> Js =
  #|samples => new Uint32Array(samples)

///|
extern "js" fn f32(samples : FixedArray[Float]) -> Js =
  #|samples => new Float32Array(samples)

///|
extern "js" fn raster(fields : String, pixels : Js) -> Js =
  #|(fields, pixels) => ({ ...JSON.parse(fields), pixels })

///|
fn samples(raw : @dng.RawImage) -> Js {
  let m = raw.meta
  let fields : Json = {
    "width": m.width,
    "height": m.height,
    "channels": m.samples_per_pixel,
    "bits": m.bits,
    "orientation": m.orientation,
    "cfa": filters(m),
    "black": Json(m.black),
    "white": Json(m.white_levels),
  }
  let pixels = match raw.data {
    U16(_) => u16_bytes(raw.data.to_le_bytes())
    U32(a) => u32(a)
    F32(a) => f32(a)
  }
  raster(fields.stringify(), pixels)
}

///|
extern "js" fn image(
  width : Int32,
  height : Int32,
  bits : Int32,
  pixels : Bytes,
) -> Js =
  #|(width, height, bits, pixels) => ({ width, height, bits, pixels })

///|
/// Return the studio RGB raster before any JPEG compression or PNG filtering.
fn replay(
  text : String,
  decode : () -> @dng.RawImage raise @dng.DngError,
) -> Js raise {
  let settings = match @recipe.Settings::parse(text) {
    Ok(settings) => settings
    Err(message) =>
      return failure("invalid_option", "invalid recipe: \{message}")
  }
  let (plan, render) = @output.prepare(decode(), settings)
  let bits = settings.bits
  let stride = 3 * (bits / 8)
  guard plan.width <= 0x7fffffff / stride / plan.height else {
    return failure("unsupported", "recipe result exceeds 2 GiB")
  }
  let pixels = FixedArray::make(plan.width * plan.height * stride, b'\x00')
  let mut offset = 0
  for i in 0..<plan.count {
    let part = render(i).bytes(bits~)
    pixels.blit_from_bytes(offset, part, 0, part.length())
    offset += part.length()
  }
  image(plan.width, plan.height, bits, pixels.unsafe_reinterpret_as_bytes())
}

///|
/// Keep the file and its lazily decoded samples private to this document.
#export_name("load")
pub fn load(data : Bytes) -> Js {
  let meta = @dng.inspect_dng(data) catch { e => return error(e) }
  guard meta.display_size() is Some((width, height)) else {
    return failure("invalid", "invalid render geometry")
  }
  let mut cached : @dng.RawImage? = None
  fn decode() -> @dng.RawImage raise @dng.DngError {
    if cached is Some(raw) {
      return raw
    }
    let raw = @dng.decode(data)
    cached = Some(raw)
    raw
  }
  document(
    description(meta, width, height),
    () => preview(data, meta) catch { e => error(e) },
    () => samples(decode()) catch { e => error(e) },
    text => replay(text, decode) catch { e => error(e) },
    (exposure, kelvin, tint, saturation, size, bits) => {
      let temperature = if kelvin.is_nan() { None } else { Some(kelvin) }
      let developed = decode().thumbnail(
        size,
        exposure~,
        temperature?,
        tint~,
        saturation~,
        bits~,
      ) catch {
        e => return error(e)
      }
      image(developed.width, developed.height, bits, developed.pixels)
    },
  )
}

///|
/// The JS wrapper supplies complete big-endian RGB rows for the selected depth.
#export_name("png")
pub fn png(width : Int32, height : Int32, bits : Int32, data : Bytes) -> Bytes {
  @png.encode(width, height, bits, data, None, linear=false, srgb=true)
}
