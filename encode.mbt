// SPDX-License-Identifier: Apache-2.0

///|
/// Return the binary PPM header. Write it followed by `pixels` to stream
/// the image without allocating another full-size buffer.
pub fn Image::ppm_header(self : Image) -> Bytes {
  let maxval = if self.bits == 8 { 255 } else { 65535 }
  @utf8.encode("P6\n\{self.width} \{self.height}\n\{maxval}\n")
}

///|
/// Encode RGB as binary PPM (P6), using big-endian channels at 16 bits.
/// PPM omits alpha. Select a solid background when developing to flatten.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let ppm = raw.develop(bits=16).ppm()
///   assert_true(ppm.has_prefix(b"P6\n4 4\n65535\n"))
/// }
/// ```
pub fn Image::ppm(self : Image) -> Bytes {
  self.ppm_header() + self.pixels
}

///|
/// Encode a non-interlaced, truecolor PNG using the MoonBit core zlib encoder.
/// For diagnostic stages, omit the sRGB color space declaration.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let png = raw.develop().png()
///   assert_true(png.has_prefix(b"\x89PNG\r\n\x1a\n"))
/// }
/// ```
pub fn Image::png(self : Image) -> Bytes {
  @png.encode(
    self.width,
    self.height,
    self.bits,
    self.pixels,
    self.alpha,
    linear=self.tone == Linear,
    srgb=self.stage == SRGB,
  )
}

///|
/// Encode a Portable Float Map with scale 1. PFM stores the bottom row
/// first. A negative scale declares little-endian components.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let pfm = raw.develop_float().pfm()
///   assert_true(pfm.has_prefix(b"PF\n4 4\n-1.0\n"))
/// }
/// ```
pub fn FloatImage::pfm(self : FloatImage) -> Bytes {
  let out = @buffer.Buffer(capacity=self.pixels.length() + 40)
  out.write_string_utf8("PF\n\{self.width} \{self.height}\n-1.0\n")
  let stride = self.width * 12
  for y = self.height - 1; y >= 0; y = y - 1 {
    out.write_bytesview(self.pixels[y * stride:(y + 1) * stride])
  }
  out.to_bytes()
}
