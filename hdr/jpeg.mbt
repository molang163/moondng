// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// An input to the JPEG encoder is invalid.
pub suberror JpegError {
  InvalidOption(String)
}

///|
/// Prefer the unique HDR profile in the current DNG profile group for
/// the linear rendition. An explicit profile choice can skip this step.
pub fn hdr_profile(raw : @dng.RawImage) -> @dng.RawImage raise @dng.DngError {
  let profiles = raw.meta.camera_profiles
  let selected = profiles[raw.meta.selected_profile]
  if selected.hdr || selected.group.is_empty() {
    return raw
  }
  let mut match_index = -1
  for i, profile in profiles {
    if profile.hdr && profile.group == selected.group {
      if match_index >= 0 {
        return raw
      }
      match_index = i
    }
  }
  if match_index < 0 {
    raw
  } else {
    raw.with_profile(match_index)
  }
}

///|
fn read_float(data : Bytes, at : Int32) -> Double {
  Float::reinterpret_from_int(
    data[at].to_int() |
    (data[at + 1].to_int() << 8) |
    (data[at + 2].to_int() << 16) |
    (data[at + 3].to_int() << 24),
  ).to_double()
}

///|
/// Encode an opaque sRGB8 development as a standard JPEG. Supply a
/// matching develop_float result to include a luminance gain map.
/// With no highlights to store (all gain codes zero), the result is the
/// same ordinary JPEG as when the linear image is omitted. Set
/// `rgb_gain_map=true` to repeat the same gain in all three channels.
/// Pass `omitted_gain` to learn whether a requested gain map was empty.
/// The primary image uses the same encoder and strip boundaries.
pub fn jpeg(
  image : @dng.Image,
  linear? : @dng.FloatImage,
  quality~ : Int32 = 92,
  headroom~ : Double = 4.0,
  scale~ : Int32 = 4,
  rgb_gain_map~ : Bool = false,
  exif~ : Bytes = b"",
  omitted_gain? : Ref[Bool],
) -> Bytes raise JpegError {
  guard image.bits == 8 &&
    image.stage == SRGB &&
    image.tone != Linear &&
    image.alpha is None else {
    raise InvalidOption("JPEG requires opaque 8-bit sRGB display pixels")
  }
  let w = image.width
  let h = image.height
  guard w > 0 && w <= 65535 && h > 0 && h <= 65535 && exif.length() <= 65000 else {
    raise InvalidOption("JPEG dimensions or Exif length out of range")
  }
  guard quality >= 1 && quality <= 100 else {
    raise InvalidOption("JPEG quality must be between 1 and 100")
  }
  let writer = @edit.JpegWriter::new(w, h, quality~)
  let gain = if linear is Some(scene) {
    guard scene.width == w && scene.height == h && scene.stage == SRGB else {
      raise InvalidOption("expected a matching linear sRGB development")
    }
    Some(GainMap::new(writer, headroom~, scale~, rgb_gain_map~))
  } else {
    None
  }
  let map = @buffer.Buffer()
  let scans : Array[Bytes] = []
  let mut size = 0
  for i in 0..<writer.strips() {
    let y = i * writer.strip
    let rows = writer.strip.min(h - y)
    let first = y * w * 3
    let sdr = image.pixels[first:first + rows * w * 3]
    let scan = writer.encode(@edit.Raster::from_rgb8(w, rows, sdr), i)
    scans.push(scan)
    size += scan.length()
    if gain is Some(g) && linear is Some(scene) {
      let data = scene.pixels
      map.write_bytesview(
        g.reduce(sdr, rows, p => {
          let at = (first + p) * 4
          luma(
            read_float(data, at),
            read_float(data, at + 4),
            read_float(data, at + 8),
          )
        }),
      )
    }
  }
  let (header, secondary) = if gain is Some(g) &&
    map.view().iter().any(code => code != 0) {
    g.finish(size, map.to_bytes(), exif~)
  } else {
    (insert_metadata(writer.header(exif~), srgb_icc), b"")
  }
  let out = @buffer.Buffer(capacity=header.length() + size + secondary.length())
  out.write_bytesview(header)
  for scan in scans {
    out.write_bytesview(scan)
  }
  out.write_bytesview(secondary)
  if omitted_gain is Some(flag) {
    flag.val = gain is Some(_) && secondary.is_empty()
  }
  out.to_bytes()
}
