// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Binning affects local tone. Use the original dimensions for both the
/// command and the editor, independently of the window and the saved crop.
pub fn camera_step(width : Int32, height : Int32) -> Int32 {
  (width.max(height) - 1) / 1280 + 1
}

///|
const CAMERA_EDGE : Int32 = 720

///|
pub fn camera_reference(data : Bytes, index : Int32) -> @dng.Image? {
  Some(@dng.decode_preview(data, index~, edge=CAMERA_EDGE)) catch {
    _ => None
  }
}

///|
// A JPEG XL preview is decoded at its stored resolution. Look for a
// smaller copy of the same rendering only when the user requests it.
fn camera_target(meta : @dng.Metadata, data : Bytes) -> @dng.Image? {
  guard meta.camera_preview(data) is Some(index) else { return None }
  let full = meta.auxiliary[index]
  let long = full.width.max(full.height)
  if full.compression == 52546 &&
    long > CAMERA_EDGE &&
    full.preview is Some(original) {
    let short = full.width.min(full.height)
    let mut best = long
    let mut smaller = None
    for info in meta.auxiliary {
      let x = info.width.max(info.height)
      let y = info.width.min(info.height)
      guard info.role == Preview &&
        info.photometric is (2 | 6) &&
        info.samples_per_pixel == 3 &&
        x >= CAMERA_EDGE &&
        x < best &&
        info.preview is Some(copy) &&
        copy.digest == original.digest else {
        continue
      }
      // Allow a pixel of rounding when scaling or turning the frame.
      let expected = x.to_double() * short.to_double() / long.to_double()
      if (y.to_double() - expected).abs() <= 1.0 {
        best = x
        smaller = Some(info.index)
      }
    }
    if smaller is Some(i) && camera_reference(data, i) is Some(image) {
      return Some(image)
    }
  }
  camera_reference(data, index)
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
      guard camera_target(raw.meta, data) is Some(image) else { return None }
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
