// SPDX-License-Identifier: Apache-2.0

///|
/// A baseline JPEG encoder (ITU-T T.81) with restart markers between
/// independent strips. Workers can encode strips in parallel using the same
/// settings, then append them to the header in index order.
///
/// ```mbt check
/// test {
///   let writer = @edit.JpegWriter::new(800, 600, strip=128)
///   assert_eq(writer.strips(), 5)
/// }
/// ```
pub struct JpegWriter {
  width : Int32
  height : Int32
  quality : Int32
  /// Halve the color resolution in both directions.
  subsampled : Bool
  /// Rows of every strip except possibly the last. A multiple of 16.
  strip : Int32
  priv luma : FixedArray[Byte]
  priv chroma : FixedArray[Byte]
  priv luma_scale : FixedArray[Float]
  priv chroma_scale : FixedArray[Float]
}

///|
/// Coefficients in the order they are stored.
let zigzag : FixedArray[Int32] = [
  0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48,
  41, 34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15,
  23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62,
  63,
]

///|
/// Annex K, tables K.1 and K.2 in natural order.
let luma_base : FixedArray[Int32] = [
  16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24,
  40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62, 18, 22, 37, 56, 68, 109, 103, 77,
  24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95,
  98, 112, 100, 103, 99,
]

///|
let chroma_base : FixedArray[Int32] = [
  17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99,
  99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
  99, 99, 99, 99,
]

///|
/// Annex K, tables K.3 to K.6: number of codes per length, then the symbols.
let dc_luma_lengths : Bytes = b"\x00\x01\x05\x01\x01\x01\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00"

///|
let dc_chroma_lengths : Bytes = b"\x00\x03\x01\x01\x01\x01\x01\x01\x01\x01\x01\x00\x00\x00\x00\x00"

///|
let dc_symbols : Bytes = b"\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b"

///|
let ac_luma_lengths : Bytes = b"\x00\x02\x01\x03\x03\x02\x04\x03\x05\x05\x04\x04\x00\x00\x01\x7d"

///|
let ac_luma_symbols : Bytes = b"\x01\x02\x03\x00\x04\x11\x05\x12\x21\x31\x41\x06\x13\x51\x61\x07\x22\x71\x14\x32\x81\x91\xa1\x08\x23\x42\xb1\xc1\x15\x52\xd1\xf0\x24\x33\x62\x72\x82\x09\x0a\x16\x17\x18\x19\x1a\x25\x26\x27\x28\x29\x2a\x34\x35\x36\x37\x38\x39\x3a\x43\x44\x45\x46\x47\x48\x49\x4a\x53\x54\x55\x56\x57\x58\x59\x5a\x63\x64\x65\x66\x67\x68\x69\x6a\x73\x74\x75\x76\x77\x78\x79\x7a\x83\x84\x85\x86\x87\x88\x89\x8a\x92\x93\x94\x95\x96\x97\x98\x99\x9a\xa2\xa3\xa4\xa5\xa6\xa7\xa8\xa9\xaa\xb2\xb3\xb4\xb5\xb6\xb7\xb8\xb9\xba\xc2\xc3\xc4\xc5\xc6\xc7\xc8\xc9\xca\xd2\xd3\xd4\xd5\xd6\xd7\xd8\xd9\xda\xe1\xe2\xe3\xe4\xe5\xe6\xe7\xe8\xe9\xea\xf1\xf2\xf3\xf4\xf5\xf6\xf7\xf8\xf9\xfa"

///|
let ac_chroma_lengths : Bytes = b"\x00\x02\x01\x02\x04\x04\x03\x04\x07\x05\x04\x04\x00\x01\x02\x77"

///|
let ac_chroma_symbols : Bytes = b"\x00\x01\x02\x03\x11\x04\x05\x21\x31\x06\x12\x41\x51\x07\x61\x71\x13\x22\x32\x81\x08\x14\x42\x91\xa1\xb1\xc1\x09\x23\x33\x52\xf0\x15\x62\x72\xd1\x0a\x16\x24\x34\xe1\x25\xf1\x17\x18\x19\x1a\x26\x27\x28\x29\x2a\x35\x36\x37\x38\x39\x3a\x43\x44\x45\x46\x47\x48\x49\x4a\x53\x54\x55\x56\x57\x58\x59\x5a\x63\x64\x65\x66\x67\x68\x69\x6a\x73\x74\x75\x76\x77\x78\x79\x7a\x82\x83\x84\x85\x86\x87\x88\x89\x8a\x92\x93\x94\x95\x96\x97\x98\x99\x9a\xa2\xa3\xa4\xa5\xa6\xa7\xa8\xa9\xaa\xb2\xb3\xb4\xb5\xb6\xb7\xb8\xb9\xba\xc2\xc3\xc4\xc5\xc6\xc7\xc8\xc9\xca\xd2\xd3\xd4\xd5\xd6\xd7\xd8\xd9\xda\xe2\xe3\xe4\xe5\xe6\xe7\xe8\xe9\xea\xf2\xf3\xf4\xf5\xf6\xf7\xf8\xf9\xfa"

///|
/// Code and length of every symbol, packed as code · 32 + length.
fn huffman_codes(lengths : Bytes, symbols : Bytes) -> FixedArray[Int32] {
  let codes = FixedArray::make(256, 0)
  let mut code = 0
  let mut k = 0
  for i in 0..<16 {
    for _ in 0..<lengths[i].to_int() {
      codes[symbols[k].to_int()] = (code << 5) | (i + 1)
      code += 1
      k += 1
    }
    code = code << 1
  }
  codes
}

///|
let dc_luma_codes : FixedArray[Int32] = huffman_codes(
  dc_luma_lengths, dc_symbols,
)

///|
let dc_chroma_codes : FixedArray[Int32] = huffman_codes(
  dc_chroma_lengths, dc_symbols,
)

///|
let ac_luma_codes : FixedArray[Int32] = huffman_codes(
  ac_luma_lengths, ac_luma_symbols,
)

///|
let ac_chroma_codes : FixedArray[Int32] = huffman_codes(
  ac_chroma_lengths, ac_chroma_symbols,
)

///|
/// Create a writer with libjpeg quality clamped to 1–100 and full color
/// resolution unless `subsampled=true` selects 4:2:0. Aborts if either
/// dimension is outside 1–65,535 pixels or `strip` is not a positive multiple
/// of 16 rows.
///
/// ```mbt check
/// test {
///   let writer = @edit.JpegWriter::new(800, 600, quality=85, subsampled=true)
///   assert_eq(writer.quality, 85)
///   assert_true(writer.subsampled)
/// }
/// ```
pub fn JpegWriter::new(
  width : Int32,
  height : Int32,
  quality~ : Int32 = 92,
  subsampled~ : Bool = false,
  strip~ : Int32 = 256,
) -> JpegWriter {
  guard width > 0 && height > 0 && width <= 65535 && height <= 65535 else {
    abort("a JPEG file holds 1 to 65535 pixels per side")
  }
  guard strip > 0 && strip % 16 == 0 else {
    abort("a strip needs a multiple of 16 rows")
  }
  let side = if subsampled { 16 } else { 8 }
  let across = (width + side - 1) / side
  let max_rows = 65535 / across * side / 16 * 16
  let strip = strip.min(max_rows)
  let quality = quality.clamp(min=1, max=100)
  let factor = if quality < 50 { 5000 / quality } else { 200 - quality * 2 }
  fn table(base : FixedArray[Int32]) -> FixedArray[Byte] {
    base.map(v => ((v * factor + 50) / 100).clamp(min=1, max=255).to_byte())
  }

  // The fast transform below leaves each frequency scaled by a known factor.
  let scale = FixedArray::makei(8, i => {
    if i == 0 {
      1.0
    } else {
      @math.cos(i.to_double() * @math.PI / 16.0) * 2.0.sqrt()
    }
  })
  fn reciprocal(table : FixedArray[Byte]) -> FixedArray[Float] {
    FixedArray::makei(64, i => {
      Float::from_double(
        1.0 /
        (table[i].to_int().to_double() * scale[i / 8] * scale[i % 8] * 8.0),
      )
    })
  }

  let luma = table(luma_base)
  let chroma = table(chroma_base)
  {
    width,
    height,
    quality,
    subsampled,
    strip,
    luma,
    chroma,
    luma_scale: reciprocal(luma),
    chroma_scale: reciprocal(chroma),
  }
}

///|
/// Growing output with a bit accumulator.
priv struct BitSink {
  mut data : FixedArray[Byte]
  mut length : Int32
  mut bits : UInt32
  mut count : Int32
}

///|
fn BitSink::new(size : Int32) -> BitSink {
  { data: FixedArray::make(size.max(64), 0), length: 0, bits: 0, count: 0, }
}

///|
fn BitSink::byte(self : BitSink, value : Int32) -> Unit {
  if self.length == self.data.length() {
    let larger : FixedArray[Byte] = FixedArray::make(self.length * 2, 0)
    self.data.blit_to(larger, len=self.length)
    self.data = larger
  }
  self.data[self.length] = value.to_byte()
  self.length += 1
}

///|
fn BitSink::word(self : BitSink, value : Int32) -> Unit {
  self.byte(value >> 8)
  self.byte(value & 255)
}

///|
fn BitSink::bytes(self : BitSink, data : Bytes) -> Unit {
  for b in data {
    self.byte(b.to_int())
  }
}

///|
/// Append up to 25 bits. A byte 0xFF is followed by zero (B.1.1.5).
fn BitSink::put(self : BitSink, value : Int32, size : Int32) -> Unit {
  let bits = (self.bits << size) | value.reinterpret_as_uint()
  let mut count = self.count + size
  while count >= 8 {
    count -= 8
    let b = ((bits >> count) & 255).reinterpret_as_int()
    self.byte(b)
    if b == 255 {
      self.byte(0)
    }
  }
  // Only the low count bits will be read. Earlier bytes fall off the top.
  self.bits = bits
  self.count = count
}

///|
fn BitSink::finish(self : BitSink, marker? : Int32) -> Bytes {
  if self.count > 0 {
    // Pad with ones.
    let missing = 8 - self.count
    self.put((1 << missing) - 1, missing)
  }
  if marker is Some(code) {
    self.word(0xff00 | code)
  }
  Bytes::from_array(self.data[:self.length])
}

///|
/// Return all JPEG bytes before the first strip, using JFIF by default. Pass a
/// complete TIFF block from `Caption::exif` to include Exif metadata, which is
/// omitted if the block exceeds 65,000 bytes.
///
/// ```mbt check
/// test {
///   let header = @edit.JpegWriter::new(800, 600).header()
///   assert_true(header.has_prefix(b"\xff\xd8\xff\xe0"))
/// }
/// ```
pub fn JpegWriter::header(self : JpegWriter, exif~ : Bytes = b"") -> Bytes {
  let out = BitSink::new(1024 + exif.length())
  self.write_header(out, exif, 3, restart=true)
  out.finish()
}

///|
fn JpegWriter::write_header(
  self : JpegWriter,
  out : BitSink,
  exif : Bytes,
  components : Int32,
  restart~ : Bool,
) -> Unit {
  out.word(0xffd8)
  if exif.is_empty() {
    // JFIF 1.02, square pixels.
    out.bytes(b"\xff\xe0\x00\x10JFIF\x00\x01\x02\x00\x00\x01\x00\x01\x00\x00")
  } else if exif.length() <= 65000 {
    out.word(0xffe1)
    out.word(exif.length() + 8)
    out.bytes(b"Exif\x00\x00")
    out.bytes(exif)
  }
  for i, table in [self.luma, self.chroma] {
    if i == 1 && components == 1 {
      break
    }
    out.word(0xffdb)
    out.word(67)
    out.byte(i)
    for k in 0..<64 {
      out.byte(table[zigzag[k]].to_int())
    }
  }
  out.word(0xffc0)
  out.word(8 + 3 * components)
  out.byte(8)
  out.word(self.height)
  out.word(self.width)
  out.byte(components)
  for c in 0..<components {
    out.byte(c + 1)
    out.byte(if c == 0 && self.subsampled { 0x22 } else { 0x11 })
    out.byte(if c == 0 { 0 } else { 1 })
  }
  for
    table in [
      (0x00, dc_luma_lengths, dc_symbols),
      (0x10, ac_luma_lengths, ac_luma_symbols),
      (0x01, dc_chroma_lengths, dc_symbols),
      (0x11, ac_chroma_lengths, ac_chroma_symbols),
    ] {
    if table.0 == 1 && components == 1 {
      break
    }
    out.word(0xffc4)
    out.word(19 + table.2.length())
    out.byte(table.0)
    out.bytes(table.1)
    out.bytes(table.2)
  }
  if components == 1 {
    out.bytes(b"\xff\xda\x00\x08\x01\x01\x00\x00\x3f\x00")
    return
  }
  if restart {
    let side = if self.subsampled { 16 } else { 8 }
    out.word(0xffdd)
    out.word(4)
    out.word((self.width + side - 1) / side * (self.strip / side))
  }
  out.word(0xffda)
  out.bytes(b"\x00\x0c\x03\x01\x00\x02\x11\x03\x11\x00\x3f\x00")
}

///|
/// Encode one 8-bit plane without a transfer curve. Supply exactly width
/// × height samples in row order. Set `rgb=true` to store the same gray
/// samples in a three-component JPEG with neutral chroma.
pub fn jpeg_gray(
  width : Int32,
  height : Int32,
  pixels : BytesView,
  quality~ : Int32 = 90,
  rgb~ : Bool = false,
) -> Bytes {
  let writer = JpegWriter::new(width, height, quality~)
  guard width <= 0x7fffffff / height && pixels.length() == width * height else {
    abort("a grayscale JPEG needs one byte per pixel")
  }
  let out = BitSink::new(512 + pixels.length() / 8)
  writer.write_header(out, b"", if rgb { 3 } else { 1 }, restart=false)
  let block = FixedArray::make(64, 0.0F)
  let mut last = 0
  for y = 0; y < height; y = y + 8 {
    for x = 0; x < width; x = x + 8 {
      for v in 0..<8 {
        let offset = (y + v).min(height - 1) * width
        for u in 0..<8 {
          let sample = pixels[offset + (x + u).min(width - 1)]
          block[v * 8 + u] = Float::from_int(sample.to_int() - 128)
        }
      }
      last = put_block(
        out,
        block,
        writer.luma_scale,
        last,
        dc_luma_codes,
        ac_luma_codes,
      )
      if rgb {
        // Both chroma blocks are constant 128. After centering, their
        // only symbols are a zero DC difference and an end of block.
        for _ in 0..<2 {
          out.coefficient(dc_chroma_codes[0], 0, 0)
          out.coefficient(ac_chroma_codes[0], 0, 0)
        }
      }
    }
  }
  out.finish(marker=0xd9)
}

///|
/// Read a packed sRGB strip, for instance from an 8-bit developed image.
pub fn Raster::from_rgb8(
  width : Int32,
  height : Int32,
  pixels : BytesView,
) -> Raster {
  guard width > 0 &&
    height > 0 &&
    width <= 0x7fffffff / 3 / height &&
    pixels.length() == width * height * 3 else {
    abort("a packed sRGB raster needs three bytes per pixel")
  }
  {
    width,
    height,
    margin: 0,
    data: FixedArray::makei(pixels.length(), i => {
      Float::from_int(pixels[i].to_int()) / 255.0F
    }),
  }
}

///|
/// Count the strips, including any shorter final strip. Read `writer.strip`
/// for the actual rows per strip, which can be reduced for wide images to fit
/// the 16-bit restart interval.
///
/// ```mbt check
/// test {
///   let writer = @edit.JpegWriter::new(640, 257, strip=256)
///   assert_eq(writer.strips(), 2)
/// }
/// ```
pub fn JpegWriter::strips(self : JpegWriter) -> Int32 {
  (self.height + self.strip - 1) / self.strip
}

///|
/// Encode zero-based strip `index` from a raster containing the full strip at
/// pixel position `(x, y)`. The result includes a restart marker or, for the
/// last strip, the end-of-image marker.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(1, 1, [0.0, 0.0, 0.0])
///   let photo = @edit.Photo::new(1, 1)
///   let maps = @edit.Analysis::new(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 1, 1)
///   let raster = renderer.render(@edit.Edits::new())
///   let writer = @edit.JpegWriter::new(1, 1)
///   let strip = writer.encode(raster, 0)
///   assert_true(strip.has_suffix(b"\xff\xd9"))
/// }
/// ```
pub fn JpegWriter::encode(
  self : JpegWriter,
  raster : Raster,
  index : Int32,
  x~ : Int32 = 0,
  y~ : Int32 = 0,
) -> Bytes {
  let strip = self.start_strip(index)
  strip.push(raster, x~, y~, rows=strip.remaining)
}

///|
/// One JPEG restart interval. The encoder keeps the bit accumulator and
/// DC predictors between bands, without retaining any raster pixels.
struct JpegStrip {
  writer : JpegWriter
  out : BitSink
  last : FixedArray[Int32]
  marker : Int32
  mut remaining : Int32
}

///|
/// Start encoding strip `index` in smaller bands. The concatenated output
/// is byte-for-byte identical to `encode` on the complete strip.
pub fn JpegWriter::start_strip(self : JpegWriter, index : Int32) -> JpegStrip {
  guard index >= 0 && index < self.strips() else { abort("invalid JPEG strip") }
  let rows = self.strip.min(self.height - index * self.strip)
  {
    writer: self,
    out: BitSink::new(self.width * rows / 3 + 64),
    last: [0, 0, 0],
    marker: if index + 1 < self.strips() {
      0xd0 + index % 8
    } else {
      0xd9
    },
    remaining: rows,
  }
}

///|
/// Append full-width rows in order, starting at `(x, y)` in `raster`.
/// Supply a positive multiple of 16 rows, except for the final band of
/// the image. Returns empty bytes until the complete strip is available.
/// Aborts if the band does not fit or ends within a JPEG MCU.
pub fn JpegStrip::push(
  strip : JpegStrip,
  raster : Raster,
  x~ : Int32 = 0,
  y~ : Int32 = 0,
  rows? : Int32,
) -> Bytes {
  let self = strip.writer
  let rows = rows.unwrap_or(raster.height - y)
  guard rows > 0 &&
    rows <= strip.remaining &&
    (rows == strip.remaining || rows % 16 == 0) &&
    x >= 0 &&
    x <= raster.width - self.width &&
    y >= 0 &&
    y <= raster.height - rows else {
    abort("invalid JPEG band")
  }
  let side = if self.subsampled { 16 } else { 8 }
  let across = (self.width + side - 1) / side
  let down = (rows + side - 1) / side
  let out = strip.out
  let last = strip.last
  // Convert one MCU at a time. In 4:4:4 the three planes are already
  // contiguous DCT blocks, so the transform can overwrite them directly.
  let planes = FixedArray::makei(3, _ => FixedArray::make(side * side, 0.0F))
  let block = FixedArray::make(64, 0.0F)
  for j in 0..<down {
    for i in 0..<across {
      load_mcu(
        raster,
        x + i * side,
        y + j * side,
        (self.width - i * side).min(side),
        rows - j * side,
        side,
        planes,
      )
      if self.subsampled {
        for k in 0..<4 {
          let at = k / 2 * 128 + k % 2 * 8
          for v in 0..<8 {
            planes[0].blit_to(
              block,
              len=8,
              src_offset=at + v * 16,
              dst_offset=v * 8,
            )
          }
          last[0] = put_block(
            out,
            block,
            self.luma_scale,
            last[0],
            dc_luma_codes,
            ac_luma_codes,
          )
        }
        for c in 1..<3 {
          let plane = planes[c]
          for v in 0..<8 {
            let at = v * 32
            for u in 0..<8 {
              let k = at + u * 2
              block[v * 8 + u] = 0.25F *
                (plane[k] + plane[k + 1] + plane[k + 16] + plane[k + 17])
            }
          }
          last[c] = put_block(
            out,
            block,
            self.chroma_scale,
            last[c],
            dc_chroma_codes,
            ac_chroma_codes,
          )
        }
      } else {
        for c in 0..<3 {
          last[c] = if c == 0 {
            put_block(
              out,
              planes[c],
              self.luma_scale,
              last[c],
              dc_luma_codes,
              ac_luma_codes,
            )
          } else {
            put_block(
              out,
              planes[c],
              self.chroma_scale,
              last[c],
              dc_chroma_codes,
              ac_chroma_codes,
            )
          }
        }
      }
    }
  }
  strip.remaining -= rows
  if strip.remaining == 0 {
    out.finish(marker=strip.marker)
  } else {
    b""
  }
}

///|
/// Convert to luma and color differences. Rows and columns past the end
/// repeat the border.
fn load_mcu(
  raster : Raster,
  x : Int32,
  y : Int32,
  width : Int32,
  rows : Int32,
  side : Int32,
  planes : FixedArray[FixedArray[Float]],
) -> Unit {
  let data = raster.data
  let luma = planes[0]
  let blue = planes[1]
  let red = planes[2]
  for v in 0..<side {
    let mut i = raster.index(x, y + v.min(rows - 1))
    let at = v * side
    for u in 0..<width {
      let r = data[i] * 255.0F
      let g = data[i + 1] * 255.0F
      let b = data[i + 2] * 255.0F
      let light = 0.299F * r + 0.587F * g + 0.114F * b
      luma[at + u] = light - 128.0F
      blue[at + u] = (b - light) * 0.5643341F
      red[at + u] = (r - light) * 0.7132668F
      i += 3
    }
    for u in width..<side {
      luma[at + u] = luma[at + width - 1]
      blue[at + u] = blue[at + width - 1]
      red[at + u] = red[at + width - 1]
    }
  }
}

///|
/// One dimension of the transform by Arai, Agui and Nakajima (1988).
fn transform(d : FixedArray[Float], at : Int32, step : Int32) -> Unit {
  let v0 = d[at]
  let v1 = d[at + step]
  let v2 = d[at + 2 * step]
  let v3 = d[at + 3 * step]
  let v4 = d[at + 4 * step]
  let v5 = d[at + 5 * step]
  let v6 = d[at + 6 * step]
  let v7 = d[at + 7 * step]
  let s0 = v0 + v7
  let s7 = v0 - v7
  let s1 = v1 + v6
  let s6 = v1 - v6
  let s2 = v2 + v5
  let s5 = v2 - v5
  let s3 = v3 + v4
  let s4 = v3 - v4
  let e0 = s0 + s3
  let e3 = s0 - s3
  let e1 = s1 + s2
  let e2 = s1 - s2
  d[at] = e0 + e1
  d[at + 4 * step] = e0 - e1
  let z = (e2 + e3) * 0.70710677F
  d[at + 2 * step] = e3 + z
  d[at + 6 * step] = e3 - z
  let o0 = s4 + s5
  let o1 = s5 + s6
  let o2 = s6 + s7
  let z5 = (o0 - o2) * 0.38268343F
  let z2 = 0.5411961F * o0 + z5
  let z4 = 1.306563F * o2 + z5
  let z3 = o1 * 0.70710677F
  let a = s7 + z3
  let b = s7 - z3
  d[at + 5 * step] = b + z2
  d[at + 3 * step] = b - z2
  d[at + step] = a + z4
  d[at + 7 * step] = a - z4
}

///|
/// The Huffman prefix and the signed amplitude fit the same accumulator
/// except for a 16-bit prefix followed by ten amplitude bits.
fn BitSink::coefficient(
  self : BitSink,
  code : Int32,
  value : Int32,
  size : Int32,
) -> Unit {
  let data = if value < 0 { value + (1 << size) - 1 } else { value }
  let prefix = code >> 5
  let length = code & 31
  if length + size > 25 {
    self.put(prefix, length)
    self.put(data, size)
  } else {
    self.put((prefix << size) | data, length + size)
  }
}

///|
/// Transform, quantize and code one block. Returns its DC value.
fn put_block(
  out : BitSink,
  d : FixedArray[Float],
  scale : FixedArray[Float],
  last : Int32,
  dc : FixedArray[Int32],
  ac : FixedArray[Int32],
) -> Int32 {
  for i in 0..<8 {
    transform(d, i * 8, 1)
  }
  for i in 0..<8 {
    transform(d, i, 8)
  }
  let v = d[0] * scale[0]
  let first = (if v < 0.0F { v - 0.5F } else { v + 0.5F }).to_int()
  let change = first - last
  let size = 32 - change.abs().clz()
  out.coefficient(dc[size], change, size)
  let mut run = 0
  for k in 1..<64 {
    let i = zigzag[k]
    let value = d[i] * scale[i]
    let magnitude = (value.abs() + 0.5F).to_int()
    if magnitude == 0 {
      run += 1
      continue
    }
    while run > 15 {
      out.put(ac[0xf0] >> 5, ac[0xf0] & 31)
      run -= 16
    }
    // Baseline coefficients have at most ten bits.
    let magnitude = magnitude.min(1023)
    let v = if value < 0.0F { -magnitude } else { magnitude }
    let size = 32 - magnitude.clz()
    let code = ac[(run << 4) | size]
    out.coefficient(code, v, size)
    run = 0
  }
  if run > 0 {
    out.put(ac[0] >> 5, ac[0] & 31)
  }
  first
}
