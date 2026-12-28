// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Compression 34892, DCT JPEG (T.81 B, D–G). Each
// component has its own raster. Allocate it only after checking the
// frame, tables and first scan against the enclosing TIFF block.
priv struct DctFrame {
  reader : JpegReader
  dac : JpegDac
  preview : Bool
  thumbnail : Bool
  baseline_only : Bool
  mut width : Int32
  mut height : Int32
  mut hierarchy : DctHierarchy?
  mut cfa : Samples?
  ac : FixedArray[JpegHuffman?]
  quant : FixedArray[FixedArray[Int32]?]
  planes : Array[DctPlane]
  mut sof : Int32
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
  mut reference : DctCoefficients?
  mut quant : FixedArray[Int32]
  // Progressive scans share the most recent bit position per band and
  // keep the partially decoded coefficients until the entire frame ends.
  bits : FixedArray[Int32]
  mut coeff : DctCoefficients
  stride : Int32
}

///|
priv struct DctPart {
  plane : DctPlane
  dc : Int32
  ac : Int32
  mut prediction : Int32
}

///|
priv struct DctScan {
  parts : Array[DctPart]
  ss : Int32
  se : Int32
  ah : Int32
  al : Int32
  mut eob : Int32
}

///|
fn DctFrame::progressive(self : DctFrame) -> Bool {
  self.sof is (0xc2 | 0xc6 | 0xca | 0xce)
}

///|
fn DctFrame::arithmetic(self : DctFrame) -> Bool {
  self.sof is (0xc9 | 0xca | 0xcd..<=0xcf)
}

///|
// Decide how to parse shared tables before decoding the first block.
// Both RGB previews and packed CFA tiles can use Compression 7 for DCT.
fn jpeg_frame_marker(
  data : Bytes,
  offset : Int32,
  count : Int32,
) -> Int32 raise DngError {
  guard count >= 4 && offset >= 8 && offset <= data.length() - count else {
    return 0
  }
  jpeg_sof(data[offset:offset + count])
}

///|
fn jpeg_sof(block : BytesView) -> Int32 raise DngError {
  guard block.has_prefix(b"\xff\xd8") else { return 0 }
  let reader = JpegReader::new(block, 1, 0, 12, None)
  while reader.pos < block.length() {
    match reader.marker() {
      0xc4 | 0xcc | 0xdb | 0xdd | 0xe0..<=0xef | 0xfe =>
        ignore(reader.segment())
      marker => return marker
    }
  }
  0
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
  thumbnail~ : Bool = false,
  baseline_only~ : Bool = false,
  cfa_dct~ : Bool = false,
  shared? : JpegTables,
) -> (DctFrame, DctScan) raise DngError {
  let (width, height) = if cfa_dct {
    guard planes == 1 && height % 2 == 0 && width <= 32767 else {
      raise Invalid("invalid 12-bit CFA tile dimensions")
    }
    (width * 2, height / 2)
  } else {
    (width, height)
  }
  let frame : DctFrame = {
    preview,
    thumbnail,
    baseline_only: baseline_only || preview || thumbnail,
    dac: JpegDac::new(),
    hierarchy: None,
    cfa: None,
    reader: JpegReader::open(
      data,
      offset,
      count,
      width,
      height,
      if cfa_dct {
        12
      } else {
        8
      },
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
    sof: 0,
    max_h: 0,
    max_v: 0,
    adobe: -1,
    jfif: false,
  }
  let scan = frame.scan()
  // T.81 D.1.8: an arithmetic segment may discard trailing zero bytes.
  if frame.arithmetic() {
    return (frame, scan)
  }
  // Every block needs a DC category. Sequential scans also need at
  // least one AC symbol per block. Progressive EOB runs can span blocks.
  let mut blocks = 0
  for p in frame.planes {
    blocks += (p.width + 7) / 8 * ((p.height + 7) / 8)
  }
  let minimum = if frame.progressive() {
    (blocks + 7) / 8
  } else {
    (blocks + 3) / 4
  }
  guard minimum <= frame.reader.data.length() - frame.reader.pos - 2 else {
    raise Invalid("truncated JPEG DCT scan")
  }
  (frame, scan)
}

///|
// T.81 B.2.5. Inspect the first scan terminator only when its value is
// needed to size the frame. Entropy decoding still verifies the exact MCU
// count, padding and marker position.
fn JpegReader::declared_lines(
  self : JpegReader,
  lines : Int32,
) -> Int32 raise DngError {
  let start = self.pos
  defer {
    self.pos = start
  }
  while true {
    let m = self.marker()
    if m == 0xda {
      ignore(self.segment())
      break
    }
    guard m is (0xc4 | 0xcc | 0xdb | 0xdd | 0xe0..<=0xef | 0xfe) else {
      raise Invalid("expected JPEG first scan before DNL")
    }
    ignore(self.segment())
  }
  while true {
    if self.byte() != 0xff {
      continue
    }
    let mut code = self.byte()
    while code == 0xff {
      code = self.byte()
    }
    if code == 0xdc {
      return self.line_count()
    }
    if code != 0 && !(code is (0xd0..<=0xd7)) {
      break
    }
  }
  guard lines > 0 else { raise Invalid("missing JPEG DNL for zero height") }
  lines
}

///|
fn JpegReader::line_count(self : JpegReader) -> Int32 raise DngError {
  let p = self.segment()
  guard p.length() == 2 && (p[0] != 0 || p[1] != 0) else {
    raise Invalid("invalid JPEG DNL")
  }
  (p[0].to_int() << 8) | p[1].to_int()
}

///|
fn JpegReader::consume_marker(
  self : JpegReader,
  code : Int32,
) -> Bool raise DngError {
  let start = self.pos
  if self.marker(allow_zero=false) == code {
    return true
  }
  self.pos = start
  false
}

///|
fn DctFrame::header(
  self : DctFrame,
  p : BytesView,
  sof : Int32,
) -> Unit raise DngError {
  guard self.planes.is_empty() && p.length() >= 6 else {
    raise Invalid("invalid JPEG frame header")
  }
  let n = p[5].to_int()
  guard n > 0 && n <= 16 && p.length() == 6 + 3 * n else {
    raise Invalid("JPEG components do not match TIFF block")
  }
  if self.reader.precision == 12 {
    guard sof == 0xc1 && p[0] == 12 && n == 1 else {
      raise Invalid("expected single-component 12-bit SOF1 CFA tile")
    }
  } else {
    guard p[0] == 8 else { raise Unsupported("expected 8-bit lossy JPEG") }
  }
  let lines = (p[1].to_int() << 8) | p[2].to_int()
  let width = (p[3].to_int() << 8) | p[4].to_int()
  // A 34892 source can define or revise its height at the end of scan 1.
  // TIFF JPEG (Compression 7) disallows DNL.
  let height = if sof == 0xde {
    if lines == 0 {
      self.height
    } else {
      lines
    }
  } else if !self.preview &&
    self.reader.precision == 8 &&
    (self.hierarchy is Some(_) || lines != self.height) {
    self.reader.declared_lines(lines)
  } else {
    lines
  }
  if self.hierarchy is Some(grid) {
    guard width > 0 &&
      width <= grid.width &&
      height > 0 &&
      height <= grid.height &&
      n <= grid.ids.length() else {
      raise Invalid("JPEG frame exceeds DHP dimensions")
    }
    self.width = width
    self.height = height
  } else {
    guard width == self.width &&
      height == self.height &&
      n == self.reader.samples / (width * height) else {
      raise Invalid(
        "lossy JPEG dimensions or channels do not match strip or tile",
      )
    }
  }
  guard !self.baseline_only || sof == 0xc0 else {
    raise Invalid("JPEG previews and semantic masks require baseline SOF0")
  }
  self.sof = sof
  guard !self.differential() || self.hierarchy is Some(_) else {
    raise Invalid("JPEG differential frame without DHP")
  }
  guard !self.progressive() || n <= 4 else {
    raise Invalid("progressive JPEG supports at most four frame components")
  }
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
    if (sof == 0xde || self.residual()) && p[at + 2] != 0 {
      raise Invalid("nonzero JPEG DHP or lossless quantizer selector")
    }
    self.max_h = self.max_h.max(h)
    self.max_v = self.max_v.max(v)
  }
  for i in 0..<n {
    let at = 6 + 3 * i
    let h = p[at + 1].to_int() >> 4
    let v = p[at + 1].to_int() & 15
    self.planes.push({
      h,
      v,
      table: p[at + 2].to_int(),
      width: (width * h + self.max_h - 1) / self.max_h,
      height: (height * v + self.max_v - 1) / self.max_v,
      pixels: FixedArray::make(0, 0),
      reference: None,
      quant: [],
      bits: FixedArray::make(if self.progressive() { 64 } else { 0 }, -1),
      coeff: DctCoefficients(make_samples(0)),
      // Include dummy edge units for interleaved DC scans. Single-component
      // scans omit these, but still address blocks with the same stride.
      stride: (1 + (width - 1) / (8 * self.max_h)) * h,
    })
  }
  if self.hierarchy is Some(grid) {
    grid.check_frame(self)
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
    let id = p[i].to_int()
    let selector = id & 15
    let bytes = 1 + (id >> 4)
    i += 1
    // T.81 B.2.4.1: Pq must be zero for all 8-bit frames, even SOF1.
    guard selector < 4 &&
      (bytes == 1 || (self.precision == 12 && bytes == 2)) &&
      p.length() - i >= 64 * bytes else {
      raise Invalid("invalid JPEG quantization table")
    }
    // Both coefficients and quantizers arrive in zigzag order.
    let q = FixedArray::make(64, 0)
    for k in 0..<64 {
      let value = if bytes == 2 {
        (p[i].to_int() << 8) | p[i + 1].to_int()
      } else {
        p[i].to_int()
      }
      guard value > 0 else { raise Invalid("zero JPEG quantizer") }
      q[k] = value
      i += bytes
    }
    quant[selector] = Some(q)
  }
}

///|
fn DctFrame::scan(self : DctFrame) -> DctScan raise DngError {
  let jpeg = self.reader
  while true {
    let marker = jpeg.marker(allow_zero=self.preview)
    match marker {
      0xde => self.hierarchy_header(jpeg.segment())
      0xdf => self.expand_header(jpeg.segment())
      0xc0..<=0xc2 | 0xc5..<=0xc7 | 0xc9 | 0xca | 0xcd..<=0xcf =>
        self.header(jpeg.segment(), marker)
      0xcc => self.dac.parse(jpeg.segment())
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
        raise Unsupported("expected 8-bit sequential or progressive DCT JPEG")
      0xd9 if self.progressive() =>
        raise Invalid("incomplete progressive JPEG scans at EOI")
      _ => raise Invalid("unexpected marker before JPEG DCT scan")
    }
  }
  self.scan_header(jpeg.segment())
}

///|
fn DctFrame::scan_header(
  self : DctFrame,
  p : BytesView,
) -> DctScan raise DngError {
  let jpeg = self.reader
  guard !self.planes.is_empty() && !p.is_empty() else {
    raise Invalid("missing JPEG frame or scan header")
  }
  let n = p[0].to_int()
  guard n > 0 && n <= 4 && n <= self.planes.length() && p.length() == 4 + 2 * n else {
    raise Invalid("invalid JPEG scan component count")
  }
  let ss = p[1 + 2 * n].to_int()
  let se = p[2 + 2 * n].to_int()
  let ah = p[3 + 2 * n].to_int() >> 4
  let al = p[3 + 2 * n].to_int() & 15
  let scan : DctScan = { parts: [], ss, se, ah, al, eob: 0, }
  let progressive = self.progressive()
  if self.residual() {
    guard ss == 0 && se == 0 && ah == 0 && al < 8 else {
      raise Invalid("invalid JPEG lossless differential scan")
    }
  } else if progressive {
    guard (if ss == 0 { se == 0 } else { n == 1 && ss <= se && se <= 63 }) else {
      raise Invalid("invalid progressive JPEG spectral selection")
    }
    guard ah <= 13 && al <= 13 && (ah == 0 || al + 1 == ah) else {
      raise Invalid("invalid progressive JPEG successive approximation")
    }
  } else {
    // Galaxy S23 previews can leave Se at zero. A baseline sequential
    // scan always codes all 64 coefficients, including in this case.
    let phone_preview = self.preview && self.sof == 0xc0 && se == 0
    guard ss == 0 && (se == 63 || phone_preview) && ah == 0 && al == 0 else {
      raise Invalid("invalid sequential JPEG scan")
    }
  }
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
    let plane = self.planes[index]
    let selector = p[2 + 2 * i].to_int()
    let dc = selector >> 4
    let ac = selector & 15
    let limit = if self.sof == 0xc0 { 2 } else { 4 }
    guard dc < limit && ac < limit && (!self.residual() || ac == 0) else {
      raise Invalid("invalid JPEG entropy table selector")
    }
    // DC refinement has one raw bit per block, no Huffman table.
    if !self.arithmetic() && ss == 0 && ah == 0 {
      guard jpeg.tables[dc] is Some(table) else {
        raise Invalid("missing JPEG DC Huffman table")
      }
      if !self.residual() {
        for category in table.symbols {
          guard category.to_int() <= jpeg.precision + 3 else {
            raise Invalid("invalid JPEG DC difference category")
          }
        }
      }
    }
    if !self.arithmetic() && se > 0 {
      guard self.ac[ac] is Some(table) else {
        raise Invalid("missing JPEG AC Huffman table")
      }
      // AC magnitude may carry one additional bit in a differential frame (J.1.4).
      for symbol in table.symbols {
        let size = symbol.to_int() & 15
        guard size <= jpeg.precision + 2 || self.differential() else {
          raise Invalid("invalid JPEG AC magnitude")
        }
        guard progressive || symbol == 0 || symbol == 0xf0 || size != 0 else {
          raise Invalid("JPEG EOB run in sequential AC table")
        }
      }
    }
    if !self.residual() {
      guard self.quant[plane.table] is Some(quant) else {
        raise Invalid("missing JPEG quantization table")
      }
      if !plane.quant.is_empty() && plane.quant != quant {
        raise Invalid(
          "changed JPEG quantization table between progressive scans",
        )
      }
      plane.quant = quant
    }
    if !progressive || plane.advance(scan) {
      jpeg.scanned = jpeg.scanned | (1 << index)
    }
    units += plane.h * plane.v
    scan.parts.push({ plane, dc, ac, prediction: 0, })
  }
  guard n == 1 || units <= 10 else {
    raise Invalid("too many blocks per JPEG MCU")
  }
  scan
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
fn DctPart::dc_value(
  self : DctPart,
  delta : Int32,
  differential : Bool,
  precision~ : Int32 = 8,
) -> Int32 raise DngError {
  if differential {
    return delta
  }
  let value = self.prediction + delta
  let bound = 1 << (precision + 2)
  guard value >= -bound && value < bound else {
    raise Invalid("JPEG DC coefficient exceeds \{precision + 3} bits")
  }
  self.prediction = value
  value
}

///|
// Quantized coefficients and the DC predictor have three more bits than
// the frame's sample precision (T.81 F.1.1.4).
fn DctPart::block(
  self : DctPart,
  frame : DctFrame,
  x : Int32,
  y : Int32,
  coefficients : FixedArray[Double],
  temp : FixedArray[Double],
) -> Unit raise DngError {
  let jpeg = frame.reader
  let n = jpeg.dct_symbol(jpeg.tables[self.dc].unwrap())
  let dc = self.dc_value(
    jpeg_extend(jpeg.bits(n), n),
    frame.differential(),
    precision=jpeg.precision,
  )
  let quant = self.plane.quant
  let level = dc * quant[0]
  let ac = frame.ac[self.ac].unwrap()
  let mut k = 1
  while k < 64 {
    let symbol = jpeg.dct_symbol(ac)
    if symbol == 0 {
      break
    }
    if k == 1 && !frame.thumbnail {
      coefficients.fill(0.0)
    }
    if symbol == 0xf0 {
      k += 16
      guard k <= 64 else { raise Invalid("JPEG zero run past block") }
    } else {
      k += symbol >> 4
      guard k < 64 else { raise Invalid("JPEG AC run past block") }
      let size = symbol & 15
      let bits = jpeg.bits(size)
      if !frame.thumbnail {
        coefficients[jpeg_zigzag[k]] = (jpeg_extend(bits, size) * quant[k]).to_double()
      }
      k += 1
    }
  }
  if frame.thumbnail {
    // Entropy coding includes dummy edge blocks. Each real block contributes
    // just its mean, the dequantized DC coefficient divided by eight.
    let p = self.plane
    if x < p.width && y < p.height {
      let i = y / 8 * ((p.width + 7) / 8) + x / 8
      p.pixels[i] = (128 + ((level + 4) >> 3)).clamp(min=0, max=255).to_byte()
    }
  } else if frame.cfa is Some(out) {
    self.plane.store_cfa(out, x, y, level, k == 1, coefficients, temp)
  } else {
    self.plane.store(x, y, level, k, coefficients, temp)
  }
}

///|
// In one 12-bit Blackmagic JPEG row the first half holds an even CFA
// row and the second half the following odd row. Their flat order agrees.
fn DctPlane::store_cfa(
  p : DctPlane,
  out : Samples,
  x : Int32,
  y : Int32,
  level : Int32,
  dc_only : Bool,
  coefficients : FixedArray[Double],
  temp : FixedArray[Double],
) -> Unit {
  if !dc_only {
    coefficients[0] = level.to_double()
    idct_pass(coefficients, temp, false, wide=true)
    idct_pass(temp, coefficients, true, wide=true)
  }
  let dc = ((level + 4) >> 3).to_double()
  for v in 0..<(p.height - y).min(8) {
    let at = (y + v) * p.width + x
    for u in 0..<(p.width - x).min(8) {
      let value = if dc_only { dc } else { coefficients[v * 8 + u] }
      out[at + u] = (value + 2048.0)
        .clamp(min=0.0, max=4095.0)
        .to_int()
        .to_uint16()
    }
  }
}

///|
fn DctPlane::store(
  p : DctPlane,
  x : Int32,
  y : Int32,
  level : Int32,
  zigzag_end : Int32,
  coefficients : FixedArray[Double],
  temp : FixedArray[Double],
) -> Unit {
  let dc_only = zigzag_end == 1
  // Entropy and prediction include dummy units on the right and bottom.
  if x >= p.width || y >= p.height {
    return
  }
  let w = (p.width - x).min(8)
  let h = (p.height - y).min(8)
  if p.reference is Some(base) {
    if !dc_only {
      coefficients[0] = level.to_double()
      idct_pass(coefficients, temp, false)
      idct_pass(temp, coefficients, true)
    }
    for v in 0..<h {
      let at = (y + v) * p.width + x
      for u in 0..<w {
        let diff = if dc_only {
          (level + 4) >> 3
        } else {
          coefficients[8 * v + u].to_int()
        }
        base[at + u] = base[at + u] + diff
      }
    }
    return
  }
  let pixels = p.pixels
  if dc_only {
    let value = (((level + 4) >> 3) + 128).clamp(min=0, max=255).to_byte()
    for v in 0..<h {
      let at = (y + v) * p.width + x
      pixels.fill(value, start=at, end=at + w)
    }
    return
  }
  coefficients[0] = level.to_double()
  if zigzag_end <= 6 {
    idct_low_pass(coefficients, temp, false)
    idct_low_pass(temp, coefficients, true)
  } else {
    idct_pass(coefficients, temp, false)
    idct_pass(temp, coefficients, true)
  }
  for v in 0..<h {
    let at = (y + v) * p.width + x
    for u in 0..<w {
      pixels[at + u] = (coefficients[8 * v + u].to_int() + 128)
        .clamp(min=0, max=255)
        .to_byte()
    }
  }
}

///|
fn DctFrame::decode_scan(
  self : DctFrame,
  scan : DctScan,
) -> Unit raise DngError {
  let jpeg = self.reader
  if self.residual() {
    return self.lossless_residual(scan)
  }
  let arithmetic = if self.arithmetic() {
    if !self.progressive() {
      for part in scan.parts {
        part.plane.coeff = DctCoefficients(make_samples(64))
      }
    }
    Some(JpegArith::new(jpeg, self.dac))
  } else {
    None
  }
  let interleaved = scan.parts.length() > 1
  // In a single-component scan an MCU is always one data unit, even
  // for components with a nominal sampling factor greater than one.
  let (cols, rows) = if interleaved {
    (
      1 + (self.width - 1) / (8 * self.max_h),
      1 + (self.height - 1) / (8 * self.max_v),
    )
  } else {
    let plane = scan.parts[0].plane
    ((plane.width + 7) / 8, (plane.height + 7) / 8)
  }
  let coefficients = FixedArray::make(64, 0.0)
  let temp = FixedArray::make(64, 0.0)
  let mut rst = 0
  let mut left = jpeg.restart
  for my in 0..<rows {
    for mx in 0..<cols {
      if jpeg.restart > 0 && left == 0 {
        if arithmetic is Some(a) {
          a.restart(rst)
        } else {
          guard scan.eob == 0 else {
            raise Invalid("JPEG EOB run crosses restart")
          }
          if self.preview {
            jpeg.skip_preview_fill()
          }
          guard jpeg.marker(allow_zero=self.preview) == 0xd0 + rst else {
            raise Invalid("missing or out-of-sequence JPEG restart")
          }
        }
        rst = (rst + 1) & 7
        left = jpeg.restart
        for part in scan.parts {
          part.prediction = 0
        }
      }
      for component, part in scan.parts {
        let h = if interleaved { part.plane.h } else { 1 }
        let v = if interleaved { part.plane.v } else { 1 }
        for row in 0..<v {
          for col in 0..<h {
            let bx = mx * h + col
            let by = my * v + row
            let at = if self.progressive() {
              (by * part.plane.stride + bx) * 64
            } else {
              0
            }
            if arithmetic is Some(a) {
              a.block(
                component,
                part.dc,
                part.ac,
                scan.ss,
                scan.se,
                scan.ah,
                scan.al,
                part.plane.coeff,
                at,
                differential=self.differential(),
              )
              if !self.progressive() {
                part.plane.render_block(bx, by, at, coefficients, temp)
              }
            } else if self.progressive() {
              scan.progressive_block(self, part, at)
            } else {
              part.block(self, bx * 8, by * 8, coefficients, temp)
            }
          }
        }
      }
      left -= 1
    }
  }
  guard scan.eob == 0 else { raise Invalid("JPEG EOB run past end of scan") }
  if arithmetic is Some(a) {
    a.finish()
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
  max_h : Int32,
  max_v : Int32,
  cosited : Bool,
) -> Int32 {
  let w = self.width
  if max_h % self.h != 0 ||
    max_v % self.v != 0 ||
    (cosited && (max_h != self.h || max_v != self.v)) {
    let d = if cosited { 0.0 } else { 0.5 }
    return chroma_sample(
      (x.to_double() + d) * self.h.to_double() / max_h.to_double() - d,
      (y.to_double() + d) * self.v.to_double() / max_v.to_double() - d,
      w,
      self.height,
      i => self.pixels[i].to_int(),
    )
  }
  let sx = max_h / self.h
  let sy = max_v / self.v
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
fn DctFrame::interleave(
  self : DctFrame,
  cosited : Bool,
  ycbcr~ : Bool = false,
) -> Samples {
  let jpeg = self.reader
  // Only three-component LinearRaw blocks have an implicit RGB conversion.
  // Retain camera channel order, including when a frame needs several SOSes.
  let n = self.planes.length()
  if n != 3 {
    let out = make_samples(jpeg.samples)
    for channel, p in self.planes {
      for y in 0..<self.height {
        for x in 0..<self.width {
          out[(y * self.width + x) * n + channel] = p
            .sample(x, y, self.max_h, self.max_v, cosited)
            .to_uint16()
        }
      }
    }
    return out
  }
  // JFIF uses YCbCr. Adobe APP14 transform 0 and the literal R,G,B
  // channel labels can identify untransformed RGB instead.
  // For TIFF JPEG previews, keep YCbCr until all planes are assembled.
  // Neither APPn nor a component ID overrides PhotometricInterpretation.
  let direct = !ycbcr &&
    (
      self.preview ||
      (
        !self.jfif &&
        (self.adobe == 0 || (self.adobe < 0 && jpeg.ids == [82, 71, 66]))
      )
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
  let out = make_samples(self.width * self.height * 3)
  if full {
    // With equal sampling factors every triplet has one flat index.
    // Keep the plane pointers stable for the whole raster.
    let first = a.pixels
    let second = b.pixels
    let third = c.pixels
    for i in 0..<(self.width * self.height) {
      if direct {
        out[i * 3] = first[i].to_uint16()
        out[i * 3 + 1] = second[i].to_uint16()
        out[i * 3 + 2] = third[i].to_uint16()
      } else {
        jpeg_rgb8(
          out,
          i * 3,
          first[i].to_int(),
          second[i].to_int(),
          third[i].to_int(),
        )
      }
    }
    return out
  }
  for y in 0..<self.height {
    for x in 0..<self.width {
      let i = y * self.width + x
      let l = a.sample(x, y, self.max_h, self.max_v, cosited)
      let u = b.sample(x, y, self.max_h, self.max_v, cosited)
      let v = c.sample(x, y, self.max_h, self.max_v, cosited)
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
  cfa_dct~ : Bool = false,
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
    cfa_dct~,
    shared?,
  )
  if cfa_dct {
    let out = make_samples(width * height)
    frame.cfa = Some(out)
    frame.decode_scan(first)
    frame.reader.finish(count)
    return out
  }
  frame.read_planes(first, count)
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

///|
fn DctFrame::read_planes(
  frame : DctFrame,
  first : DctScan,
  count : Int32,
) -> Unit raise DngError {
  let mut scan = first
  while true {
    if frame.hierarchy is Some(grid) {
      grid.begin(frame)
    }
    frame.decode_frame(scan)
    guard frame.hierarchy is Some(grid) else { break }
    grid.save(frame)
    let pos = frame.reader.pos
    if frame.reader.consume_marker(0xd9) {
      frame.reader.pos = pos
      grid.compose(frame)
      break
    }
    scan = frame.scan()
  }
  frame.reader.finish(count, allow_zero=frame.preview, preview=frame.preview)
}

///|
fn DctFrame::decode_frame(
  frame : DctFrame,
  first : DctScan,
) -> Unit raise DngError {
  for p in frame.planes {
    if frame.progressive() {
      let rows = (1 + (frame.height - 1) / (8 * frame.max_v)) * p.v
      p.coeff = DctCoefficients(make_samples(p.stride * rows * 64))
    } else if frame.thumbnail {
      p.pixels = FixedArray::make((p.width + 7) / 8 * ((p.height + 7) / 8), 0)
    } else if p.reference is None {
      p.pixels = FixedArray::make(p.width * p.height, 0)
    }
  }
  frame.decode_scan(first)
  if !frame.preview && frame.reader.consume_marker(0xdc) {
    guard frame.reader.line_count() == frame.height else {
      raise Invalid("JPEG DNL height does not match frame")
    }
  }
  while frame.reader.scanned != (1 << frame.planes.length()) - 1 {
    frame.decode_scan(frame.scan())
  }
  if frame.progressive() {
    for p in frame.planes {
      p.reconstruct()
    }
  }
}

///|
/// Decode a single three-component baseline JPEG preview into unrotated
/// RGB8 at one eighth of each dimension, rounded up. Read the stream from
/// `offset` for `length` bytes. The TIFF dimensions must match the JPEG.
/// Set `ycbcr=false` when the TIFF declares RGB components. This quick
/// preview uses block means and does not apply embedded color profiles.
pub fn jpeg_thumbnail(
  data : Bytes,
  offset~ : Int32,
  length~ : Int32,
  width~ : Int32,
  height~ : Int32,
  ycbcr~ : Bool = true,
) -> Image raise DngError {
  let (frame, scan) = DctFrame::open(
    data,
    offset,
    length,
    width,
    height,
    preview=true,
    thumbnail=true,
  )
  frame.decode_frame(scan)
  frame.reader.finish(length, allow_zero=true, preview=true)
  // Preserve the full sampling grid until all scans have been read.
  for i, p in frame.planes {
    frame.planes[i] = {
      ..p,
      width: (p.width + 7) / 8,
      height: (p.height + 7) / 8,
    }
  }
  frame.width = (width + 7) / 8
  frame.height = (height + 7) / 8
  let samples = frame.interleave(false, ycbcr~)
  {
    width: frame.width,
    height: frame.height,
    bits: 8,
    pixels: Bytes::makei(samples.length(), i => samples[i].to_byte()),
    alpha: None,
    stage: SRGB,
    tone: Clip,
    preview: None,
  }
}
