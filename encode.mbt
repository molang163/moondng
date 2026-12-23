// SPDX-License-Identifier: Apache-2.0

///|
/// Encode RGB as binary PPM (P6), using big-endian channels at 16 bits.
/// PPM omits alpha. Select a solid background when developing to flatten.
pub fn Image::ppm(self : Image) -> Bytes {
  let maxval = if self.bits == 8 { 255 } else { 65535 }
  let out = @buffer.Buffer(capacity=self.pixels.length() + 32)
  out.write_string_utf8("P6\n\{self.width} \{self.height}\n\{maxval}\n")
  out.write_bytesview(self.pixels)
  out.to_bytes()
}

///|
// Reflected CRC-32 for the PNG chunk type and payload (PNG section 5.5).
let png_crc_table : FixedArray[UInt32] = FixedArray::makei(256, n => {
  let mut c = n.reinterpret_as_uint()
  for _ in 0..<8 {
    c = if (c & 1U) == 0U { c >> 1 } else { (c >> 1) ^ 0xedb88320U }
  }
  c
})

///|
fn png_crc(crc : UInt32, data : Bytes) -> UInt32 {
  let mut c = crc
  for v in data {
    c = (c >> 8) ^
      png_crc_table[((c ^ v.to_uint()) & 255U).reinterpret_as_int()]
  }
  c
}

///|
fn png_chunk(out : @buffer.Buffer, tag : Bytes, data : Bytes) -> Unit {
  out.write_int_be(data.length())
  out.write_bytesview(tag)
  out.write_bytesview(data)
  let crc = png_crc(png_crc(0xffffffffU, tag), data)
  out.write_uint_be(crc ^ 0xffffffffU)
}

///|
/// Encode a non-interlaced, truecolor PNG using the MoonBit core zlib encoder.
/// For diagnostic stages, omit the sRGB color space declaration.
pub fn Image::png(self : Image) -> Bytes {
  let stride = if self.bits == 8 { 3 } else { 6 }
  let row_size = self.width * stride
  let capacity = (row_size + 1) * self.height +
    (match self.alpha {
      Some(a) => a.length()
      None => 0
    })
  let scanlines = @buffer.Buffer(capacity~)
  for y in 0..<self.height {
    // PNG Sub works on bytes, including both bytes of each 16-bit channel.
    let start = y * row_size
    scanlines.write_byte(1)
    if self.alpha is Some(alpha) {
      // Interleave straight alpha while filtering, without an RGBA copy.
      let size = self.bits / 8
      scanlines.write_bytesview(self.pixels[start:start + stride])
      scanlines.write_bytesview(alpha[start / 3:start / 3 + size])
      for x in 1..<self.width {
        let p = start + x * stride
        for i in p..<(p + stride) {
          scanlines.write_byte(
            (self.pixels[i].to_int() - self.pixels[i - stride].to_int()).to_byte(),
          )
        }
        for i in (p / 3)..<(p / 3 + size) {
          scanlines.write_byte(
            (alpha[i].to_int() - alpha[i - size].to_int()).to_byte(),
          )
        }
      }
      continue
    }
    scanlines.write_bytesview(self.pixels[start:start + stride])
    for i in (start + stride)..<(start + row_size) {
      scanlines.write_byte(
        (self.pixels[i].to_int() - self.pixels[i - stride].to_int()).to_byte(),
      )
    }
  }
  let compressed = @zlib.compress(
    scanlines.to_bytes(),
    strategy=Standard(level=1),
  )
  let out = @buffer.Buffer(capacity=compressed.length() + 128)
  out.write_bytesview(b"\x89PNG\r\n\x1a\n")
  let header = @buffer.Buffer(capacity=13)
  header.write_int_be(self.width)
  header.write_int_be(self.height)
  header.write_byte(self.bits.to_byte())
  header.write_byte(if self.alpha is Some(_) { 6 } else { 2 })
  header.write_bytesview(b"\x00\x00\x00")
  png_chunk(out, b"IHDR", header.to_bytes())
  if self.tone == Linear {
    png_chunk(out, b"gAMA", b"\x00\x01\x86\xa0")
  } else if self.stage == SRGB {
    png_chunk(out, b"sRGB", b"\x00")
  }
  png_chunk(out, b"IDAT", compressed)
  png_chunk(out, b"IEND", b"")
  out.to_bytes()
}

///|
/// Encode a Portable Float Map with scale 1. PFM stores the bottom row
/// first. A negative scale declares little-endian components.
pub fn FloatImage::pfm(self : FloatImage) -> Bytes {
  let out = @buffer.Buffer(capacity=self.pixels.length() + 40)
  out.write_string_utf8("PF\n\{self.width} \{self.height}\n-1.0\n")
  let stride = self.width * 12
  for y = self.height - 1; y >= 0; y = y - 1 {
    out.write_bytesview(self.pixels[y * stride:(y + 1) * stride])
  }
  out.to_bytes()
}
