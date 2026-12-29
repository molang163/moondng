// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// List the fields in the first Classic TIFF or BigTIFF directory.
/// This reads tag numbers, field types and element counts only. It does
/// not follow links or check payloads, and does not require DNG tags.
/// The last entry wins for duplicate tags.
pub fn tiff_fields(data : Bytes) -> Array[TagInfo] raise DngError {
  let (file, big) = tiff_header(data)
  let dir = file.directory(file.index(if big { 8 } else { 4 }, big), big)
  TagIndex::new(dir, dir, []).list()
}

///|
/// Decode one self-contained Huffman lossless JPEG (SOF3), without a
/// TIFF wrapper. Pass the expected total number of samples across all
/// components. The frame supplies the precision. Components must have
/// equal sampling factors. The limit is 100 million samples.
/// Set legacy only for the pre-DNG-1.1 convention.
pub fn decode_lossless_jpeg(
  data : Bytes,
  samples~ : Int32,
  legacy~ : Bool = false,
) -> Samples raise DngError {
  guard samples > 0 && samples <= @ljpeg.MAX_SAMPLES else {
    raise InvalidOption("expected 1 to 100000000 JPEG samples")
  }
  decode_sof3(data, 0, data.length(), samples, 1, 16, legacy, sector=1)
}
