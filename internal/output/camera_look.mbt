// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Binning affects local tone. Use the original dimensions for both the
/// command and the editor, independently of the window and the saved crop.
pub fn camera_step(width : Int32, height : Int32) -> Int32 {
  (width.max(height) - 1) / 1280 + 1
}

///|
pub fn camera_reference(data : Bytes, index : Int32) -> @dng.Image? {
  Some(@dng.decode_preview(data, index~, edge=720)) catch {
    _ => None
  }
}

///|
/// Fit the embedded color preview to the as-shot RAW. The studio and CLI
/// must use the same full-frame samples, even after zooming or cropping.
/// Supply either the file used to decode `raw` or its reduced reference.
pub fn camera_look(
  raw : @dng.RawImage,
  data : Bytes,
  reference? : @dng.Image,
  overview? : @edit.Scene,
) -> @edit.Edits? raise @dng.DngError {
  let target = match reference {
    Some(image) => image
    None => {
      guard raw.meta.camera_preview(data) is Some(index) &&
        camera_reference(data, index) is Some(image) else {
        return None
      }
      image
    }
  }
  let preview = @edit.Raster::from_rgb8(
    target.width,
    target.height,
    target.pixels[:],
  )
  let plain = @edit.Edits::new()
  let original = photo(raw, plain)
  let step = camera_step(original.width, original.height)
  let scene = match overview {
    Some(full) if full.step == step.to_double() &&
      full.x == 0.0 &&
      full.y == 0.0 &&
      full.width == (original.width - 1) / step + 1 &&
      full.height == (original.height - 1) / step + 1 => full
    _ => {
      let tile = raw.scene(step~)
      @edit.Scene::new(
        tile.width,
        tile.height,
        tile.data,
        step=step.to_double(),
      )
    }
  }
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
