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
  let (width, height) = raw.scene_size()
  guard width > 0 && height > 0 else { raise Failure("invalid picture size") }
  guard settings.plan((width, height), planes=raw.meta.color_planes)
    is Some(plan) else {
    raise Failure("JPEG is limited to 65535 pixels per side")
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
  fn render(index : Int32) -> @edit.Raster raise @dng.DngError {
    let (y, rows, bounds) = plan.part(index)
    let (scene, next) = detail(raw, bounds, plan.step, scratch)
    scratch = next
    let renderer = @edit.Renderer::new(
      photo,
      analysis,
      scene,
      plan.width,
      rows,
      y~,
      scale=plan.scale,
    )
    renderer.render_once(edits)
  }
  (plan, render)
}

///|
/// Write the header first, then consume the strips once in order.
/// The Node bridge collects them in memory, the file CLI streams them.
pub fn encoded_strips(
  raw : @dng.RawImage,
  settings : @recipe.Settings,
) -> (Bytes, Int32, (Int32) -> Bytes raise @dng.DngError) raise {
  let (plan, render) = prepare(raw, settings)
  let (writer, header) = Writer::new(
    raw.meta,
    settings.format,
    plan.width,
    plan.height,
    bits=settings.bits,
    quality=settings.quality,
    strip=plan.strip,
  )
  (header, plan.count, index => writer.push(render(index), index))
}
