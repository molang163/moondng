// SPDX-License-Identifier: Apache-2.0

///|
// One module serves two kinds of workers. The source worker decodes the file
// and cuts linear pixels out of it. Each edit worker holds a reduced copy of
// the photograph and renders its share of the visible picture. JavaScript
// only moves blocks of memory and never looks inside them.

///|
priv struct State {
  /// Bytes of a file that is still arriving.
  mut file : FixedArray[Byte]
  /// Decoded file, with pixels in the first worker and any replicas.
  mut raw : @dng.RawImage?
  mut blocks : Array[ArrayView[@dng.RawBlock]]
  mut incoming : FixedArray[UInt16]
  mut detail : FixedArray[Float]
  mut color : (Double?, Double, @edit.Photo)?
  /// The whole photograph at a reduced size, then the visible part in full
  /// size if the view needs it.
  scenes : FixedArray[@edit.Scene?]
  mut analysis : @edit.Analysis?
  mut analysis_exact : Bool
  /// Keep the fitted view, detail, preset and reduced draft separate.
  renderers : FixedArray[(String, @edit.Renderer)?]
  mut tile : @dng.SceneTile?
  mut scratch : FixedArray[Float]
  /// Noise measured in flat parts of the photograph on request.
  mut noise : @edit.NoiseSample?
  mut export_plan : (Output, @edit.Edits)?
}

///|
let state : State = {
  file: [],
  raw: None,
  blocks: [],
  incoming: [],
  detail: [],
  color: None,
  scenes: [None, None],
  analysis: None,
  analysis_exact: false,
  renderers: [None, None, None, None],
  tile: None,
  scratch: [],
  noise: None,
  export_plan: None,
}

///|
fn read_bytes(size : Int32) -> Bytes {
  Bytes::makei(size, i => load_byte(i).to_byte())
}

///|
fn read_json(size : Int32) -> Json {
  @json.parse(@utf8.decode_lossy(read_bytes(size))) catch {
    _ => Json::null()
  }
}

///|
/// Put bytes at the start of memory and return their number.
fn write_bytes(data : Bytes) -> Int32 {
  guard reserve(data.length()) else { return 0 }
  for i, b in data {
    store_byte(i, b.to_int())
  }
  data.length()
}

///|
fn write_json(json : Json) -> Int32 {
  write_bytes(@utf8.encode(json.stringify()))
}

///|
fn failure(reason : String) -> Int32 {
  write_json({ "error": Json::string(reason) })
}

///|
fn number(json : Json, key : String) -> Double {
  match json {
    Object(fields) =>
      match fields.get(key) {
        Some(Number(v, ..)) => v
        _ => 0.0
      }
    _ => 0.0
  }
}

///|
fn text(value : String?) -> Json {
  match value {
    Some(v) => Json::string(v.trim().to_owned())
    None => Json::null()
  }
}

///|
fn optional(value : Double?) -> Json {
  match value {
    Some(v) => Json::number(v)
    None => Json::null()
  }
}

///|
/// Make room for a file of `size` bytes.
#export_name("file")
pub fn file(size : Int32) -> Unit {
  state.file = FixedArray::make(size, 0)
}

///|
/// Take the next `length` bytes of the file from the start of memory.
#export_name("file_part")
pub fn file_part(at : Int32, length : Int32) -> Unit {
  let data = state.file
  for i in 0..<length {
    data[at + i] = load_byte(i).to_byte()
  }
}

///|
/// Decode the file in place of the previous one. With `pixels=false` only its
/// description and color data are kept. Returns the length of a JSON report
/// written to memory.
#export_name("open")
pub fn open_file(pixels : Bool, workers : Int32, extra : Int32) -> Int32 {
  state.raw = None
  state.blocks = []
  state.incoming = []
  state.detail = []
  state.color = None
  state.scenes.fill(None)
  state.analysis = None
  state.renderers.fill(None)
  state.tile = None
  state.scratch = []
  state.noise = None
  state.export_plan = None
  let data = take_file()
  let mut limit = 1
  let raw = try {
    let header = @dng.decode_header(data)
    let meta = header.meta
    // With one or two hands, decode a single Bayer plane from the bytes
    // already here. Splitting it would reread the blocks and, with two
    // hands, exchange a second copy of the sensor. Keep both hands for
    // expensive lens resampling. Multi-plane files still shed the input
    // before decoding their blocks.
    let multi = meta.tile_count.max(meta.strip_count) > 1
    let bayer = meta.samples_per_pixel == 1 &&
      meta.bayer.is_bayer() &&
      header.data is U16(_)
    if multi && bayer {
      limit += extra / meta.width / meta.height
    }
    let direct = bayer &&
      (workers == 1 || (workers == 2 && !header.scene_needs_warp()))
    if !direct && multi {
      state.blocks = block_batches(header)
    }
    if (pixels && state.blocks.is_empty()) || (direct && limit > 1) {
      @dng.decode(data)
    } else {
      header
    }
  } catch {
    e => return failure(Show::to_string(e))
  }
  let shot = raw.scene_color() catch { e => return failure(Show::to_string(e)) }
  state.raw = Some(raw)
  let meta = raw.meta
  let c = meta.capture
  let (width, height) = raw.scene_size()
  guard width > 0 && height > 0 else { return failure("invalid picture size") }
  write_json({
    "width": Json::number(width.to_double()),
    "height": Json::number(height.to_double()),
    "make": Json::string(meta.make),
    "model": Json::string(meta.model),
    "lens": text(c.lens_model),
    "exposure_time": optional(c.exposure_time),
    "f_number": optional(c.f_number),
    "iso": optional(c.iso.map(v => v.to_double())),
    "focal_length": optional(c.focal_length),
    "date": text(c.date_time_original),
    "temperature": Json::number(shot.temperature),
    "tint": Json::number(shot.tint),
    "planes": Json::number(meta.color_planes.to_double()),
    "raw_width": Json::number(meta.width.to_double()),
    "raw_height": Json::number(meta.height.to_double()),
    "channels": Json::number(meta.samples_per_pixel.to_double()),
    "replica_limit": Json::number(limit.to_double()),
    "type": Json::string(
      match raw.data {
        U16(_) => "u16"
        U32(_) => "u32"
        F32(_) => "f32"
      },
    ),
  })
}

///|
/// Take a rectangle in photograph pixels out of the decoded file, averaging
/// `step` × `step` pixels. `tile_part` hands out its pixels. Returns false
/// after an error.
#export_name("tile")
pub fn tile(
  x : Int32,
  y : Int32,
  width : Int32,
  height : Int32,
  step : Int32,
  ahd : Bool,
) -> Bool {
  guard state.raw is Some(raw) else { return false }
  let algorithm : @dng.Demosaicer = if ahd && raw.meta.bayer.is_bayer() {
    AHD
  } else {
    Bilinear
  }
  let part = raw.scene(
    x~,
    y~,
    width~,
    height~,
    step~,
    algorithm~,
    reuse=state.scratch,
  ) catch {
    _ => return false
  }
  state.tile = Some(part)
  true
}

///|
/// Write part of the last tile to memory as Float32, counted in pixels of
/// the tile. Return the clipped width and height in the high and low
/// 32 bits respectively. Either side of a panorama can exceed 65535.
#export_name("tile_part")
pub fn tile_part(x : Int32, y : Int32, width : Int32, height : Int32) -> Int64 {
  guard state.tile is Some(tile) else { return 0 }
  let width = width.min(tile.width - x)
  let height = height.min(tile.height - y)
  guard x >= 0 && y >= 0 && width > 0 && height > 0 else { return 0 }
  guard reserve(width * height * 12) else { return 0 }
  let line = width * 3
  let data = tile.data
  for j in 0..<height {
    let at = ((y + j) * tile.width + x) * 3
    for i in 0..<line {
      store_float((j * line + i) * 4, data[at + i])
    }
  }
  (width.to_int64() << 32) | height.to_int64()
}

///|
/// Keep the source hand's own overview. Only detail tiles may be recycled
/// as scratch space for subsequent calls to scene().
#export_name("tile_end")
pub fn tile_end(overview : Bool) -> Unit {
  if state.tile is Some(tile) {
    if overview {
      state.scratch = []
      keep_overview(
        @edit.Scene::new(
          tile.width,
          tile.height,
          tile.data,
          step=tile.step.to_double(),
        ),
      )
    } else if tile.step == 1 {
      state.scratch = tile.data
    }
  }
  state.tile = None
}

///|
/// Locate flat parts on the overview when noise reduction is first used.
/// Write full-resolution samples to memory as Float32 and return the byte count.
#export_name("flat_parts")
pub fn flat_parts() -> Int32 {
  guard state.raw is Some(raw) && state.scenes[0] is Some(overview) else {
    return 0
  }
  let (width, height) = raw.scene_size()
  let parts = overview.flat_parts(width, height)
  let side = @edit.NOISE_TILE
  let size = side * side * 12
  guard reserve(parts.length() * size) else { return 0 }
  for n, place in parts {
    let (x, y) = place
    let part = raw.scene(x~, y~, width=side, height=side) catch {
      _ => return 0
    }
    for i, v in part.data {
      store_float(n * size + i * 4, v)
    }
  }
  parts.length() * size
}

///|
/// Measure the noise in `bytes` bytes of flat parts from memory.
#export_name("noise")
pub fn noise(bytes : Int32) -> Unit {
  state.noise = @edit.NoiseSample::new(
    FixedArray::makei(bytes / 4, i => load_float(i * 4)),
  )
  state.color = None
  state.renderers.fill(None)
}

///|
fn keep_overview(overview : @edit.Scene) -> Unit {
  state.scenes[0] = Some(overview)
  state.analysis = None
  state.renderers.fill(None)
}

///|
/// Take Float32 pixels from memory as the overview (slot 0) or the detail
/// (slot 1) of the photograph.
#export_name("scene")
pub fn scene(
  slot : Int32,
  width : Int32,
  height : Int32,
  x : Double,
  y : Double,
  step : Double,
) -> Unit {
  // Slot one replaces the previous detail. In particular, consecutive
  // export strips have the same size and their pixels can be overwritten.
  let size = width * height * 3
  let data = if slot == 1 && state.detail.length() == size {
    state.detail
  } else {
    FixedArray::make(size, 0.0F)
  }
  for i in 0..<size {
    data[i] = load_float(i * 4)
  }
  let scene = @edit.Scene::new(
    width,
    height,
    data,
    x~,
    y~,
    step~,
    pyramid=slot == 0,
  )
  if slot == 0 {
    keep_overview(scene)
  } else {
    // Only the detail depends on it.
    state.scenes[slot] = Some(scene)
    state.detail = data
    state.renderers[1] = None
  }
}

///|
fn calibrated_photo(
  raw : @dng.RawImage,
  color : @dng.SceneColor,
  noise? : @edit.NoiseSample,
) -> @edit.Photo {
  let (width, height) = raw.scene_size()
  @edit.Photo::new(
    width,
    height,
    to_linear=(row, n, x, y, dx, dy) => color.to_linear(row, n, x, y, dx, dy),
    to_display=(row, n, x, y, dx, dy) => color.to_display(row, n, x, y, dx, dy),
    noise?,
  )
}

///|
/// The photograph with the white balance of the edits.
fn photo(edits : @edit.Edits) -> @edit.Photo? raise @dng.DngError {
  let { temperature, tint, .. } = edits
  if state.color is Some((t, g, photo)) && t == temperature && g == tint {
    return Some(photo)
  }
  guard state.raw is Some(raw) else { return None }
  let color = raw.scene_color(temperature?, tint~)
  let photo = calibrated_photo(raw, color, noise?=state.noise)
  state.color = Some((temperature, tint, photo))
  state.analysis_exact = false
  Some(photo)
}

///|
/// Render part of the finished picture. The request holds the edits, the
/// position `x`, `y` of the first raster pixel in finished pixels, the
/// raster size `width` × `height`, the `scale`, the scene `slot` and the
/// `cache` that keeps the prepared rectangle. With `draft` set, a change of
/// the white balance keeps the old analysis.
fn render(
  request : Json,
  edits : @edit.Edits,
  once~ : Bool = false,
) -> (@edit.Renderer, @edit.Raster)? raise @dng.DngError {
  guard photo(edits) is Some(photo) else { return None }
  let slot = number(request, "slot").to_int()
  guard state.scenes[0] is Some(overview) && state.scenes[slot] is Some(scene) else {
    return None
  }
  let draft = number(request, "draft") != 0.0
  if state.analysis is None || (!draft && !state.analysis_exact) {
    state.analysis = Some(@edit.Analysis::deferred(overview, photo))
    state.analysis_exact = true
  }
  guard state.analysis is Some(analysis) else { return None }
  let scale = number(request, "scale")
  let x = number(request, "x")
  let y = number(request, "y")
  let width = number(request, "width").to_int()
  let height = number(request, "height").to_int()
  let cache = number(request, "cache").to_int()
  let place = "\{slot} \{scale} \{width} \{height} \{x} \{y}"
  let renderer = match state.renderers[cache] {
    Some((p, renderer)) if p == place => renderer
    _ => {
      let renderer = @edit.Renderer::new(
        photo,
        analysis,
        scene,
        width,
        height,
        x~,
        y~,
        scale~,
      )
      state.renderers[cache] = Some((place, renderer))
      renderer
    }
  }
  renderer.update(photo, analysis)
  let raster = if once {
    renderer.render_once(edits)
  } else {
    renderer.render(edits)
  }
  Some((renderer, raster))
}

///|
/// Render as RGBA into memory, followed by the histogram as 1024 Int32. The
/// request can ask for the area of a local adjustment with `mask`, counted
/// from 1, and for marks on clipped pixels with `clip`. Returns the number of
/// picture bytes, 0 if nothing can be shown, or a negative error length.
#export_name("render")
pub fn render_rgba(size : Int32) -> Int32 {
  let request = read_json(size)
  let edits = @edit.Edits::parse(field(request, "edits"))
  let result = render(request, edits) catch {
    e => return -failure(Show::to_string(e))
  }
  guard result is Some((renderer, raster)) else { return 0 }
  let bytes = raster.width * raster.height * 4
  guard reserve(bytes + 4096) else { return 0 }
  if number(request, "histogram") != 0.0 {
    for i, n in raster.histogram() {
      store_word(bytes + i * 4, n)
    }
  }
  if number(request, "clip") != 0.0 {
    raster.show_clipping()
  }
  let mask = number(request, "mask").to_int()
  if mask > 0 {
    renderer.show_mask(edits, mask - 1)
  }
  raster.rgba((i, word) => store_word(i * 4, word))
  bytes
}

///|
/// White balance that makes the area around a photograph position neutral.
/// Returns the length of a JSON record with `temperature` and `tint`.
#export_name("neutral")
pub fn neutral(x : Double, y : Double) -> Int32 {
  guard state.raw is Some(raw) && state.scenes[0] is Some(scene) else {
    return 0
  }
  let camera = raw.meta.camera
  let shot = @dng.color_transform(camera) catch { _ => return 0 }
  guard shot.gains.length() == 3 else { return 0 }
  let color = scene.average(x, y, 2)
  let neutral = Array::makei(3, i => color[i] / shot.gains[i])
  let top = neutral[0].max(neutral[1]).max(neutral[2])
  // As in EditPreview::sample_white, a black or clipped channel cannot give a
  // reliable illuminant. Do not silently clamp it to a different white.
  if !neutral.all(v => v > 0.002 && v < 0.98) {
    return 0
  }
  let found = @dng.color_transform({
    ..camera,
    neutral: neutral.map(v => v / top),
    white_xy: [],
  }) catch {
    _ => return 0
  }
  if found.temperature < 2000.0 ||
    found.temperature >= 14999.9999 ||
    found.tint.abs() > 150.0 {
    return 0
  }
  write_json({
    "temperature": Json::number(found.temperature),
    "tint": Json::number(found.tint),
  })
}

///|
fn field(json : Json, key : String) -> Json {
  match json {
    Object(fields) => fields.get(key).unwrap_or(Json::null())
    _ => Json::null()
  }
}

///|
/// Suggest tone settings for the overview. Returns the length of the JSON.
#export_name("suggest")
pub fn suggest(size : Int32) -> Int32 {
  let edits = @edit.Edits::parse(field(read_json(size), "edits"))
  let image = photo(edits) catch { e => return -failure(Show::to_string(e)) }
  guard image is Some(photo) && state.scenes[0] is Some(overview) else {
    return 0
  }
  let analysis = @edit.Analysis::deferred(overview, photo)
  let g = edits.geometry
  let (w, h) = g.output_size(photo.width, photo.height)
  let scale = (400.0 / w.max(h).to_double()).min(1.0)
  let renderer = @edit.Renderer::new(
    photo,
    analysis,
    overview,
    (w.to_double() * scale).to_int().max(1),
    (h.to_double() * scale).to_int().max(1),
    scale~,
  )
  write_json(renderer.suggest(edits).to_json())
}

///|
/// Camera, lens and exposure for the exported file.
fn caption(meta : @dng.Metadata) -> @edit.Caption {
  let c = meta.capture
  fn text(value : String?) -> String {
    value.unwrap_or("").trim().to_owned()
  }

  {
    make: meta.make.trim().to_owned(),
    model: meta.model.trim().to_owned(),
    lens_make: text(c.lens_make),
    lens_model: text(c.lens_model),
    date: text(c.date_time_original),
    offset: text(c.offset_time_original),
    artist: text(c.artist),
    copyright: text(c.copyright),
    exposure_time: c.exposure_time.unwrap_or(0.0),
    f_number: c.f_number.unwrap_or(0.0),
    iso: c.iso.unwrap_or(0).reinterpret_as_int(),
    focal_length: c.focal_length.unwrap_or(0.0),
    focal_length_35mm: c.focal_length_35mm.unwrap_or(0),
  }
}
