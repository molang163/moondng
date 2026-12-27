// SPDX-License-Identifier: Apache-2.0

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
/// Filter a whole number of rows. The Sub filter restarts at every row,
/// so separate strips have the same scanlines as a single RGB raster.
fn filter_rows(
  width : Int32,
  bits : Int32,
  pixels : Bytes,
  alpha : Bytes?,
) -> Bytes {
  let height = pixels.length() / (width * 3 * (bits / 8))
  let stride = if bits == 8 { 3 } else { 6 }
  let row_size = width * stride
  let capacity = (row_size + 1) * height +
    (match alpha {
      Some(a) => a.length()
      None => 0
    })
  let scanlines = @buffer.Buffer(capacity~)
  for y in 0..<height {
    // PNG Sub works on bytes, including both bytes of each 16-bit channel.
    let start = y * row_size
    scanlines.write_byte(1)
    if alpha is Some(alpha) {
      // Interleave straight alpha while filtering, without an RGBA copy.
      let size = bits / 8
      scanlines.write_bytesview(pixels[start:start + stride])
      scanlines.write_bytesview(alpha[start / 3:start / 3 + size])
      for x in 1..<width {
        let p = start + x * stride
        for i in p..<(p + stride) {
          scanlines.write_byte(
            (pixels[i].to_int() - pixels[i - stride].to_int()).to_byte(),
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
    scanlines.write_bytesview(pixels[start:start + stride])
    for i in (start + stride)..<(start + row_size) {
      scanlines.write_byte(
        (pixels[i].to_int() - pixels[i - stride].to_int()).to_byte(),
      )
    }
  }
  scanlines.to_bytes()
}

///|
fn header(
  out : @buffer.Buffer,
  width : Int32,
  height : Int32,
  bits : Int32,
  alpha : Bool,
  linear : Bool,
  srgb : Bool,
) -> Unit {
  out.write_bytesview(b"\x89PNG\r\n\x1a\n")
  let header = @buffer.Buffer(capacity=13)
  header.write_int_be(width)
  header.write_int_be(height)
  header.write_byte(bits.to_byte())
  header.write_byte(if alpha { 6 } else { 2 })
  header.write_bytesview(b"\x00\x00\x00")
  png_chunk(out, b"IHDR", header.to_bytes())
  if linear {
    png_chunk(out, b"gAMA", b"\x00\x01\x86\xa0")
  } else if srgb {
    png_chunk(out, b"sRGB", b"\x00")
  }
}

///|
/// The library and CLI produce a single IDAT chunk.
pub fn encode(
  width : Int32,
  height : Int32,
  bits : Int32,
  pixels : Bytes,
  alpha : Bytes?,
  linear~ : Bool,
  srgb~ : Bool,
) -> Bytes {
  let compressed = @zlib.compress(
    filter_rows(width, bits, pixels, alpha),
    strategy=Standard(level=1),
  )
  let out = @buffer.Buffer(capacity=compressed.length() + 128)
  header(out, width, height, bits, alpha is Some(_), linear, srgb)
  png_chunk(out, b"IDAT", compressed)
  png_chunk(out, b"IEND", b"")
  out.to_bytes()
}

///|
/// The studio supplies sRGB pixels a few rows at a time. One continuous
/// zlib stream spans every IDAT, independent of the rendering strip size.
struct Writer {
  width : Int32
  height : Int32
  bits : Int32
  encoder : @zlib.Encoder
  output : FixedArray[Byte]
  mut y : Int32
}

///|
pub fn Writer::new(width : Int32, height : Int32, bits : Int32) -> Writer {
  {
    width,
    height,
    bits,
    encoder: @zlib.Encoder(level=1),
    output: FixedArray::make(65536, 0),
    y: 0,
  }
}

///|
/// Return the next part of a PNG, including the header for the first strip
/// and IEND for the last. A short strip may produce no bytes yet.
pub fn Writer::push(self : Writer, pixels : Bytes) -> Bytes {
  let { width, height, bits, .. } = self
  let out = @buffer.Buffer()
  if self.y == 0 {
    header(out, width, height, bits, false, false, true)
  }
  let lines = filter_rows(width, bits, pixels, None)
  self.y += pixels.length() / (width * 3 * (bits / 8))
  let last = self.y == height
  let compressed = @buffer.Buffer()
  for pos = 0 {
    let result = self.encoder.step(
      lines[pos:],
      self.output.mut_view(),
      action=if last { Finish } else { Continue },
    )
    compressed.write_bytesview(
      self.output.unsafe_reinterpret_as_bytes()[:result.produced],
    )
    match result.status {
      Done => break
      NeedMoreInput if pos + result.consumed == lines.length() => break
      NeedMoreInput | NeedMoreOutput => continue pos + result.consumed
    }
  }
  if !compressed.is_empty() {
    png_chunk(out, b"IDAT", compressed.to_bytes())
  }
  if last {
    png_chunk(out, b"IEND", b"")
  }
  out.to_bytes()
}
