// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// The studio samples flat regions only when an edit needs noise reduction.
fn measure_noise(
  raw : @dng.RawImage,
  overview : @edit.Scene,
) -> @edit.NoiseSample? raise @dng.DngError {
  let (width, height) = raw.scene_size()
  let parts = overview.flat_parts(width, height)
  let side = @edit.NOISE_TILE
  let length = side * side * 3
  let samples = FixedArray::make(length * parts.length(), 0.0F)
  for i, point in parts {
    let (x, y) = point
    let part = raw.scene(x~, y~, width=side, height=side)
    part.data.blit_to(samples, dst_offset=i * length, len=length)
  }
  @edit.NoiseSample::new(samples)
}

///|
/// Analyze the overview and noise once. Render strips in 0..<plan.count,
/// consuming each one before requesting the next to reuse scene storage.
pub fn prepare(
  raw : @dng.RawImage,
  settings : @recipe.Settings,
) -> (@recipe.Plan, (Int32) -> @edit.Raster raise @dng.DngError) raise {
  let (plan, _, renderer) = renderers(raw, settings)
  (plan, index => renderer(index).render_once(plan.edits))
}

///|
fn renderers(
  raw : @dng.RawImage,
  settings : @recipe.Settings,
) -> (
  @recipe.Plan,
  @edit.NoiseSample?,
  (Int32) -> @edit.Renderer raise @dng.DngError,
) raise {
  let (width, height) = raw.scene_size()
  guard width > 0 && height > 0 else { raise Failure("invalid picture size") }
  guard settings.plan((width, height), planes=raw.meta.color_planes)
    is Some(plan) else {
    raise Failure(@recipe.JPEG_SIZE_ERROR)
  }
  let edits = plan.edits
  let step = settings.sampling.step(width, height)
  let tile = raw.scene(step~)
  let overview = @edit.Scene::new(
    tile.width,
    tile.height,
    tile.data,
    step=step.to_double(),
  )
  let noise = if edits.noise > 0.0 || edits.color_noise > 0.0 {
    measure_noise(raw, overview)
  } else {
    None
  }
  let photo = photo(raw, edits, noise?)
  let analysis = @edit.Analysis::new(overview, photo)
  let mut scratch : FixedArray[Float] = []
  fn renderer(index : Int32) -> @edit.Renderer raise @dng.DngError {
    let (y, rows, bounds) = plan.part(index)
    let (scene, next) = detail(raw, bounds, plan.step, scratch)
    scratch = next
    @edit.Renderer::new(
      photo,
      analysis,
      scene,
      plan.width,
      rows,
      y~,
      scale=plan.scale,
    )
  }
  (plan, noise, renderer)
}

///|
/// HDR is chosen at export time, independent of the stored recipe.
pub(all) struct HdrOptions {
  headroom : Double?
  scale : Int32?
  rgb_gain_map : Bool
}

///|
/// Write the header first, then consume the strips once in order.
/// An HDR header needs the size of both JPEGs, so retain compressed
/// scans and gain codes until the last strip, never the full rasters.
pub fn encoded_strips(
  raw : @dng.RawImage,
  settings : @recipe.Settings,
  hdr? : HdrOptions,
  omitted_gain? : Ref[Bool],
) -> (Bytes, Int32, (Int32) -> Bytes raise @dng.DngError) raise {
  let (plan, noise, renderer) = renderers(raw, settings)
  let (writer, header) = Writer::new(
    raw.meta,
    settings.format,
    plan.width,
    plan.height,
    bits=settings.bits,
    quality=settings.quality,
    strip=plan.strip,
  )
  guard hdr is Some({ headroom, scale, rgb_gain_map, }) else {
    return (
      header,
      plan.count,
      index => writer.push(renderer(index).render_once(plan.edits), index),
    )
  }
  guard writer is JPEG(jpeg, _) else {
    raise Failure("HDR requires JPEG output")
  }
  let map = @hdr.GainMap::new(jpeg, headroom?, scale?, rgb_gain_map~)
  let source = @hdr.hdr_profile(raw)
  let linear = photo(source, plan.edits, noise?, linear=true)
  let gains = @buffer.Buffer(capacity=map.width * map.height)
  let scans : Array[Bytes] = []
  let mut size = 0
  let mut scratch : FixedArray[Float] = []
  for index in 0..<plan.count {
    let (_, _, bounds) = plan.part(index)
    let (scene, next) = detail(source, bounds, plan.step, scratch, linear=true)
    scratch = next
    let (scan, codes) = map.render(
      index,
      renderer(index),
      plan.edits,
      linear=(linear, scene),
    )
    size += scan.length()
    scans.push(scan)
    gains.write_bytesview(codes)
  }
  let has_gain = gains.view().iter().any(code => code != 0)
  if omitted_gain is Some(flag) {
    flag.val = !has_gain
  }
  let header = if has_gain {
    let exif = jpeg_exif(raw.meta, plan.width, plan.height)
    let (primary, secondary) = map.finish(size, gains.to_bytes(), exif~)
    scans.push(secondary)
    primary
  } else {
    header
  }
  (header, scans.length(), index => scans[index])
}
