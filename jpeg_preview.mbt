// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Copy the original JPEG bytes of a rendered preview without decoding its
/// pixels. The default is Metadata::preferred_preview. Returns None for no
/// preview, other formats or blocks that require TIFF assembly, tables or
/// cropping. Use decode_auxiliary for those. The JPEG retains its own color
/// and orientation metadata. No TIFF tags are inserted.
///
/// The same layout and first-scan checks as decode_auxiliary apply.
/// A bad index raises InvalidOption, a malformed header Invalid, and an
/// unsupported layout Unsupported. This does not verify the entropy data.
///
/// ```mbt check
/// test {
///   // The example embeds uncompressed RGB.
///   assert_eq(@moondng.jpeg_preview(example_dng()), None)
/// }
/// ```
pub fn jpeg_preview(data : Bytes, index? : Int32) -> Bytes? raise DngError {
  let file = DngFile::open(data)
  if index is None && file.main.meta.preferred_preview() is None {
    return None
  }
  let (dir, info) = file.select_image(index)
  guard info.role is (Preview | Alternative) &&
    info.compression == 7 &&
    info.bits == 8 &&
    info.photometric is (1 | 6) else {
    return None
  }
  ignore(file.root.version(1, 1, false, info.compression, info.sample_format))
  let layout = dir.plain_header(file.main, info, file.reserved, []).layout
  guard layout.offsets is [start] &&
    layout.jpeg_tables is None &&
    layout.width == info.width &&
    layout.height == info.height else {
    return None
  }
  let stream = data[start:start + layout.counts[0]]
  // The strip count can include padding or an appended MPF image.
  guard stream.has_suffix(b"\xff\xd9") || stream.find(b"\xff\xd9") is Some(_) else {
    raise Invalid("missing JPEG preview EOI")
  }
  Some(stream.to_owned())
}
