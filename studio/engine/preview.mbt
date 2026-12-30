// SPDX-License-Identifier: Apache-2.0

///|
/// The picture follows its description in memory.
const PICTURE : Int32 = 65536

///|
/// Develop only a small, oriented scene. Neither the full-size RGB image
/// nor the sensor samples need to live past this request.
fn small_picture(edge : Int32) -> @edit.Raster raise @dng.DngError {
  let raw = @dng.decode(take_file())
  let edits = @edit.Edits::new()
  let photo = @output.photo(raw, edits)
  let step = (photo.width.max(photo.height) - 1) / edge + 1
  let tile = raw.scene(step~)
  let scene = @edit.Scene::new(
    tile.width,
    tile.height,
    tile.data,
    step=step.to_double(),
    pyramid=false,
  )
  let renderer = @edit.Renderer::new(
    photo,
    @edit.Analysis::deferred(scene, photo),
    scene,
    tile.width,
    tile.height,
    scale=1.0 / step.to_double(),
  )
  renderer.render_once(edits)
}

///|
/// Filmstrip fallback for photographs without an embedded preview.
#export_name("thumbnail")
pub fn thumbnail(edge : Int32) -> Int32 {
  let image = small_picture(edge.clamp(min=1, max=256)) catch {
    e => return write_json(@inspect.diagnostic(e))
  }
  let length = image.width * image.height * 4
  guard reserve(PICTURE + length) else { return memory_failure() }
  image.rgba((i, word) => store_word(PICTURE + i * 4, word))
  write_json({
    "kind": "rgba",
    "picture_width": Json::number(image.width.to_double()),
    "picture_height": Json::number(image.height.to_double()),
    "orientation": 1,
    "at": Json::number(PICTURE.to_double()),
    "length": Json::number(length.to_double()),
  })
}

///|
/// Position and length of a JPEG stream that is stored in one piece in the
/// directory at `offset` of a classic TIFF file.
fn jpeg_part(data : Bytes, little : Bool, offset : Int32) -> (Int32, Int32)? {
  let size = data.length()
  fn word(at : Int32) -> Int32 {
    let a = data[at].to_int()
    let b = data[at + 1].to_int()
    if little {
      a | (b << 8)
    } else {
      (a << 8) | b
    }
  }

  fn long(at : Int32) -> Int32 {
    if little {
      word(at) | (word(at + 2) << 16)
    } else {
      (word(at) << 16) | word(at + 2)
    }
  }

  guard offset > 0 && offset + 2 <= size else { return None }
  let mut at = 0
  let mut length = 0
  for i in 0..<word(offset) {
    let entry = offset + 2 + 12 * i
    guard entry + 12 <= size else { return None }
    let tag = word(entry)
    if !(tag is (273 | 279 | 324 | 325)) {
      continue
    }
    guard long(entry + 4) == 1 else { return None }
    let value = if word(entry + 2) == 3 {
      word(entry + 8)
    } else {
      long(entry + 8)
    }
    if tag is (273 | 324) {
      at = value
    } else {
      length = value
    }
  }
  if at > 0 && length > 100 && at < size && length <= size - at {
    Some((at, length))
  } else {
    None
  }
}

///|
/// Browsers turn a JPEG picture by the orientation in its own Exif block. The
/// directory of the DNG file decides here, so rename that block.
fn hide_exif(at : Int32, length : Int32) -> Unit {
  let mut p = at + 2
  while p + 10 < at + length && load_byte(p) == 0xff {
    let marker = load_byte(p + 1)
    if marker == 0xda || marker < 0xc0 {
      break
    }
    // "Exif"
    if marker == 0xe1 && load_byte(p + 4) == 0x45 && load_byte(p + 5) == 0x78 {
      store_byte(p + 4, 0x2d)
    }
    p += 2 + (load_byte(p + 2) << 8) + load_byte(p + 3)
  }
}

///|
/// Choose the smallest picture that is large enough, or the largest one.
fn better(size : Int32, old : Int32, edge : Int32) -> Bool {
  if old >= edge {
    size >= edge && size < old
  } else {
    size > old
  }
}

///|
/// Look into the loaded file without opening it. Writes a JSON note about the
/// photograph and, if there is one, a preview with a longer side near `edge`:
/// a JPEG stream or finished RGBA pixels. Returns the length of the note.
#export_name("peek")
pub fn peek(edge : Int32) -> Int32 {
  state.peeked = None
  let data = state.file.unsafe_reinterpret_as_bytes()
  let meta = @dng.inspect_dng(data) catch {
    e => return write_json(@inspect.diagnostic(e, input=data))
  }
  guard meta.display_size() is Some((width, height)) else {
    return failure("invalid picture size")
  }
  let primary = meta.camera_preview(data)
  let note : Map[String, Json] = {
    "width": Json::number(width.to_double()),
    "height": Json::number(height.to_double()),
    "make": Json::string(meta.make),
    "model": Json::string(meta.model),
    "date": text(meta.capture.date_time_original),
    "planes": Json::number(meta.color_planes.to_double()),
    "float_mosaic": Json::boolean(
      meta.sample_format == 3 && meta.samples_per_pixel == 1,
    ),
    "camera_look": Json::boolean(primary is Some(_)),
  }
  if edge == 0 {
    return write_json(Json::object(note))
  }
  let mut stream : (Int32, Int32, @dng.AuxiliaryInfo)? = None
  let mut streamed = 0
  let mut plain = -1
  let mut plain_size = 0
  for info in meta.auxiliary {
    if info.role != Preview || info.is_raw() || info.bits != 8 {
      continue
    }
    let size = info.width.max(info.height)
    if info.compression == 7 {
      if !meta.big_tiff &&
        better(size, streamed, edge) &&
        jpeg_part(data, meta.little_endian, info.ifd_offset.to_int())
        is Some((at, length)) {
        stream = Some((at, length, info))
        streamed = size
      }
    } else if size <= 2048 && better(size, plain_size, edge) {
      plain = info.index
      plain_size = size
    }
  }
  fn put(kind : String, w : Int32, h : Int32, turn : Int32, length : Int32) {
    note["kind"] = Json::string(kind)
    note["picture_width"] = Json::number(w.to_double())
    note["picture_height"] = Json::number(h.to_double())
    note["orientation"] = Json::number(turn.to_double())
    note["length"] = Json::number(length.to_double())
    note["at"] = Json::number(PICTURE.to_double())
  }

  fn rgba(image : @dng.Image, orientation : Int32) {
    let count = image.width * image.height
    if reserve(PICTURE + count * 4) {
      let pixels = image.pixels
      for p in 0..<count {
        store_word(
          PICTURE + p * 4,
          pixels[p * 3].to_int() |
          (pixels[p * 3 + 1].to_int() << 8) |
          (pixels[p * 3 + 2].to_int() << 16) |
          (255 << 24),
        )
      }
      put("rgba", image.width, image.height, orientation, count * 4)
    }
  }

  if stream is Some((at, length, info)) &&
    (plain < 0 || better(streamed, plain_size, edge)) {
    if info.preview is Some({ application: "moondng", settings: "Recipe", .. }) {
      note["rendered"] = Json::boolean(true)
    }
    // A full-size bitmap can cost more memory than the RAW itself. Decode
    // only the block means for large camera previews on small displays.
    if edge <= 1000 &&
      streamed > 2048 &&
      info.samples_per_pixel == 3 &&
      info.photometric is (2 | 6) {
      let small = Some(
        @dng.jpeg_thumbnail(
          data,
          offset=at,
          length~,
          width=info.width,
          height=info.height,
          ycbcr=info.photometric == 6,
        ),
      ) catch {
        _ => None
      }
      if small is Some(image) {
        rgba(image, info.orientation)
        return write_json(Json::object(note))
      }
    }
    if reserve(PICTURE + length) {
      for i in 0..<length {
        store_byte(PICTURE + i, data[at + i].to_int())
      }
      hide_exif(PICTURE, length)
      put("jpeg", 0, 0, info.orientation, length)
    }
  } else if plain >= 0 {
    let image = Some(@dng.decode_auxiliary(data, index=plain).develop(bits=8)) catch {
      _ => None
    }
    if image is Some(image) {
      // Only keep an image that the CLI would use at this exact size.
      if primary is Some(index) &&
        @output.camera_copy(meta, index) is Some((copy, fit_edge)) &&
        copy == plain &&
        fit_edge == plain_size {
        state.peeked = Some(image)
      }
      rgba(image, 1)
    }
  }
  write_json(Json::object(note))
}

///|
/// Decode single-strip JPEGs while the file is available and
/// before allocating the sensor. Keep only the reduced RGB reference.
/// Other layouts may need a full-size intermediate, so defer them.
fn reduced_reference(
  meta : @dng.Metadata,
  data : Bytes,
  index : Int32,
) -> @dng.Image? {
  let info = meta.auxiliary[index]
  guard !meta.big_tiff &&
    info.compression == 7 &&
    info.bits == 8 &&
    info.photometric == 6 &&
    jpeg_part(data, meta.little_endian, info.ifd_offset.to_int()) is Some(_) else {
    return None
  }
  @output.camera_reference(data, index)
}

///|
/// Only a full-frame overview at the command's step can be reused.
#export_name("camera_look")
pub fn camera_look() -> Int32 {
  let data = take_file()
  guard state.raw is Some(raw) else { return 0 }
  let overview = match state.scenes[3] {
    None => state.scenes[0]
    other => other
  }
  state.scenes[3] = None
  let edits = @output.camera_look(
    raw,
    data,
    reference?=state.reference,
    overview?,
  ) catch {
    _ => None
  }
  match edits {
    Some(value) => write_json(value.to_json())
    None => 0
  }
}
