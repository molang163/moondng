// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Find the largest primary color preview suitable for trying a camera
/// preset. Pass the same file used to obtain this metadata. The result is
/// an index for `decode_preview` or `decode_auxiliary`. Only directories and
/// JPEG headers are checked here. Decoding, color management and comparison in
/// `Renderer::camera_look` can still reject the candidate.
///
/// ```mbt check
/// test {
///   let file = example_dng()
///   // This example has only a one-pixel preview.
///   assert_eq(@moondng.inspect_dng(file).camera_preview(file), None)
/// }
/// ```
pub fn Metadata::camera_preview(self : Metadata, data : Bytes) -> Int32? {
  guard self.color_planes > 1 &&
    self.display_size() is Some((w, h)) &&
    w.min(h) >= 24 &&
    w.max(h) <= 6 * w.min(h) else {
    return None
  }
  let (file, big) = tiff_header(data) catch { _ => return None }
  let mut best = None
  let mut area = 0
  for info in self.auxiliary {
    let (x, y) = (info.width, info.height)
    // Four samples across the short side of each of the 24 fitting cells.
    guard info.role == Preview &&
      info.preview is Some(_) &&
      info.photometric is (2 | 6) &&
      info.samples_per_pixel == 3 &&
      info.orientation >= 1 &&
      info.orientation <= 8 &&
      x.min(y) >= 96 &&
      fits_image_size(x, y) &&
      x <= MAX_IMAGE_SAMPLES / y / 3 &&
      x * y > area else {
      continue
    }
    // The preview can be stored either sideways or already rotated.
    let a = x.max(y).to_double() * w.min(h).to_double()
    let b = x.min(y).to_double() * w.max(h).to_double()
    guard a.max(b) <= 1.1 * a.min(b) &&
      info.ifd_offset >= 0 &&
      info.ifd_offset < data.length().to_int64() else {
      continue
    }
    try {
      let dir = file.directory(info.ifd_offset.to_int(), big, image=true)
      // A single packed YCbCr strip gets its actual byte count during
      // directory inspection. Repeat that check on this fresh directory.
      if info.photometric == 6 && info.compression == 1 {
        dir.reserve_preview(data.length().to_uint64(), 1, (_, _) => ())
      }
      ignore(dir.plain_layout(self, info, [], [], header_only=true))
    } catch {
      _ => continue
    }
    best = Some(info.index)
    area = x * y
  }
  best
}
