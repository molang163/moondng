// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv struct Original {
  source : Bytes
  parts : Array[BytesView]
  mut check : @dng.RawRows?
}

///|
// DCT previews may carry more images after EOI. Only SOF3 needs its
// original sector boundary to make nonzero padding portable.
fn auxiliary_sector(block : BytesView) -> Int32 {
  let sector = @ljpeg.jpeg_alignment(block.start_offset(), block.length())
  guard sector > 1 && !movable_jpeg(block) else { return 1 }
  let reader = @ljpeg.JpegReader::start(block, sector, 0, 12, None, _ => {
    @dng.Invalid("invalid auxiliary JPEG header")
  })
  let marker = reader.frame_marker() catch { _ => return sector }
  if marker == 0xc3 {
    sector
  } else {
    1
  }
}

///|
// JpegReader::open permits nonzero sector padding only at aligned file
// offsets. Moving a DJI strip can break that alignment. At an arbitrary
// offset only a JPEG ending in EOI plus at most 4095 zeroes is portable.
fn movable_jpeg(block : BytesView) -> Bool {
  let n = block.length()
  let mut end = n
  let limit = (n - 4095).max(4)
  while end > limit && block[end - 1] == 0 {
    end -= 1
  }
  if end < 4 || !block[:end].has_suffix(b"\xff\xd9") {
    return false
  }
  // Sector padding can end in a second EOI. If another marker could
  // have ended the scan, leave it to the decoder and re-encode.
  let sector = @ljpeg.jpeg_alignment(block.start_offset(), n)
  if sector == 1 {
    return true
  }
  let first = (n - sector - 1).max(0)
  first >= end - 2 || block[first:end - 2].find(b"\xff\xd9") is None
}

///|
fn Container::movable_blocks(
  self : Container,
  m : @dng.Metadata,
) -> Array[BytesView]? raise @dng.DngError {
  if m.compression == 1 {
    return None
  }
  let tag = if m.tile_count > 0 { 324 } else { 273 }
  guard self.raw.fields.get(tag) is Some(Payloads(parts)) &&
    parts.length() == m.tile_count + m.strip_count else {
    raise @dng.Invalid("missing compressed RAW blocks")
  }
  // The new digest raises DNGVersion to at least 1.4. A 1.0 SOF3
  // stream uses different category-16 differences and end-of-scan fill.
  if m.compression == 7 && version_number(m.version) < 0x01010000 {
    return None
  }
  // A DCT strip can also rely on the old sector boundary. Store the
  // decoded samples losslessly rather than quantizing them a second time.
  if m.compression is (7 | 34892) && !parts.all(movable_jpeg) {
    return None
  }
  Some(parts)
}

///|
// Preserve the source layout even when it isn't a layout our encoders
// produce (e.g. planar strips or right-aligned JPEG XL highlights).
fn start_copy(
  file : Container,
  source : Bytes,
  reader : @dng.RawRows,
  parts : Array[BytesView],
) -> Encoder raise @dng.DngError {
  let m = reader.meta
  let (tw, th) = if m.tile_count > 0 {
    (m.tile_width, m.tile_height)
  } else {
    (m.width, m.rows_per_strip)
  }
  let l : Layout = {
    width: m.width,
    height: m.height,
    planes: m.samples_per_pixel,
    bits: m.bits,
    float: m.sample_format == 3,
    cfa_w: 0,
    cfa_h: 0,
    compression: m.compression,
    predictor: m.predictor,
    tw,
    th,
    across: ceil_div(m.width, tw),
    blocks: parts.length(),
    byte_codes: m.bits == 8 ||
    (m.linearization_entries > 0 && m.linearization_entries <= 256),
  }
  let mask = if m.compression is (34892 | 52546) {
    None
  } else {
    reader.mask_digest()
  }
  let original = Original::{ source, parts, check: None, }
  start({ ..file, mask, }, l, Some(m), original~)
}

///|
/// True when this transcode copies the original compressed main image.
/// The preview, metadata and image digest can still change.
pub fn Encoder::kept_original(self : Encoder) -> Bool {
  self.original is Some(_)
}

///|
/// Emit the next band using the reader returned by transcode. In copy
/// mode the encoder takes blocks directly from its source, so the reader
/// need not advance. Stop when rows_needed() is zero.
pub fn Encoder::pull(
  self : Encoder,
  reader : @dng.RawRows,
) -> Array[Bytes] raise @dng.DngError {
  let rows = self.rows_needed()
  guard !self.closed && rows > 0 else {
    raise @dng.InvalidOption("no more DNG rows expected")
  }
  if self.original is Some(original) {
    return self.copy_blocks(original, rows)
  }
  self.push(reader.read(rows))
}

///|
fn Encoder::copy_blocks(
  self : Encoder,
  original : Original,
  rows : Int32,
  supplied? : @dng.SampleData,
) -> Array[Bytes] raise @dng.DngError {
  self.closed = true
  let l = self.l
  let compressed = l.compression is (34892 | 52546)
  // JPEG XL and lossy JPEG digest their actual payload. Only read
  // samples if push supplied a band to check, or for a pixel digest.
  if !compressed || supplied is Some(_) || original.check is Some(_) {
    let reader = match original.check {
      Some(reader) => reader
      None => {
        let reader = @dng.read_rows(original.source)
        // A caller may switch from pull to push partway through a copy.
        for y = 0; y < self.y; y = y + 256 {
          ignore(reader.read(256))
        }
        original.check = Some(reader)
        reader
      }
    }
    let expected = reader.read(rows)
    if supplied is Some(data) && difference(data, expected) is Some(_) {
      raise @dng.InvalidOption("cannot copy RAW blocks for changed samples")
    }
    if !compressed {
      self.digest.rows(
        expected,
        width=l.width,
        planes=l.planes,
        byte_codes=l.byte_codes,
      )
    }
  }
  self.y += rows
  let chunks = []
  // A planar image stores the remaining planes after the first one.
  let limit = if self.y == l.height {
    l.blocks
  } else {
    ceil_div(self.y, l.th) * l.across
  }
  while self.sizes.length() < limit {
    let part = original.parts[self.sizes.length()]
    if compressed {
      self.digest.block(part)
    }
    self.emit(chunks, part.to_owned())
  }
  if self.y == l.height &&
    l.compression == 34892 &&
    self.file.raw.fields.get(347) is Some(Field(7, n, tables)) &&
    n > 0 {
    self.digest.block(tables)
  }
  self.closed = false
  chunks
}
