// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// All stored sensor samples, including optically masked margins.
/// samples[y * meta.width + x] has not been normalized or white balanced.
pub struct RawImage {
  meta : Metadata
  samples : FixedArray[UInt16]
}

///|
/// Decode a Classic TIFF DNG containing uncompressed 16-bit Bayer strips.
/// Validate every strip before allocating the sensor plane. Physical strip
/// offsets need not be sorted or adjacent.
pub fn decode(data : Bytes) -> RawImage raise DngError {
  let parsed = parse_dng(data)
  let meta = parsed.meta
  let samples : FixedArray[UInt16] = FixedArray::make(
    meta.width * meta.height,
    0,
  )
  let mut dest = 0
  for strip, offset in parsed.offsets {
    let end = offset + parsed.counts[strip]
    if meta.little_endian {
      for i = offset; i < end; i = i + 2 {
        samples[dest] = (data[i].to_int() | (data[i + 1].to_int() << 8)).to_uint16()
        dest += 1
      }
    } else {
      for i = offset; i < end; i = i + 2 {
        samples[dest] = ((data[i].to_int() << 8) | data[i + 1].to_int()).to_uint16()
        dest += 1
      }
    }
  }
  { meta, samples, }
}

///|
/// Headerless little-endian uint16, in raster order, regardless of input endian.
pub fn RawImage::to_le_bytes(self : RawImage) -> Bytes {
  let out = @buffer.Buffer(capacity=self.samples.length() * 2)
  for sample in self.samples {
    out.write_uint16_le(sample)
  }
  out.to_bytes()
}
