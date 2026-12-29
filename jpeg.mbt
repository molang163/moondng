// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
using @ljpeg {type JpegHuffman, jpeg_extend}

///|
// The SOF3 codec and DCT reader share marker handling and Huffman tables.
type JpegReader = @ljpeg.JpegReader[DngError]

///|
fn JpegReader::new(
  data : BytesView,
  sector : Int32,
  samples : Int32,
  precision : Int32,
  shared : JpegTables?,
) -> JpegReader {
  JpegReader::start(data, sector, samples, precision, shared.map(t => t.dc), err => {
    match err {
      Invalid(msg) | Truncated(msg) => Invalid(msg)
      Unsupported(msg) | LimitExceeded(msg) => Unsupported(msg)
      InvalidArgument(msg) => InvalidOption(msg)
    }
  })
}

///|
#cfg(target="js")
impl @ljpeg.Output for Samples with fn op_get(self, i) {
  self.at(i)
}

///|
#cfg(target="js")
impl @ljpeg.Output for Samples with fn op_set(self, i, value) {
  self.set(i, value)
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
