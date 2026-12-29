// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Test-only native reference for a studio JPEG recipe with the HDR switch.
// The released CLI does not accept --recipe together with --ultra-hdr.
async fn main {
  guard @env.args()[1:] is [src, file, dest] else {
    abort("expected INPUT.dng RECIPE.json OUTPUT.jpg")
  }
  let raw = @dng.decode(@fs.read_binary(src))
  let text = @recipe.decode(@fs.read_binary(file))
  guard @recipe.Settings::parse(text) is Ok(settings) else {
    abort("invalid studio recipe")
  }
  let (width, height) = raw.scene_size()
  guard settings.format == "jpg" &&
    settings.plan((width, height), planes=raw.meta.color_planes)
    is Some(plan) else {
    abort("expected a JPEG export plan")
  }
  let edits = plan.edits
  guard edits.exposure == 0.8 && edits.noise == 0.0 && edits.color_noise == 0.0 else {
    abort("expected +0.8 EV without denoising")
  }
  let step = settings.sampling.step(width, height)
  let tile = raw.scene(step~)
  let overview = @edit.Scene::new(
    tile.width,
    tile.height,
    tile.data,
    step=step.to_double(),
  )
  let photo = @output.photo(raw, edits)
  let analysis = @edit.Analysis::new(overview, photo)
  let unclipped = @hdr.hdr_profile(raw)
  let linear = @output.photo(unclipped, edits, linear=true)
  let jpeg = @edit.JpegWriter::new(
    plan.width,
    plan.height,
    quality=settings.quality,
    subsampled=settings.quality < 90,
    strip=plan.strip,
  )
  let map = @hdr.GainMap::new(jpeg, rgb_gain_map=true)
  let scans = @buffer.Buffer()
  let codes = @buffer.Buffer()
  for index in 0..<plan.count {
    let (y, rows, bounds) = plan.part(index)
    let (scene, _) = @output.detail(raw, bounds, plan.step, [])
    let (light, _) = @output.detail(unclipped, bounds, plan.step, [], linear=true)
    let renderer = @edit.Renderer::new(
      photo,
      analysis,
      scene,
      plan.width,
      rows,
      y~,
      scale=plan.scale,
    )
    let (scan, gain) = map.render(index, renderer, edits, linear=(linear, light))
    scans.write_bytesview(scan)
    codes.write_bytesview(gain)
  }
  let exif = @output.jpeg_exif(raw.meta, plan.width, plan.height)
  let gains = codes.to_bytes()
  guard gains.length() == map.width * map.height &&
    gains.iter().any(code => code != 0) else {
    abort("expected a full, nonzero gain map for this photograph")
  }
  let (header, secondary) = map.finish(scans.length(), gains, exif~)
  let out = @buffer.Buffer()
  out.write_bytesview(header)
  out.write_bytesview(scans.to_bytes())
  out.write_bytesview(secondary)
  @fs.write_binary(dest, out.to_bytes(), create_mode=CreateNew)
}
