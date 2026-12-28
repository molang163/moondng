// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Fit the embedded color preview to the as-shot RAW. The studio and CLI
/// must use the same full-frame samples, even after zooming or cropping.
/// Pass the bytes of the file from which `raw` was decoded.
pub fn camera_look(
  raw : @dng.RawImage,
  data : Bytes,
) -> @edit.Edits? raise @dng.DngError {
  guard raw.meta.camera_preview(data) is Some(index) else { return None }
  let target = @dng.decode_preview(data, index~, edge=720) catch {
    _ => return None
  }
  let preview = @edit.Raster::from_rgb8(
    target.width,
    target.height,
    target.pixels[:],
  )
  let plain = @edit.Edits::new()
  let original = photo(raw, plain)
  // Binning affects the local tone maps. Choose it from the original
  // dimensions alone, independently of the display's overview step.
  let step = (original.width.max(original.height) - 1) / 1280 + 1
  let tile = raw.scene(step~)
  let scene = @edit.Scene::new(
    tile.width,
    tile.height,
    tile.data,
    step=step.to_double(),
  )
  let renderer = @edit.Renderer::new(
    original,
    @edit.Analysis::deferred(scene, original),
    scene,
    scene.width,
    scene.height,
    scale=1.0 / scene.step,
  )
  let shot = raw.scene_color()
  renderer.camera_look(Some(preview), as_shot=(shot.temperature, shot.tint), balance=(
    k,
    t,
  ) => {
    Some(photo(raw, { ..plain, temperature: Some(k), tint: t, })) catch {
      _ => None
    }
  })
}
