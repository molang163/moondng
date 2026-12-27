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
/// Render one photograph at a time. The output file receives the same
/// header and ordered strips as the studio download, without a full raster.
async fn apply_recipe(
  settings : @recipe.Settings,
  source : String,
  target : String,
) -> Unit {
  if @fs.exists(target) {
    raise FileError("output already exists: '\{target}'")
  }
  let raw = read_photo(source)
  let (width, height) = raw.scene_size()
  guard width > 0 && height > 0 else { raise FileError("invalid picture size") }
  guard settings.plan((width, height), planes=raw.meta.color_planes)
    is Some(plan) else {
    raise FileError("JPEG is limited to 65535 pixels per side")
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
  let photo = @output.photo(raw, edits, noise?)
  let analysis = @edit.Analysis::new(overview, photo)
  let (writer, header) = @output.Writer::new(
    raw.meta,
    settings.format,
    plan.width,
    plan.height,
    bits=settings.bits,
    quality=settings.quality,
    strip=plan.strip,
  )
  save_with(target, file => {
    file.write(header)
    let mut scratch : FixedArray[Float] = []
    for index in 0..<plan.count {
      let (y, rows, bounds) = plan.part(index)
      let (scene, next) = @output.detail(raw, bounds, plan.step, scratch)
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
      file.write(writer.push(renderer.render_once(edits), index))
    }
  })
}

///|
async fn batch(source : String, output : String, recipe : String) -> Unit {
  let text = @fs.read_text(recipe) catch {
    err => raise FileError("cannot read recipe '\{recipe}': \{err}")
  }
  let settings = match @recipe.Settings::parse(text) {
    Ok(value) => value
    Err(message) => raise Usage("invalid recipe '\{recipe}': \{message}")
  }
  let names = @fs.readdir(source, include_hidden=false, sort=true) catch {
    err => raise FileError("cannot list '\{source}': \{err}")
  }
  let mut count = 0
  let mut failed = 0
  for name in names {
    if !name.to_lower().has_suffix(".dng") {
      continue
    }
    let path = @path.Path(source).join(@path.Path(name)).to_string()
    // If stat fails (e.g. a broken symlink), the normal open below will
    // report it for just this input, without losing the rest of the batch.
    let kind = @fs.kind(path) catch { _ => Unknown }
    if !(kind is (Regular | Unknown)) {
      continue
    }
    if count == 0 {
      @fs.mkdir(output, recursive=true, allow_existing=true) catch {
        err => raise FileError("cannot create directory '\{output}': \{err}")
      }
    }
    count += 1
    let stem = name[:name.length() - 4]
    let target = @path.Path(output)
      .join(@path.Path("\{stem}.\{settings.format}"))
      .to_string()
    apply_recipe(settings, path, target) catch {
      err => {
        let reason = match err {
          FileError(message) | Usage(message) => message
          other => "\{other}"
        }
        @stdio.stderr.text.write("moondng: \{name}: \{reason}\n")
        failed += 1
        continue
      }
    }
    write_line(target)
  }
  if count == 0 {
    raise FileError("no DNG files in '\{source}'")
  }
  if failed > 0 {
    raise FileError("batch failed for \{failed} of \{count} photos")
  }
}
