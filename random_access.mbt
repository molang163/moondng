// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Keep source addresses unsigned until the read is known to fit in the
// caller's signed file size. The budget covers I/O, not the sparse holes.
priv struct BigSource {
  size : UInt64
  read_at : async (Int64, Int32) -> Bytes
  mut remaining : Int32
  reserved : Array[(UInt64, UInt64)]
}

///|
async fn BigSource::read(
  self : BigSource,
  pos : UInt64,
  length : UInt64,
) -> Bytes {
  guard pos <= self.size && length <= self.size - pos else {
    raise Invalid("BigTIFF range outside file")
  }
  guard length <= self.remaining.to_uint64() else {
    raise Unsupported("BigTIFF needs more than 512 MiB of input")
  }
  let n = length.to_int()
  self.remaining -= n
  let bytes = (self.read_at)(pos.reinterpret_as_int64(), n)
  guard bytes.length() == n else { raise Invalid("short BigTIFF read") }
  bytes
}

///|
// Limit the temporary read buffer even for a single large strip.
async fn BigSource::append(
  self : BigSource,
  out : @buffer.Buffer,
  pos : UInt64,
  length : UInt64,
) -> Unit {
  guard length <= self.remaining.to_uint64() else {
    raise Unsupported("BigTIFF needs more than 512 MiB of input")
  }
  let mut copied = 0UL
  while copied < length {
    let n = (length - copied).min(8388608)
    out.write_bytesview(self.read(pos + copied, n))
    copied += n
  }
}

///|
fn store_tiff_uint(
  bytes : Array[Byte],
  at : Int32,
  value : Int32,
  width : Int32,
  le : Bool,
) -> Unit {
  for i in 0..<width {
    let j = if le { i } else { width - i - 1 }
    bytes[at + j] = (value.to_uint64() >> (8 * i)).to_byte()
  }
}

///|
// Retain directory structure, image fields and DNG metadata. Do not load
// XMP, EXIF, private camera data, ICC profiles or the original RAW archive.
fn big_field_needed(tag : Int32, image : Bool) -> Bool {
  match tag {
    273 | 279 | 324 | 325 | 330 | 513 | 514 => true
    50740 | 50828 | 50831 | 50833 => false
    _ =>
      image &&
      (
        (tag >= 254 && tag <= 339) ||
        tag == 33421 ||
        tag == 33422 ||
        (tag >= 50706 && tag <= 52560)
      )
  }
}

///|
// A compact copy of each IFD uses the normal TIFF field readers. Only the
// pointers to out-of-line values change here. The image block addresses,
// SubIFDs and next-IFD links still refer to their original positions.
async fn BigSource::directory(
  self : BigSource,
  header : Tiff,
  pos : UInt64,
  root : Bool,
  best : Int32,
) -> (Ifd, Int32, UInt64) {
  guard pos >= 16 else { raise Invalid("IFD overlaps BigTIFF header") }
  let prefix = self.read(pos, 8)
  let n = Tiff::{ data: prefix, le: header.le, }.uint64(0)
  guard n <= 4096 else { raise Unsupported("too many TIFF tags") }
  let body = self.read(pos + 8, 20 * n + 8)
  let file = Tiff::{ data: header.data + prefix + body, le: header.le, }
  let dir = file.directory(16, true)
  let next = file.uint64(dir.end - 8)
  self.reserved.push((pos, pos + 16 + 20 * n))
  let area = dir.raw_area()
  let bytes = file.data.to_array()
  let extra = @buffer.Buffer()
  for tag, at in dir.entries {
    let width = tiff_type_size(file.short(at + 2), true)
    let count = dir.entry_count(at)
    if width == 0 || count <= (8 / width).to_uint64() {
      continue
    }
    match tag {
      330 if count > 64 => raise Unsupported("too many SubIFDs")
      273 | 279 | 324 | 325 | 513 | 514 if count > 1_000_000 =>
        raise Unsupported("too many BigTIFF blocks")
      _ => ()
    }
    let start = file.uint64(at + 12)
    guard start >= 16 &&
      start <= self.size &&
      count <= (self.size - start) / width.to_uint64() else {
      raise Invalid("tag \{tag} outside file")
    }
    let length = count * width.to_uint64()
    self.reserved.push((start, start + length))
    let address = if big_field_needed(tag, root || area > best) {
      let compact = bytes.length() + extra.length()
      self.append(extra, start, length)
      compact
    } else {
      0
    }
    store_tiff_uint(bytes, at + 12, address, 8, file.le)
  }
  let compact = Tiff::{
    data: Bytes::from_array(bytes) + extra.to_bytes(),
    le: file.le,
  }
  ({ ..dir, file: compact, }, area, next)
}

///|
fn Ifd::addresses(
  self : Ifd,
  tag : Int32,
  max : Int32,
) -> Array[UInt64] raise DngError {
  let types = if tag == 330 { [4, 13, 16, 18] } else { self.int_types(tag) }
  let (kind, n, pos) = self.field(tag, types)
  guard n <= max else { raise Unsupported("too many entries for tag \{tag}") }
  Array::makei(n, i => {
    match kind {
      3 => self.file.short(pos + 2 * i).to_uint64()
      4 | 13 => self.file.word(pos + 4 * i).reinterpret_as_uint().to_uint64()
      _ => self.file.uint64(pos + 8 * i)
    }
  })
}

///|
fn BigSource::blocks(
  self : BigSource,
  dir : Ifd,
  a : Int32,
  b : Int32,
  limit : Int32,
) -> (Array[UInt64], Array[UInt64]) raise DngError {
  let offsets = dir.addresses(a, limit)
  let counts = dir.addresses(b, limit)
  guard counts.length() == offsets.length() else {
    raise Invalid("mismatched BigTIFF offsets and counts")
  }
  for i, pos in offsets {
    guard pos >= 16 && pos <= self.size && counts[i] <= self.size - pos else {
      raise Invalid("BigTIFF block outside file")
    }
  }
  (offsets, counts)
}

///|
async fn BigSource::scan(self : BigSource) -> (Ifd, Ifd, Int64) {
  let (header, big) = tiff_header(self.read(0, 16))
  guard big else { raise Unsupported("random access requires BigTIFF") }
  let queue = [header.uint64(8)]
  let mut root = None
  let mut best = None
  let mut area = 0
  for i = 0; i < queue.length(); i = i + 1 {
    let (dir, candidate, next) = self.directory(header, queue[i], i == 0, area)
    if i == 0 {
      guard dir.entries.contains(50706) else {
        raise Invalid("missing DNGVersion")
      }
      root = Some(dir)
    }
    if candidate > area {
      area = candidate
      best = Some((dir, queue[i]))
    } else if candidate == 0 {
      for (a, b) in [(273, 279), (324, 325), (513, 514)] {
        if dir.entries.contains(a) && dir.entries.contains(b) {
          let (offsets, counts) = self.blocks(
            dir,
            a,
            b,
            1_000_000 - self.reserved.length(),
          )
          for j, start in offsets {
            if counts[j] != 0 {
              self.reserved.push((start, start + counts[j]))
            }
          }
        }
      }
    }
    let children = [next]
    if dir.entries.contains(330) {
      for child in dir.addresses(330, 64) {
        children.push(child)
      }
    }
    for ptr in children {
      if ptr == 0 {
        continue
      }
      guard !queue.contains(ptr) else {
        raise Invalid("repeated or cyclic IFD")
      }
      guard queue.length() < 64 else { raise Unsupported("too many IFDs") }
      queue.push(ptr)
    }
  }
  guard root is Some(first) && best is Some((raw, position)) else {
    raise Unsupported("no full-resolution CFA image or LinearRaw image")
  }
  (first, raw, position.reinterpret_as_int64())
}

///|
// Validate the original (possibly discontiguous) ranges before copying
// any sensor bytes. After compaction the original overlaps would be lost.
async fn BigSource::load(self : BigSource, raw : Ifd) -> (Ifd, Array[UInt64]) {
  let tag = if raw.entries.contains(324) { 324 } else { 273 }
  let (offsets, counts) = self.blocks(
    raw,
    tag,
    if tag == 324 {
      325
    } else {
      279
    },
    1_000_000,
  )
  let n = offsets.length()
  // A writer may count only the active columns of a single 16-bit strip.
  // Check the real EOF and extend the range *before* overlap and I/O
  // checks. Keep the declared count in the IFD for the shared layout reader.
  if tag == 273 &&
    n == 1 &&
    raw.entries.contains(50829) &&
    raw.scalar(277, default=1) == 1 &&
    raw.scalar(259, default=1) == 1 &&
    raw.scalar(258) == 16 {
    let width = raw.scalar(256)
    let height = raw.scalar(257)
    let (active, _, _, _) = raw.geometry(width, height)
    let to_eof = self.size - offsets[0]
    if short_active_strip(width, height, active, counts[0], to_eof) {
      counts[0] = to_eof
    }
  }
  let order = Array::makei(n, i => i)
  if !offsets.is_sorted() {
    order.sort_by_key(i => offsets[i])
  }
  self.reserved.sort_by_key(range => range.0)
  let mut end = 0UL
  let mut index = 0
  let mut total = 0UL
  for i in order {
    let pos = offsets[i]
    guard counts[i] != 0 && pos >= end else {
      raise Invalid("empty or overlapping BigTIFF blocks")
    }
    end = pos + counts[i]
    while index < self.reserved.length() && self.reserved[index].1 <= pos {
      index += 1
    }
    guard index == self.reserved.length() || end <= self.reserved[index].0 else {
      raise Invalid("BigTIFF block overlaps TIFF metadata or a preview")
    }
    total += counts[i]
  }
  guard total <= self.remaining.to_uint64() else {
    raise Unsupported("BigTIFF needs more than 512 MiB of input")
  }
  // Store the packed block positions as LONG8 even when the original
  // tag was SHORT or LONG. The existing layout checker sees normal TIFF.
  let directory = raw.file.data[:raw.end].to_owned().to_array()
  let at = raw.entries[tag]
  let le = raw.file.le
  store_tiff_uint(directory, at + 2, 16, 2, le)
  store_tiff_uint(directory, at + 12, raw.file.data.length(), 8, le)
  let prefix = raw.file.data.length() + (if n > 1 { 8 * n } else { 0 })
  let packed = @buffer.Buffer(capacity=prefix + total.to_int())
  packed.write_bytesview(Bytes::from_array(directory))
  packed.write_bytesview(raw.file.data[raw.end:])
  if n > 1 {
    let mut address = prefix.to_uint64()
    for size in counts {
      if le {
        packed.write_uint64_le(address)
      } else {
        packed.write_uint64_be(address)
      }
      address += size
    }
  }
  // Merge adjacent rows into bounded reads instead of issuing one
  // system call per line on phones storing thousands of strips.
  let mut i = 0
  while i < n {
    let pos = offsets[i]
    let mut length = counts[i]
    i += 1
    while i < n && offsets[i] == pos + length {
      length += counts[i]
      i += 1
    }
    self.append(packed, pos, length)
  }
  ({ ..raw, file: { data: packed.to_bytes(), le, }, }, offsets)
}

///|
async fn parse_big(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
) -> (Parsed, Bytes) {
  guard size >= 16 else { raise Invalid("truncated BigTIFF header") }
  let source = BigSource::{
    size: size.reinterpret_as_uint64(),
    read_at,
    remaining: 536870912,
    reserved: [],
  }
  let (root, raw, source_offset) = source.scan()
  let (image, source_offsets) = source.load(raw)
  (
    parse_ifds(root, image, [], source_offset~, source_offsets~),
    image.file.data,
  )
}

///|
/// Inspect a BigTIFF DNG via exact random reads at file-relative positions.
/// At most 512 MiB of directory data and main-image blocks may be read.
pub async fn inspect_dng_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
) -> Metadata {
  let (parsed, _) = parse_big(size, read_at)
  parsed.meta
}

///|
/// Decode a BigTIFF DNG without reading previews or sparse gaps.
/// The callback must return exactly the requested number of bytes.
pub async fn decode_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
) -> RawImage {
  let (parsed, bytes) = parse_big(size, read_at)
  parsed.decode_image(bytes)
}
