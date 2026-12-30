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
  /// Belongs to file, not to the open RAW. Cleared on replacement or take.
  mut peeked : @dng.Image?
  /// Decoded file, with pixels in the first worker and any replicas.
  mut raw : @dng.RawImage?
  mut reference : @dng.Image?
  mut blocks : Array[ArrayView[@dng.RawBlock]]
  mut incoming : FixedArray[UInt16]
  mut detail : FixedArray[Float]
  mut color : (Double?, Double, @edit.Photo)?
  /// Overview, detail, linear HDR detail and the optional camera grid.
  scenes : FixedArray[@edit.Scene?]
  mut analysis : @edit.Analysis?
  mut analysis_exact : Bool
  /// Keep the fitted view, detail, preset and reduced draft separate.
  renderers : FixedArray[(String, @edit.Renderer)?]
  mut tile : @dng.SceneTile?
  mut camera_band : @dng.SceneTile?
  mut scratch : FixedArray[Float]
  /// Noise measured in flat parts of the photograph on request.
  mut noise : @edit.NoiseSample?
  mut export_plan : (Output, @edit.Edits)?
}

///|
let state : State = {
  file: [],
  peeked: None,
  raw: None,
  reference: None,
  blocks: [],
  incoming: [],
  detail: [],
  color: None,
  scenes: [None, None, None, None],
  analysis: None,
  analysis_exact: false,
  renderers: [None, None, None, None],
  tile: None,
  camera_band: None,
  scratch: [],
  noise: None,
  export_plan: None,
}

///|
fn read_json(size : Int32) -> Json {
  @json.parse(@utf8.decode_lossy(read_bytes(size))) catch {
    _ => Json::null()
  }
}

///|
fn write_json(json : Json) -> Int32 {
  write_bytes(@utf8.encode(json.stringify()))
}

///|
fn failure(reason : String, code~ : String = "") -> Int32 {
  write_json({ "error": Json::string(reason), "errorCode": Json::string(code) })
}

///|
/// A failed linear-memory growth still leaves the first page available
/// for the short error response.
fn memory_failure() -> Int32 {
  failure("out of memory", code="memory")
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
/// Decode the file in place of the previous one. With `pixels=false` only its
/// description and color data are kept. Returns the length of a JSON report
/// written to memory.
#export_name("open")
pub fn open_file(
  pixels : Bool,
  workers : Int32,
  extra : Int32,
  camera : Bool,
) -> Int32 {
  state.raw = None
  state.reference = if camera && pixels { state.peeked } else { None }
  state.blocks = []
  state.incoming = []
  state.detail = []
  state.color = None
  state.scenes.fill(None)
  state.analysis = None
  state.renderers.fill(None)
  state.tile = None
  state.camera_band = None
  state.scratch = []
  state.noise = None
  state.export_plan = None
  let data = take_file()
  let mut limit = 1
  let mut camera_step = 0
  let raw = try {
    let header = @dng.decode_header(data)
    let meta = header.meta
    // Limit advance work to the corrected sensor paths. A plain RGB
    // overview or simple Bayer bin often costs less than its JPEG.
    let warp = header.scene_needs_warp()
    let calibrated = meta.samples_per_pixel == 3 &&
      (meta.linearization_entries > 0 || meta.black_repeat_dim != [1, 1])
    if camera &&
      pixels &&
      (warp || calibrated) &&
      meta.camera_preview(data) is Some(index) {
      if state.reference is None {
        state.reference = reduced_reference(meta, data, index)
      }
      let (width, height) = header.scene_size()
      camera_step = @output.camera_step(width, height)
    }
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
    let direct = bayer && (workers == 1 || (workers == 2 && !warp))
    if !direct && multi {
      state.blocks = block_batches(header)
    }
    if (pixels && state.blocks.is_empty()) || (direct && limit > 1) {
      @dng.decode(data)
    } else {
      header
    }
  } catch {
    e => return write_json(@inspect.diagnostic(e, input=data))
  }
  let shot = raw.scene_color() catch {
    e => return write_json(@inspect.diagnostic(e))
  }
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
    "camera_cached": Json::boolean(state.reference is Some(_)),
    "camera_step": Json::number(camera_step.to_double()),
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
/// Use the same profile for the camera samples and their row transforms.
/// In particular, a display tile may have clipped channels before binning.
fn camera_tile(
  raw : @dng.RawImage,
  x : Int32,
  y : Int32,
  width : Int32,
  height : Int32,
  step : Int32,
  ahd : Bool,
  linear : Bool,
  reuse : FixedArray[Float],
) -> @dng.SceneTile raise @dng.DngError {
  let source = if linear { @hdr.hdr_profile(raw) } else { raw }
  let algorithm : @dng.Demosaicer = if ahd && raw.meta.bayer.is_bayer() {
    AHD
  } else {
    Bilinear
  }
  source.scene(x~, y~, width~, height~, step~, algorithm~, linear~, reuse~)
}

///|
/// Take a rectangle in photograph pixels out of the decoded file, averaging
/// `step` × `step` pixels. `tile_part` hands out its pixels. Returns 1 on success
/// or a negative JSON length for a rejected tile.
#export_name("tile")
pub fn tile(
  x : Int32,
  y : Int32,
  width : Int32,
  height : Int32,
  step : Int32,
  ahd : Bool,
  linear : Bool,
  camera_step : Int32,
) -> Int32 {
  guard state.raw is Some(raw) else { return 0 }
  if camera_step > 0 {
    let (display, camera) = raw.scene_pair(
      step~,
      other_step=camera_step,
      y~,
      height~,
    ) catch {
      e => return -write_json(@inspect.diagnostic(e))
    }
    state.tile = Some(display)
    state.camera_band = Some(camera)
    return 1
  }
  let part = camera_tile(
    raw,
    x,
    y,
    width,
    height,
    step,
    ahd,
    linear,
    state.scratch,
  ) catch {
    e => return -write_json(@inspect.diagnostic(e))
  }
  state.tile = Some(part)
  1
}

///|
/// Write part of the last tile to memory as Float32, counted in pixels of
/// the tile. Return the clipped width and height in the high and low
/// 32 bits respectively. Either side of a panorama can exceed 65535.
#export_name("tile_part")
pub fn tile_part(
  x : Int32,
  y : Int32,
  width : Int32,
  height : Int32,
  camera : Bool,
) -> Int64 {
  let part = if camera { state.camera_band } else { state.tile }
  guard part is Some(tile) else { return 0 }
  let width = width.min(tile.width - x)
  let height = height.min(tile.height - y)
  guard x >= 0 && y >= 0 && width > 0 && height > 0 else { return 0 }
  guard reserve(width * height * 12) else {
    return -memory_failure().to_int64()
  }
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
  fn scene(t : @dng.SceneTile) {
    @edit.Scene::new(t.width, t.height, t.data, step=t.step.to_double())
  }
  if state.tile is Some(tile) {
    if overview {
      state.scratch = []
      keep_overview(scene(tile))
      state.scenes[3] = state.camera_band.map(scene)
    } else if tile.step == 1 {
      state.scratch = tile.data
    }
  }
  state.tile = None
  state.camera_band = None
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
/// Reserve pixels for the overview (slot 0), detail (slot 1), linear HDR
/// detail (slot 2) or camera grid (slot 3). Scene::new wraps the array.
/// The caller fills it before the next request.
fn scene_pixels(
  slot : Int32,
  width : Int32,
  height : Int32,
  x : Double,
  y : Double,
  step : Double,
) -> FixedArray[Float] {
  // Slot one replaces the previous detail. In particular, consecutive
  // export strips have the same size and their pixels can be overwritten.
  let size = width * height * 3
  let data = if slot == 1 && state.detail.length() == size {
    state.detail
  } else {
    FixedArray::make(size, 0.0F)
  }
  let scene = @edit.Scene::new(
    width,
    height,
    data,
    x~,
    y~,
    step~,
    pyramid=slot == 0 || slot == 3,
  )
  if slot == 0 {
    keep_overview(scene)
  } else {
    state.scenes[slot] = Some(scene)
    if slot == 1 {
      // The linear HDR detail, if any, arrives after the display detail.
      state.detail = data
      state.scenes[2] = None
      state.renderers[1] = None
    }
  }
  data
}

///|
/// The photograph with the white balance of the edits.
fn photo(edits : @edit.Edits) -> @edit.Photo? raise @dng.DngError {
  let { temperature, tint, .. } = edits
  if state.color is Some((t, g, photo)) && t == temperature && g == tint {
    return Some(photo)
  }
  guard state.raw is Some(raw) else { return None }
  let photo = @output.photo(raw, edits, noise?=state.noise)
  state.color = Some((temperature, tint, photo))
  state.analysis_exact = false
  Some(photo)
}

///|
/// Prepare part of the finished picture. The request holds the edits, the
/// position `x`, `y` of the first raster pixel in finished pixels, the
/// raster size `width` × `height`, the `scale`, the scene `slot` and the
/// `cache` that keeps the prepared rectangle. With `draft` set, a change of
/// the white balance keeps the old analysis.
fn renderer_for(
  request : Json,
  edits : @edit.Edits,
) -> @edit.Renderer? raise @dng.DngError {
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
  let noise_y = number(request, "noise_y")
  let noise_height = number(request, "noise_height").to_int()
  let place = "\{slot} \{scale} \{width} \{height} \{x} \{y} \{noise_y} \{noise_height}"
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
        noise_window?=if noise_height > height {
          Some((noise_y, noise_height))
        } else {
          None
        },
      )
      state.renderers[cache] = Some((place, renderer))
      renderer
    }
  }
  renderer.update(photo, analysis)
  Some(renderer)
}

///|
/// Render as RGBA into memory, followed by the histogram as 1024 Int32. The
/// request can ask for the area of a local adjustment with `mask`, counted
/// from 1, and for marks on clipped pixels with `clip`. Returns the number of
/// picture bytes, 0 if nothing can be shown, or a negative error length.
#export_name("render_rgba")
pub fn render_rgba(size : Int32) -> Int32 {
  let request = read_json(size)
  let edits = @edit.Edits::parse(field(request, "edits"))
  let result = renderer_for(request, edits) catch {
    e => return -write_json(@inspect.diagnostic(e, white_balance=true))
  }
  guard result is Some(renderer) else { return 0 }
  let raster = renderer.render(edits)
  let bytes = raster.width * raster.height * 4
  guard reserve(bytes + 4096) else { return -memory_failure() }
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
  let image = photo(edits) catch {
    e => return -write_json(@inspect.diagnostic(e, white_balance=true))
  }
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
