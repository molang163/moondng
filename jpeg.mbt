// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// JPEG marker and entropy reader (T.81 Annexes B and C). Strips and tiles
// have independent tables and bounded input. SOF3 uses Annex H below.
// The sequential DCT path uses the same reader with separate AC tables.
priv struct JpegReader {
  data : BytesView
  sector : Int32
  mut pos : Int32
  mut cache : Int32
  mut remaining : Int32
  samples : Int32
  mut precision : Int32
  sampling : Array[LosslessPlane]
  ids : Array[Int32]
  shared : JpegTables?
  tables : FixedArray[JpegHuffman?]
  mut restart : Int32
  mut ignored_sof3_fields : Bool
  mut scanned : Int32 // SOF3 counts components. DCT uses a bit per plane.
}

///|
priv struct JpegHuffman {
  prefix : FixedArray[Int32]
  limit : FixedArray[Int32]
  base : FixedArray[Int32]
  symbols : BytesView
}

///|
priv struct LosslessPlane {
  width : Int32
  height : Int32
  h : Int32
  v : Int32
}

///|
priv struct JpegScan {
  components : Array[(Int32, JpegHuffman)]
  predictor : Int32
  point : Int32
  across : Int32
  down : Int32
  grouped : Bool
  restart_rows : Int32
}

///|
// TileByteCounts can include the unused end of a storage sector. A
// 4 KiB page is allowed only when both ends of the block are page-aligned.
fn jpeg_alignment(offset : Int32, count : Int32) -> Int32 {
  if offset % 4096 == 0 && count % 4096 == 0 {
    4096
  } else if (offset + count) % 512 == 0 {
    512
  } else {
    1
  }
}

///|
fn JpegReader::open(
  data : Bytes,
  offset : Int32,
  count : Int32,
  width : Int32,
  height : Int32,
  bits : Int32,
  planes~ : Int32 = 1,
  sector? : Int32,
  preview~ : Bool = false,
  shared? : JpegTables,
) -> JpegReader raise DngError {
  guard offset >= 0 && count >= 4 && offset <= data.length() - count else {
    raise Invalid("JPEG segment outside file or too short")
  }
  let mut block = data[offset:offset + count]
  let alignment = sector.unwrap_or(jpeg_alignment(offset, count))
  // Bound the header check to the last page. Zero padding need not be
  // aligned. The decoder still requires EOI immediately after the scan.
  if !preview && !block.has_suffix(b"\xff\xd9") {
    let mut zeros = true
    for pad in 1..<count.min(4096) {
      let end = count - pad
      zeros = zeros && block[end] == 0
      if !zeros && pad >= alignment {
        break
      }
      if end >= 4 && block[end - 2] == 0xff && block[end - 1] == 0xd9 {
        block = block[:end]
        break
      }
    }
  }
  guard block.has_prefix(b"\xff\xd8") &&
    (preview || block.has_suffix(b"\xff\xd9")) else {
    raise Invalid("missing JPEG SOI or EOI")
  }
  guard width > 0 &&
    height > 0 &&
    width <= MAX_IMAGE_PIXELS / height &&
    planes >= 1 &&
    planes <= 16 &&
    width <= MAX_IMAGE_SAMPLES / height / planes else {
    raise Invalid("invalid JPEG segment dimensions")
  }
  JpegReader::new(block, alignment, width * height * planes, bits, shared)
}

///|
fn JpegReader::new(
  data : BytesView,
  sector : Int32,
  samples : Int32,
  precision : Int32,
  shared : JpegTables?,
) -> JpegReader {
  {
    data,
    sector,
    pos: 2,
    cache: 0,
    remaining: 0,
    samples,
    precision,
    sampling: [],
    ids: [],
    shared,
    tables: if shared is Some(t) {
      t.dc.copy()
    } else {
      FixedArray::make(4, None)
    },
    restart: 0,
    ignored_sof3_fields: false,
    scanned: 0,
  }
}

///|
fn JpegReader::byte(self : JpegReader) -> Int32 raise DngError {
  guard self.pos < self.data.length() else { raise Invalid("truncated JPEG") }
  let b = self.data[self.pos]
  self.pos += 1
  b.to_int()
}

///|
fn JpegReader::marker(
  self : JpegReader,
  allow_zero~ : Bool = true,
) -> Int32 raise DngError {
  guard self.remaining < 8 else { raise Invalid("extra JPEG entropy bytes") }
  let mask = (1 << self.remaining) - 1
  // T.81 E.1.4 uses ones. Some camera encoders instead zero-fill
  // the remaining bits in the last byte of an entropy segment.
  let padding = self.cache & mask
  guard padding == mask || (allow_zero && padding == 0) else {
    raise Invalid("invalid JPEG entropy padding")
  }
  self.remaining = 0
  guard self.byte() == 0xff else { raise Invalid("expected JPEG marker") }
  let mut code = self.byte()
  while code == 0xff {
    code = self.byte()
  }
  code
}

///|
fn JpegReader::segment(self : JpegReader) -> BytesView raise DngError {
  let hi = self.byte()
  let n = (hi << 8) + self.byte() - 2
  let start = self.pos
  // The terminating EOI cannot double as a marker payload.
  guard n >= 0 && n <= self.data.length() - start - 2 else {
    raise Invalid("invalid JPEG marker length")
  }
  self.pos += n
  self.data[start:self.pos]
}

///|
fn JpegReader::lossless_frame(
  self : JpegReader,
  p : BytesView,
  ycbcr_width : Int32,
) -> Unit raise DngError {
  guard self.ids.is_empty() && p.length() >= 6 else {
    raise Invalid("duplicate or truncated JPEG frame")
  }
  let precision = p[0].to_int()
  let rows = (p[1].to_int() << 8) | p[2].to_int()
  let columns = (p[3].to_int() << 8) | p[4].to_int()
  let n = p[5].to_int()
  guard n > 0 && p.length() == 6 + 3 * n && rows > 0 && columns > 0 else {
    raise Invalid("invalid JPEG frame dimensions or component count")
  }
  // Predict at the frame precision. TIFF codes are right-aligned, even
  // when a general-purpose encoder uses a wider JPEG frame.
  guard precision >= 2 && precision <= 16 else {
    raise Invalid("invalid lossless JPEG precision")
  }
  // DNG 1.7.1, Compression: the JPEG raster may regroup adjacent samples.
  // Compare the total without multiplying unchecked 16-bit dimensions.
  let stride = columns * n
  guard self.samples / stride == rows && self.samples % stride == 0 else {
    raise Invalid("JPEG sample count does not match strip or tile")
  }
  let max_h = p[7].to_int() >> 4
  let max_v = p[7].to_int() & 15
  self.precision = precision
  for i in 0..<n {
    let k = 6 + 3 * i
    let id = p[k].to_int()
    guard !self.ids.contains(id) else {
      raise Invalid("duplicate JPEG component")
    }
    let hv = p[k + 1].to_int()
    let h = hv >> 4
    let v = hv & 15
    guard h >= 1 && h <= 4 && v >= 1 && v <= 4 else {
      raise Invalid("invalid lossless JPEG sampling factors")
    }
    // Only contiguous YCbCr previews have a mapping from subsampled
    // components to TIFF pixels. Their first component is full-size Y.
    if h != max_h || v != max_v {
      guard ycbcr_width > 0 else {
        raise Unsupported("subsampled lossless JPEG components")
      }
      guard columns == ycbcr_width && n == 3 && h <= max_h && v <= max_v else {
        raise Invalid("invalid lossless JPEG chroma dimensions")
      }
    }
    self.sampling.push({
      width: (columns * h + max_h - 1) / max_h,
      height: (rows * v + max_v - 1) / max_v,
      h,
      v,
    })
    // SOF3 never dequantizes. Adobe's lossless decoder skips Tq.
    if p[k + 2] != 0 {
      self.ignored_sof3_fields = true
    }
    self.ids.push(id)
  }
}

///|
// For a code length k the canonical codes are consecutive, starting at
// twice the preceding limit. Subtract base[k] to index the symbol list.
fn JpegReader::huffman(
  self : JpegReader,
  p : BytesView,
  ac? : FixedArray[JpegHuffman?],
) -> Unit raise DngError {
  guard !p.is_empty() else { raise Invalid("empty JPEG DHT") }
  let mut start = 0
  while start < p.length() {
    guard p.length() - start >= 17 else { raise Invalid("truncated JPEG DHT") }
    let selector = p[start].to_int()
    let id = selector & 15
    guard id < 4 && selector < 0x20 else {
      raise Invalid("invalid JPEG Huffman table ID")
    }
    let is_ac = selector >= 0x10
    let tables = if is_ac {
      guard ac is Some(tables) else {
        raise Unsupported(
          "JPEG AC table, expected lossless Huffman JPEG (SOF3)",
        )
      }
      tables
    } else {
      self.tables
    }
    // T.81 B.2.4: the new definition replaces this block's copy of the slot.
    let lossless = ac is None
    let limit = FixedArray::make(17, 0)
    let base = FixedArray::make(17, 0)
    let mut count = 0
    for k in 1..<=16 {
      let n = p[start + k].to_int()
      let first = 2 * limit[k - 1]
      limit[k] = first + n
      base[k] = first - count
      count += n
      // Some SOF3 camera encoders include the final all-ones code.
      guard limit[k] < 1 << k || (lossless && limit[k] == 1 << k) else {
        raise Invalid("oversubscribed JPEG Huffman table")
      }
    }
    start += 17
    guard count > 0 && count <= 256 && count <= p.length() - start else {
      raise Invalid("invalid JPEG Huffman symbol count")
    }
    let symbols = p[start:start + count]
    for symbol in symbols {
      if is_ac {
        let size = symbol.to_int() & 15
        // A DHT may precede the frame. Only progressive scans allow
        // zero sizes 0x10..0xe0 (EOB runs), checked once SOF is known.
        guard size <= (if self.precision == 12 { 14 } else { 11 }) else {
          raise Invalid("invalid JPEG AC run or size")
        }
      } else if symbol.to_int() > 16 {
        raise Invalid("invalid JPEG DC difference category")
      }
    }
    // Higher bits hold the symbol. Low five bits count the Huffman code
    // plus, for SOF3 only, its magnitude bits. Zero selects the slow path,
    // including category 16 whose width depends on the DNG version.
    let prefix = FixedArray::make(256, 0)
    for k in 1..<=8 {
      let shift = 8 - k
      for code in (2 * limit[k - 1])..<limit[k] {
        let category = symbols[code - base[k]].to_int()
        if lossless && category == 16 {
          continue
        }
        let entry = (category << 5) | (if lossless { k + category } else { k })
        for i in (code << shift)..<((code + 1) << shift) {
          prefix[i] = entry
        }
      }
    }
    // Shared TIFF tables outlive the input file in a RawImage. Keep
    // only these symbols, not a view pinning the entire file in a worker.
    let symbols = if self.samples == 0 {
      symbols.to_owned()[:]
    } else {
      symbols
    }
    tables[id] = Some({ prefix, limit, base, symbols, })
    start += count
  }
}

///|
fn JpegReader::interval(self : JpegReader) -> Unit raise DngError {
  let p = self.segment()
  guard p.length() == 2 else { raise Invalid("invalid JPEG DRI length") }
  self.restart = (p[0].to_int() << 8) | p[1].to_int()
}

///|
fn JpegReader::lossless_scan(
  self : JpegReader,
  ycbcr_width : Int32,
) -> JpegScan raise DngError {
  while true {
    match self.marker() {
      0xc3 => self.lossless_frame(self.segment(), ycbcr_width)
      0xc4 => self.huffman(self.segment())
      0xdd => self.interval()
      0xda => break
      0xdb => {
        let p = self.segment()
        if self.shared is Some(_) {
          self.quantizers(p, FixedArray::make(4, None))
        }
      }
      0xe0..<=0xef | 0xfe => ignore(self.segment())
      0xc0..<=0xcf => raise Unsupported("expected lossless Huffman JPEG (SOF3)")
      _ => raise Invalid("unexpected JPEG marker before SOS")
    }
  }
  let p = self.segment()
  guard !self.ids.is_empty() && !p.is_empty() else {
    raise Invalid("missing JPEG frame or scan header")
  }
  let n = p[0].to_int()
  guard n > 0 && n <= 4 && n <= self.ids.length() && p.length() == 4 + 2 * n else {
    raise Invalid("invalid JPEG scan component count")
  }
  let components = []
  let mut prev = -1
  for i in 0..<n {
    let id = p[1 + 2 * i].to_int()
    guard self.ids.search(id) is Some(index) && index > prev else {
      raise Invalid("invalid JPEG scan component or order")
    }
    prev = index
    // A lossless frame may contain up to 255 components across scans.
    // Retire the ID in place, keeping its output channel index stable.
    self.ids[index] = -1
    self.scanned += 1
    let selector = p[2 + 2 * i].to_int()
    guard selector <= 0x30 &&
      (selector & 15) == 0 &&
      self.tables[selector >> 4] is Some(table) else {
      raise Invalid("invalid or missing JPEG Huffman table")
    }
    components.push((index, table))
  }
  let predictor = p[1 + 2 * n].to_int()
  let point = p[3 + 2 * n].to_int() & 15
  if p[2 + 2 * n] != 0 || p[3 + 2 * n] > 15 {
    self.ignored_sof3_fields = true
  }
  guard predictor >= 1 && predictor <= 7 && point < self.precision else {
    raise Invalid("invalid JPEG predictor or point transform")
  }
  // T.81 A.2. A single-component MCU is one sample on that
  // component's grid. An interleaved scan uses the frame's MCU grid.
  let first = self.sampling[0]
  let single = self.sampling[components[0].0]
  let across = if n == 1 {
    single.width
  } else {
    (first.width + first.h - 1) / first.h
  }
  let down = if n == 1 {
    single.height
  } else {
    (first.height + first.v - 1) / first.v
  }
  let grouped = n > 1 && (first.h > 1 || first.v > 1)
  let mut units = 0
  for (channel, _) in components {
    let plane = self.sampling[channel]
    units += if n == 1 { 1 } else { plane.h * plane.v }
  }
  guard units <= 10 else { raise Invalid("too many samples per JPEG MCU") }
  guard self.restart % across == 0 else {
    raise Invalid("lossless JPEG restart interval must span whole MCU rows")
  }
  // Even a constant image takes one Huffman bit per coded sample.
  // Include the remaining components before allocating the output.
  let mut count = units * across * down
  for i, plane in self.sampling {
    if self.ids[i] != -1 {
      count += plane.width * plane.height
    }
  }
  guard self.data.length() - self.pos - 2 >= (count + 7) / 8 else {
    raise Invalid("truncated JPEG scan")
  }
  {
    components,
    predictor,
    point,
    across,
    down,
    grouped,
    restart_rows: self.restart / across,
  }
}

///|
// Read up to 16 bits MSB first. No read-ahead across a restart or EOI.
fn JpegReader::bits(self : JpegReader, n : Int32) -> Int32 raise DngError {
  while self.remaining < n {
    let b = self.byte()
    guard b != 0xff || self.byte() == 0 else {
      raise Invalid("unexpected marker in JPEG entropy data")
    }
    self.cache = (self.cache << 8) | b
    self.remaining += 8
  }
  self.remaining -= n
  (self.cache >> self.remaining) & ((1 << n) - 1)
}

///|
fn JpegReader::category(
  self : JpegReader,
  table : JpegHuffman,
) -> Int32 raise DngError {
  let mut code = 0
  for k in 1..<=16 {
    code = (code << 1) | self.bits(1)
    if code < table.limit[k] {
      return table.symbols[code - table.base[k]].to_int()
    }
  }
  raise Invalid("unknown JPEG Huffman code")
}

///|
// Buffer whole bytes, stopping before any FF. Only bits() may consume
// a stuffed FF when actually needed, so markers and legacy fill stay intact.
fn JpegReader::prefetch(self : JpegReader) -> Unit {
  if self.remaining < 16 {
    while self.remaining <= 24 && self.pos < self.data.length() - 2 {
      let b = self.data[self.pos]
      if b == 0xff {
        break
      }
      self.pos += 1
      self.cache = (self.cache << 8) | b.to_int()
      self.remaining += 8
    }
  }
}

///|
fn JpegReader::difference(
  self : JpegReader,
  table : JpegHuffman,
  legacy : Bool,
) -> Int32 raise DngError {
  self.prefetch()
  if self.remaining >= 8 {
    let entry = table.prefix[(self.cache >> (self.remaining - 8)) & 255]
    let size = entry & 31
    if size != 0 && self.remaining >= size {
      self.remaining -= size
      let n = entry >> 5
      let mask = (1 << n) - 1
      let v = (self.cache >> self.remaining) & mask
      // JPEG extends the lower half by subtracting the mask. The mask
      // itself is zero for category 0, so that case also needs no branch.
      let negative = ((v << 1) - mask) >> 31
      return v - (negative & mask)
    }
  }
  let n = self.category(table)
  if n == 16 && !legacy {
    // T.81 H.1.2.2 omits the magnitude. DNG 1.0 writers may emit it
    // (DNG Appendix A, issue 2), even for differences outside int16.
    // Extend those normally and wrap only after adding the predictor.
    return -32768
  }
  jpeg_extend(self.bits(n), n)
}

///|
fn jpeg_extend(v : Int32, n : Int32) -> Int32 {
  if n == 0 || v >= 1 << (n - 1) {
    v
  } else {
    v + 1 - (1 << n)
  }
}

///|
fn JpegReader::decode_scan(
  self : JpegReader,
  scan : JpegScan,
  out : Samples,
  legacy : Bool,
  rgb_overrange : Ref[Int32]?,
) -> Unit raise DngError {
  let step = self.ids.length()
  let pt = scan.point
  let initial = 1 << (self.precision - pt - 1)
  // Predict in raster order on the current component grid. Use one
  // call per row so the common 1x1 path can decode directly into place.
  fn restore_row(
    row : Int32,
    width : Int32,
    first : Bool,
    components : ArrayView[(Int32, JpegHuffman)],
  ) -> Unit raise DngError {
    let stride = width * step
    for x in 0..<width {
      let pos = row * stride + x * step
      for (channel, table) in components {
        let i = pos + channel
        let prediction = if x == 0 {
          if first {
            initial
          } else {
            out[i - stride].to_int() >> pt
          }
        } else {
          let a = out[i - step].to_int() >> pt
          if first || scan.predictor == 1 {
            a
          } else {
            let b = out[i - stride].to_int() >> pt
            let c = out[i - stride - step].to_int() >> pt
            match scan.predictor {
              2 => b
              3 => c
              4 => a + b - c
              5 => a + ((b - c) >> 1)
              6 => b + ((a - c) >> 1)
              _ => (a + b) >> 1
            }
          }
        }
        // T.81 H.2.2 adds modulo 2^16, even for lower precision input.
        let delta = if scan.grouped {
          out[i].to_int() - 32768
        } else {
          self.difference(table, legacy)
        }
        let sum = prediction + delta
        let v = sum & 0xffff
        if v >= initial * 2 {
          // Some LinearRaw encoders retain positive highlight headroom
          // beyond the declared precision. Preserve and report such codes,
          // but never reinterpret a negative residual sum as a highlight.
          guard pt == 0 && sum == v && rgb_overrange is Some(count) else {
            raise Invalid("JPEG sample exceeds precision")
          }
          count.val += 1
        }
        out[i] = (v << pt).to_uint16()
      }
    }
  }
  // A pair of adjacent sensor sites often forms one MCU. With predictor
  // 1 each component needs just the last value of its own parity. Keep both
  // registers across the row, initializing from the row above at column 0.
  // lossless_scan has already checked the component order.
  let pair = step == 2 &&
    scan.components.length() == 2 &&
    !scan.grouped &&
    scan.predictor == 1 &&
    pt == 0 &&
    rgb_overrange is None
  let restart_rows = scan.restart_rows
  let mut rst = 0
  for y in 0..<scan.down {
    let first = y == 0 || (restart_rows > 0 && y % restart_rows == 0)
    if first && y != 0 {
      guard self.marker() == 0xd0 + rst else {
        raise Invalid("missing or out-of-sequence JPEG restart")
      }
      rst = (rst + 1) & 7
    }
    if pair {
      let left = scan.components[0].1
      let right = scan.components[1].1
      let stride = scan.across * 2
      let row = y * stride
      let mut a = if first { initial } else { out[row - stride].to_int() }
      let mut b = if first { initial } else { out[row - stride + 1].to_int() }
      for x in 0..<scan.across {
        a = (a + self.difference(left, legacy)) & 0xffff
        b = (b + self.difference(right, legacy)) & 0xffff
        // The combined range check is valid for a power-of-two limit.
        guard (a | b) < initial * 2 else {
          raise Invalid("JPEG sample exceeds precision")
        }
        out[row + 2 * x] = a.to_uint16()
        out[row + 2 * x + 1] = b.to_uint16()
      }
      continue
    }
    if !scan.grouped {
      restore_row(y, scan.across, first, scan.components[:])
      continue
    }
    // T.81 A.2.3–4. Reorder one MCU row in place. Each component uses
    // a dense prefix of its interleaved slots. Ignore edge padding.
    for x in 0..<scan.across {
      for (channel, table) in scan.components {
        let p = self.sampling[channel]
        for row in (y * p.v)..<((y + 1) * p.v) {
          for col in (x * p.h)..<((x + 1) * p.h) {
            let delta = self.difference(table, legacy)
            if row < p.height && col < p.width {
              out[(row * p.width + col) * step + channel] = (delta + 32768).to_uint16()
            }
          }
        }
      }
    }
    for k, component in scan.components {
      let p = self.sampling[component.0]
      let top = y * p.v
      for row in top..<(top + p.v).min(p.height) {
        restore_row(row, p.width, first && row == top, scan.components[k:k + 1])
      }
    }
  }
}

///|
/// A smaller plane occupies the start of its channel. Expanding from
/// bottom right preserves all source samples needed by subsequent pixels.
fn JpegReader::expand_chroma(
  self : JpegReader,
  out : Samples,
  cosited : Bool,
) -> Unit {
  let luma = self.sampling[0]
  let d = if cosited { 0.0 } else { 0.5 }
  for c, p in self.sampling {
    if p.h == luma.h && p.v == luma.v {
      continue
    }
    let read = i => out[i * 3 + c].to_int()
    for y = luma.height - 1; y >= 0; y = y - 1 {
      let v = (y.to_double() + d) * p.v.to_double() / luma.v.to_double() - d
      for x = luma.width - 1; x >= 0; x = x - 1 {
        let u = (x.to_double() + d) * p.h.to_double() / luma.h.to_double() - d
        out[(y * luma.width + x) * 3 + c] = chroma_sample(
          u,
          v,
          p.width,
          p.height,
          read,
        ).to_uint16()
      }
    }
  }
}

///|
// Inspect only the first scan header and segment boundaries. Full entropy
// and any subsequent scans are validated when decoding the sensor plane.
fn check_sof3(
  data : Bytes,
  offset : Int32,
  count : Int32,
  width : Int32,
  height : Int32,
  bits : Int32,
  planes~ : Int32 = 1,
  sector? : Int32,
  shared? : JpegTables,
  chroma? : Chroma,
  issues? : Array[CompatibilityIssue],
) -> Sof3Info raise DngError {
  let jpeg = JpegReader::open(
    data,
    offset,
    count,
    width,
    height,
    bits,
    planes~,
    sector?,
    shared?,
  )
  let first = jpeg.lossless_scan(
    if planes == 3 && chroma is Some(_) {
      width
    } else {
      0
    },
  )
  jpeg.report_sof3(issues)
  {
    precision: jpeg.precision,
    components: jpeg.ids.length(),
    predictor: first.predictor,
    point_transform: first.point,
  }
}

///|
fn JpegReader::report_sof3(
  jpeg : JpegReader,
  issues : Array[CompatibilityIssue]?,
) -> Unit {
  if jpeg.ignored_sof3_fields &&
    issues is Some(notes) &&
    !notes.any(note => note.field == "SOF3") {
    notes.push({
      field: "SOF3",
      message: "ignored nonzero Tq, Se or Ah in lossless JPEG",
    })
  }
}

///|
fn decode_sof3(
  data : Bytes,
  offset : Int32,
  count : Int32,
  width : Int32,
  height : Int32,
  bits : Int32,
  legacy : Bool,
  planes~ : Int32 = 1,
  sector? : Int32,
  shared? : JpegTables,
  rgb_overrange? : Ref[Int32],
  chroma? : Chroma,
  issues? : Array[CompatibilityIssue],
) -> Samples raise DngError {
  let jpeg = JpegReader::open(
    data,
    offset,
    count,
    width,
    height,
    bits,
    planes~,
    sector?,
    shared?,
  )
  let ycbcr_width = if planes == 3 && chroma is Some(_) { width } else { 0 }
  let mut scan = jpeg.lossless_scan(ycbcr_width)
  let out = make_samples(jpeg.samples)
  while true {
    jpeg.decode_scan(scan, out, legacy, rgb_overrange)
    if jpeg.scanned == jpeg.ids.length() {
      break
    }
    scan = jpeg.lossless_scan(ycbcr_width)
  }
  // Some older writers append one stuffed fill byte even if the
  // entropy data already ended on a byte boundary.
  if legacy &&
    jpeg.remaining == 0 &&
    jpeg.data[jpeg.pos:].has_prefix(b"\xff\x00") {
    jpeg.pos += 2
  }
  jpeg.finish(count)
  jpeg.report_sof3(issues)
  if jpeg.precision > bits {
    // Keep a bounded allowance for right-aligned lossless JPEG samples.
    // In an 8-bit Adobe stage 1 image, 256 wraps to black.
    let levels = 1 << bits
    let limit = if bits > 8 && bits < 16 {
      levels + (levels >> 5)
    } else {
      levels
    }
    for i in 0..<out.length() {
      guard out[i].to_int() < limit else {
        raise Invalid("JPEG sample exceeds BitsPerSample range")
      }
    }
  }
  if chroma is Some(k) && ycbcr_width > 0 {
    jpeg.expand_chroma(out, k.cosited)
  }
  out
}

///|
fn JpegReader::finish(
  jpeg : JpegReader,
  count : Int32,
  allow_zero~ : Bool = true,
  preview~ : Bool = false,
) -> Unit raise DngError {
  // Arbitrary sector padding may itself contain FF D9. Trust the marker
  // reached by decoding, and recheck the gap against the original count.
  guard jpeg.marker(allow_zero~) == 0xd9 &&
    // Preview strips can bundle another image (Apple MPF) or padding.
    // Still require the first EOI immediately after the complete scan.
    (
      preview ||
      jpeg.pos == jpeg.data.length() ||
      count - jpeg.pos < jpeg.sector
    ) else {
    raise Invalid("expected JPEG EOI at end of strip or tile")
  }
}
