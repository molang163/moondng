// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Compression 34892, sequential Huffman JPEG (T.81 B, E, F). Each
// component has its own raster. Allocate it only after checking the
// frame, tables and first scan against the enclosing TIFF block.
priv struct DctFrame {
  reader : JpegReader
  preview : Bool
  width : Int32
  height : Int32
  ac : FixedArray[JpegHuffman?]
  quant : FixedArray[FixedArray[Int32]?]
  planes : Array[DctPlane]
  mut extended : Bool
  mut max_h : Int32
  mut max_v : Int32
  mut adobe : Int32
  mut jfif : Bool
}

///|
priv struct DctPlane {
  h : Int32
  v : Int32
  table : Int32
  width : Int32
  height : Int32
  mut pixels : FixedArray[Byte]
}

///|
priv struct DctPart {
  plane : DctPlane
  dc : JpegHuffman
  ac : JpegHuffman
  quant : FixedArray[Int32]
  mut prediction : Int32
}

///|
fn DctFrame::open(
  data : Bytes,
  offset : Int32,
  count : Int32,
  width : Int32,
  height : Int32,
  planes~ : Int32 = 3,
  sector? : Int32,
  preview~ : Bool = false,
  shared? : JpegTables,
) -> (DctFrame, Array[DctPart]) raise DngError {
  let frame : DctFrame = {
    preview,
    reader: JpegReader::open(
      data,
      offset,
      count,
      width,
      height,
      8,
      planes~,
      sector?,
      preview~,
      shared?,
    ),
    width,
    height,
    ac: if shared is Some(t) {
      t.ac.copy()
    } else {
      FixedArray::make(4, None)
    },
    quant: if shared is Some(t) {
      t.quant.copy()
    } else {
      FixedArray::make(4, None)
    },
    planes: [],
    extended: false,
    max_h: 0,
    max_v: 0,
    adobe: -1,
    jfif: false,
  }
  let scan = frame.scan()
  // Each block needs at least a DC category and an AC symbol. Check
  // all components before allocating even for separate scans.
  let mut blocks = 0
  for p in frame.planes {
    blocks += (p.width + 7) / 8 * ((p.height + 7) / 8)
  }
  guard (blocks + 3) / 4 <= frame.reader.data.length() - frame.reader.pos - 2 else {
    raise Invalid("truncated JPEG DCT scan")
  }
  (frame, scan)
}

///|
fn DctFrame::header(
  self : DctFrame,
  p : BytesView,
  extended : Bool,
) -> Unit raise DngError {
  let n = self.reader.samples / (self.width * self.height)
  guard self.planes.is_empty() && p.length() == 6 + 3 * n && p[5].to_int() == n else {
    raise Invalid("JPEG components do not match TIFF block")
  }
  guard p[0] == 8 else { raise Unsupported("expected 8-bit lossy JPEG") }
  let height = (p[1].to_int() << 8) | p[2].to_int()
  let width = (p[3].to_int() << 8) | p[4].to_int()
  guard width == self.width && height == self.height else {
    raise Invalid("lossy JPEG dimensions do not match strip or tile")
  }
  guard !self.preview || !extended else {
    raise Invalid(
      "8-bit grayscale and YCbCr JPEG previews require baseline SOF0",
    )
  }
  self.extended = extended
  for i in 0..<n {
    let at = 6 + 3 * i
    let id = p[at].to_int()
    guard !self.reader.ids.contains(id) else {
      raise Invalid("duplicate JPEG component")
    }
    self.reader.ids.push(id)
    let h = p[at + 1].to_int() >> 4
    let v = p[at + 1].to_int() & 15
    guard h >= 1 && h <= 4 && v >= 1 && v <= 4 && p[at + 2] <= 3 else {
      raise Invalid("invalid JPEG sampling or quantizer selector")
    }
    self.max_h = self.max_h.max(h)
    self.max_v = self.max_v.max(v)
  }
  for i in 0..<n {
    let at = 6 + 3 * i
    let h = p[at + 1].to_int() >> 4
    let v = p[at + 1].to_int() & 15
    guard self.max_h % h == 0 && self.max_v % v == 0 else {
      raise Unsupported("fractional JPEG component sampling")
    }
    self.planes.push({
      h,
      v,
      table: p[at + 2].to_int(),
      width: (width * h + self.max_h - 1) / self.max_h,
      height: (height * v + self.max_v - 1) / self.max_v,
      pixels: FixedArray::make(0, 0),
    })
  }
}

///|
fn JpegReader::quantizers(
  self : JpegReader,
  p : BytesView,
  quant : FixedArray[FixedArray[Int32]?],
) -> Unit raise DngError {
  guard !p.is_empty() else { raise Invalid("empty JPEG DQT") }
  let mut i = 0
  while i < p.length() {
    let selector = p[i].to_int()
    i += 1
    // T.81 B.2.4.1: Pq must be zero for all 8-bit frames, even SOF1.
    guard selector < 4 && p.length() - i >= 64 else {
      raise Invalid("invalid 8-bit JPEG quantization table")
    }
    // Both coefficients and quantizers arrive in zigzag order.
    let q = FixedArray::make(64, 0)
    for k in 0..<64 {
      let value = p[i].to_int()
      guard value > 0 else { raise Invalid("zero JPEG quantizer") }
      q[k] = value
      i += 1
    }
    if self.shared is Some(t) && t.quant[selector] is Some(_) {
      raise Invalid("JPEG block redefines a shared quantization table")
    }
    quant[selector] = Some(q)
  }
}

///|
fn DctFrame::scan(self : DctFrame) -> Array[DctPart] raise DngError {
  let jpeg = self.reader
  while true {
    let marker = jpeg.marker(allow_zero=self.preview)
    match marker {
      0xc0 | 0xc1 => self.header(jpeg.segment(), marker == 0xc1)
      0xc4 => jpeg.huffman(jpeg.segment(), ac=self.ac)
      0xdb => jpeg.quantizers(jpeg.segment(), self.quant)
      0xdd => jpeg.interval()
      0xda => break
      0xe0 => if jpeg.segment().has_prefix(b"JFIF\x00") { self.jfif = true }
      0xee => {
        let p = jpeg.segment()
        if !self.preview && p.has_prefix(b"Adobe") {
          guard p.length() >= 12 && p[11] <= 1 else {
            raise Invalid("invalid three-component Adobe JPEG transform")
          }
          let transform = p[11].to_int()
          guard self.adobe < 0 || self.adobe == transform else {
            raise Invalid("conflicting Adobe JPEG transforms")
          }
          self.adobe = transform
        }
      }
      0xe1..<=0xed | 0xef | 0xfe => ignore(jpeg.segment())
      0xc0..<=0xcf =>
        raise Unsupported(
          "expected sequential Huffman JPEG (SOF0 or 8-bit SOF1)",
        )
      _ => raise Invalid("unexpected marker before JPEG DCT scan")
    }
  }
  let p = jpeg.segment()
  guard !self.planes.is_empty() && !p.is_empty() else {
    raise Invalid("missing JPEG frame or scan header")
  }
  let n = p[0].to_int()
  guard n > 0 &&
    n <= self.planes.length() &&
    p.length() == 4 + 2 * n &&
    p[1 + 2 * n:] == b"\x00\x3f\x00" else {
    raise Invalid("invalid sequential JPEG scan")
  }
  let parts = []
  let mut prev = -1
  let mut units = 0
  for i in 0..<n {
    let id = p[1 + 2 * i].to_int()
    guard jpeg.ids.search(id) is Some(index) &&
      index > prev &&
      (jpeg.scanned & (1 << index)) == 0 else {
      raise Invalid("invalid JPEG scan component or order")
    }
    prev = index
    jpeg.scanned = jpeg.scanned | (1 << index)
    let plane = self.planes[index]
    let selector = p[2 + 2 * i].to_int()
    let d = selector >> 4
    let a = selector & 15
    let limit = if self.extended { 4 } else { 2 }
    guard d < limit &&
      a < limit &&
      jpeg.tables[d] is Some(dc) &&
      self.ac[a] is Some(ac) &&
      self.quant[plane.table] is Some(quant) else {
      raise Invalid("invalid or missing JPEG DCT table")
    }
    units += plane.h * plane.v
    parts.push(DctPart::{ plane, dc, ac, quant, prediction: 0, })
  }
  guard n == 1 || units <= 10 else {
    raise Invalid("too many blocks per JPEG MCU")
  }
  parts
}

///|
// T.81 A.3.6, index of the raster coefficient at each zigzag position.
let jpeg_zigzag : FixedArray[Int32] = [
  0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48,
  41, 34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15,
  23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62,
  63,
]

///|
fn JpegReader::dct_symbol(
  self : JpegReader,
  table : JpegHuffman,
) -> Int32 raise DngError {
  self.prefetch()
  if self.remaining >= 8 {
    let entry = table.prefix[(self.cache >> (self.remaining - 8)) & 255]
    if entry != 0 {
      self.remaining -= entry & 31
      return entry >> 5
    }
  }
  self.category(table)
}

///|
// Decode one 8x8 data unit. Quantized coefficients of an 8-bit frame
// have 11-bit signed precision (T.81 F.1.1.4), including the DC predictor.
fn DctPart::block(
  self : DctPart,
  jpeg : JpegReader,
  x : Int32,
  y : Int32,
  coefficients : FixedArray[Double],
  temp : FixedArray[Double],
) -> Unit raise DngError {
  let n = jpeg.dct_symbol(self.dc)
  let dc = self.prediction + jpeg_extend(jpeg.bits(n), n)
  guard dc >= -1024 && dc <= 1023 else {
    raise Invalid("JPEG DC coefficient exceeds 11 bits")
  }
  self.prediction = dc
  let level = dc * self.quant[0]
  let mut k = 1
  while k < 64 {
    let symbol = jpeg.dct_symbol(self.ac)
    if symbol == 0 {
      break
    }
    if k == 1 {
      coefficients.fill(0.0)
    }
    if symbol == 0xf0 {
      k += 16
      guard k <= 64 else { raise Invalid("JPEG zero run past block") }
    } else {
      k += symbol >> 4
      guard k < 64 else { raise Invalid("JPEG AC run past block") }
      let size = symbol & 15
      let value = jpeg_extend(jpeg.bits(size), size)
      coefficients[jpeg_zigzag[k]] = (value * self.quant[k]).to_double()
      k += 1
    }
  }
  // Entropy and prediction include dummy units on the right and bottom.
  let p = self.plane
  if x >= p.width || y >= p.height {
    return
  }
  let w = (p.width - x).min(8)
  let h = (p.height - y).min(8)
  if k == 1 {
    let value = (((level + 4) >> 3) + 128).clamp(min=0, max=255).to_byte()
    for v in 0..<h {
      let at = (y + v) * p.width + x
      for u in 0..<w {
        p.pixels[at + u] = value
      }
    }
    return
  }
  coefficients[0] = level.to_double()
  idct_pass(coefficients, temp, false)
  idct_pass(temp, coefficients, true)
  for v in 0..<h {
    let at = (y + v) * p.width + x
    for u in 0..<w {
      p.pixels[at + u] = (coefficients[8 * v + u].to_int() + 128)
        .clamp(min=0, max=255)
        .to_byte()
    }
  }
}

///|
fn DctFrame::decode_scan(
  self : DctFrame,
  scan : Array[DctPart],
) -> Unit raise DngError {
  let jpeg = self.reader
  let interleaved = scan.length() > 1
  // In a single-component scan an MCU is always one data unit, even
  // for components with a nominal sampling factor greater than one.
  let (cols, rows) = if interleaved {
    (
      1 + (self.width - 1) / (8 * self.max_h),
      1 + (self.height - 1) / (8 * self.max_v),
    )
  } else {
    let plane = scan[0].plane
    ((plane.width + 7) / 8, (plane.height + 7) / 8)
  }
  let coefficients = FixedArray::make(64, 0.0)
  let temp = FixedArray::make(64, 0.0)
  let mut rst = 0
  let mut left = jpeg.restart
  for my in 0..<rows {
    for mx in 0..<cols {
      if jpeg.restart > 0 && left == 0 {
        if self.preview {
          jpeg.skip_preview_fill()
        }
        guard jpeg.marker(allow_zero=self.preview) == 0xd0 + rst else {
          raise Invalid("missing or out-of-sequence JPEG restart")
        }
        rst = (rst + 1) & 7
        left = jpeg.restart
        for part in scan {
          part.prediction = 0
        }
      }
      for part in scan {
        let h = if interleaved { part.plane.h } else { 1 }
        let v = if interleaved { part.plane.v } else { 1 }
        for row in 0..<v {
          for col in 0..<h {
            part.block(
              jpeg,
              8 * (mx * h + col),
              8 * (my * v + row),
              coefficients,
              temp,
            )
          }
        }
      }
      left -= 1
    }
  }
  if self.preview {
    jpeg.skip_preview_fill()
    // Some previews emit a restart after the final complete interval
    // (#7023). Permit only the exact next RST and still require EOI.
    if jpeg.restart > 0 &&
      left == 0 &&
      jpeg.pos + 1 < jpeg.data.length() &&
      jpeg.data[jpeg.pos] == 0xff &&
      jpeg.data[jpeg.pos + 1].to_int() == 0xd0 + rst {
      ignore(jpeg.marker())
    }
  }
}

///|
// A preview encoder may append a stuffed fill byte after padding
// before the next marker. No resynchronization past arbitrary bytes.
fn JpegReader::skip_preview_fill(jpeg : JpegReader) -> Unit {
  if jpeg.data[jpeg.pos:].has_prefix(b"\xff\x00\xff") {
    jpeg.pos += 2
  }
}

///|
// Centered chroma reconstruction. For 2:1 ratios use a separable
// 3:1 filter with replicated edges and alternating half-step rounding.
fn DctPlane::sample(
  self : DctPlane,
  x : Int32,
  y : Int32,
  sx : Int32,
  sy : Int32,
  cosited : Bool,
) -> Int32 {
  let w = self.width
  if cosited && (sx > 1 || sy > 1) {
    return chroma_sample(
      x.to_double() / sx.to_double(),
      y.to_double() / sy.to_double(),
      w,
      self.height,
      i => self.pixels[i].to_int(),
    )
  }
  let u = x / sx
  let v = y / sy
  let center = self.pixels[v * w + u].to_int()
  let horizontal = sx == 2 && w > 2
  let vertical = sy == 2
  if sx > 2 || sy > 2 || (sx == 2 && !horizontal) || (!horizontal && !vertical) {
    return center
  }
  let ix = if x % 2 == 0 { (u - 1).max(0) } else { (u + 1).min(w - 1) }
  let iy = if y % 2 == 0 {
    (v - 1).max(0)
  } else {
    (v + 1).min(self.height - 1)
  }
  if !vertical {
    (3 * center + self.pixels[v * w + ix].to_int() + 1 + x % 2) >> 2
  } else if !horizontal {
    (3 * center + self.pixels[iy * w + u].to_int() + 1 + y % 2) >> 2
  } else {
    let a = 3 * center + self.pixels[iy * w + u].to_int()
    let b = 3 * self.pixels[v * w + ix].to_int() +
      self.pixels[iy * w + ix].to_int()
    (3 * a + b + 8 - x % 2) >> 4
  }
}

///|
fn DctFrame::interleave(self : DctFrame, cosited : Bool) -> Samples {
  let jpeg = self.reader
  // JFIF uses YCbCr. Adobe APP14 transform 0 and the literal R,G,B
  // channel labels can identify untransformed RGB instead.
  // For TIFF JPEG previews, keep YCbCr until all planes are assembled.
  // Neither APPn nor a component ID overrides PhotometricInterpretation.
  let direct = self.preview ||
    (
      !self.jfif &&
      (self.adobe == 0 || (self.adobe < 0 && jpeg.ids == [82, 71, 66]))
    )
  let a = self.planes[0]
  let b = self.planes[1]
  let c = self.planes[2]
  let full = a.width == self.width &&
    a.height == self.height &&
    b.width == self.width &&
    b.height == self.height &&
    c.width == self.width &&
    c.height == self.height
  let out = make_samples(jpeg.samples)
  for y in 0..<self.height {
    for x in 0..<self.width {
      let i = y * self.width + x
      let (l, u, v) = if full {
        (a.pixels[i].to_int(), b.pixels[i].to_int(), c.pixels[i].to_int())
      } else {
        (
          a.sample(x, y, self.max_h / a.h, self.max_v / a.v, cosited),
          b.sample(x, y, self.max_h / b.h, self.max_v / b.v, cosited),
          c.sample(x, y, self.max_h / c.h, self.max_v / c.v, cosited),
        )
      }
      if direct {
        out[i * 3] = l.to_uint16()
        out[i * 3 + 1] = u.to_uint16()
        out[i * 3 + 2] = v.to_uint16()
      } else {
        jpeg_rgb8(out, i * 3, l, u, v)
      }
    }
  }
  out
}

///|
fn decode_dct(
  data : Bytes,
  offset : Int32,
  count : Int32,
  width : Int32,
  height : Int32,
  planes~ : Int32 = 3,
  sector? : Int32,
  preview~ : Bool = false,
  cosited~ : Bool = false,
  shared? : JpegTables,
) -> Samples raise DngError {
  let (frame, first) = DctFrame::open(
    data,
    offset,
    count,
    width,
    height,
    planes~,
    sector?,
    preview~,
    shared?,
  )
  for p in frame.planes {
    p.pixels = FixedArray::make(p.width * p.height, 0)
  }
  frame.decode_scan(first)
  while frame.reader.scanned != (1 << planes) - 1 {
    frame.decode_scan(frame.scan())
  }
  frame.reader.finish(count, allow_zero=preview, preview~)
  if planes == 1 {
    // A planar LinearRaw block carries one channel, with no YCbCr conversion.
    let p = frame.planes[0].pixels
    let out = make_samples(p.length())
    for i in 0..<p.length() {
      out[i] = p[i].to_uint16()
    }
    return out
  }
  frame.interleave(cosited)
}
