// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Keep source addresses unsigned until the read is known to fit in the
// caller's signed file size. The budget covers I/O, not the sparse holes.
priv struct BigSource {
  size : UInt64
  read_at : async (Int64, Int32) -> Bytes
  mut read_failed : Bool
  mut remaining : Int32
  mut profile_budget : UInt64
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
  // A failed callback, even one raising DngError, must propagate when the
  // caller is loading an optional directory.
  errdefer {
    self.read_failed = true
  }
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
// Keep only the capture fields used by info. Large packets, including
// MakerNotes, XMP and embedded originals, are read on demand.
fn capture_field(tag : Int32) -> Bool {
  match tag {
    1
    | 2
    | 3
    | 4
    | 5
    | 6
    | 9
    | 29
    | 270
    | 305
    | 306
    | 315
    | 33432
    | 33434
    | 33437
    | 33723
    | 34855
    | 34864
    | 34865
    | 34866
    | 34867
    | 36867
    | 36881
    | 37377
    | 37378
    | 37380
    | 37383
    | 37385
    | 37386
    | 41989
    | 42033
    | 42034
    | 42035
    | 42036
    | 42037 => true
    _ => false
  }
}

///|
fn big_field_needed(
  tag : Int32,
  image : Bool,
  root : Bool,
  auxiliary : Bool,
) -> Bool {
  match tag {
    273 | 279 | 324 | 325 | 330 | 513 | 514 => true
    50740 | 50828 => false
    50831 | 50832 | 50833 | 50834 | 50933 => root
    347 => image || auxiliary
    529 | 530 | 531 | 532 | 34675 | 52526 | 52528 | 52536 => auxiliary
    _ =>
      (image || auxiliary) &&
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
  root~ : Bool = false,
  best~ : Int32 = 0,
  base~ : UInt64 = 0UL,
  metadata~ : Bool = false,
) -> (Ifd, Int32, UInt64) {
  guard pos >= 16 else { raise Invalid("IFD overlaps BigTIFF header") }
  // Embedded CR profiles keep classic TIFF widths and their own byte
  // order. Compact the IFD right after its header even if there was a gap.
  let big = base == 0
  let (prefix_size, stride, inline) = if big {
    (8UL, 20UL, 8)
  } else {
    (2UL, 12UL, 4)
  }
  let prefix = self.read(pos, prefix_size)
  let count = Tiff::{ data: prefix, le: header.le, }
  let n = if big { count.uint64(0) } else { count.short(0).to_uint64() }
  guard n <= 4096 else { raise Unsupported("too many TIFF tags") }
  let length = stride * n + inline.to_uint64()
  let body = self.read(pos + prefix_size, length)
  let file = Tiff::{ data: header.data + prefix + body, le: header.le, }
  let dir = file.directory(header.data.length(), big)
  guard big || dir.next == 0 else {
    raise Invalid("unexpected chained camera profile IFD")
  }
  let next = if big { file.uint64(dir.end - 8) } else { 0UL }
  let end = pos + prefix_size + length
  self.reserved.push((pos, end))
  let area = if big && !metadata { dir.raw_area() } else { 0 }
  let auxiliary = big &&
    !metadata &&
    area == 0 &&
    image_role(dir.scalar(254, default=0)) is Some(_)
  let bytes = file.data.to_array()
  let extra = @buffer.Buffer()
  for at in dir.all_slots() {
    let tag = file.short(at)
    let kind = file.short(at + 2)
    let width = tiff_type_size(kind, big)
    let count = dir.entry_count(at)
    if width == 0 || count <= (inline / width).to_uint64() {
      continue
    }
    if big && directory_pointer(tag, kind) && count > 64 {
      raise Unsupported("too many metadata IFD pointers")
    }
    match tag {
      50933 if root && count > 63 =>
        raise Unsupported("too many embedded camera profiles")
      330 if count > 64 => raise Unsupported("too many SubIFDs")
      273 | 279 | 324 | 325 | 513 | 514 if count > 1_000_000 =>
        raise Unsupported("too many BigTIFF blocks")
      _ => ()
    }
    let slot = at + 4 + inline
    let relative = if big {
      file.uint64(slot)
    } else {
      file.word(slot).reinterpret_as_uint().to_uint64()
    }
    let start = base + relative
    guard relative >= header.data.length().to_uint64() &&
      start <= self.size &&
      count <= (self.size - start) / width.to_uint64() else {
      raise Invalid("tag \{tag} outside file")
    }
    let length = count * width.to_uint64()
    self.reserved.push((start, start + length))
    // Check the original addresses, even for values we won't copy.
    if root &&
      next >= start &&
      next < start + length &&
      (next < pos || next >= end) &&
      numeric_payload(kind) {
      dir.next_in_value = true
    }
    if dir.stored[tag] != at {
      continue
    }
    let address = if (big && directory_pointer(tag, kind)) ||
      ((metadata || root) && capture_field(tag)) ||
      (
        !metadata &&
        big_field_needed(tag, !big || root || area > best, root, auxiliary)
      ) {
      if (root || !big) && profile_table_tags.contains(tag) {
        guard length <= self.profile_budget else {
          raise Unsupported("camera profile tables exceed 128 MiB")
        }
        self.profile_budget -= length
      }
      let compact = bytes.length() + extra.length()
      self.append(extra, start, length)
      compact
    } else {
      0
    }
    store_tiff_uint(bytes, slot, address, inline, file.le)
  }
  let compact = Tiff::{
    data: Bytes::from_array(bytes) + extra.to_bytes(),
    le: file.le,
  }
  let dir = { ..dir, file: compact, position: pos.reinterpret_as_int64(), }
  (dir, area, next)
}

///|
fn Ifd::addresses(
  self : Ifd,
  tag : Int32,
  max : Int32,
) -> Array[UInt64] raise DngError {
  let types = if tag is (273 | 279 | 324 | 325 | 513 | 514) {
    self.int_types(tag)
  } else if self.big {
    [4, 13, 16, 18]
  } else {
    [4, 13]
  }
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
async fn BigSource::scan(self : BigSource, other : Array[Ifd]) -> (Ifd, Ifd) {
  let (header, big) = tiff_header(self.read(0, 16))
  guard big else { raise Unsupported("random access requires BigTIFF") }
  let queue = [header.uint64(8)]
  let mut root = None
  let mut best = None
  let mut area = 0
  for i = 0; i < queue.length(); i = i + 1 {
    let (dir, candidate, next) = self.directory(
      header,
      queue[i],
      root=i == 0,
      best=area,
    )
    if i == 0 {
      guard dir.entries.contains(50706) else {
        raise Invalid("missing DNGVersion")
      }
      root = Some(dir)
    }
    if candidate > area {
      area = candidate
      best = Some(dir)
    } else if candidate == 0 {
      other.push(dir)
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
    if dir.next_in_value {
      dir.check_next_conflict(self.read(next, 16), next, self.size)
      children[0] = 0
    }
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
  guard root is Some(first) && best is Some(raw) else {
    raise Unsupported("no full-resolution CFA image or LinearRaw image")
  }
  (first, raw)
}

///|
// Validate the original (possibly discontiguous) ranges before copying
// any sensor bytes. After compaction the original overlaps would be lost.
async fn BigSource::load(
  self : BigSource,
  raw : Ifd,
  auxiliary~ : Bool = false,
) -> (Ifd, Array[UInt64]) {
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
  if !auxiliary &&
    tag == 273 &&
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
    // scan reserved every non-raw block. Skip exactly this image's own
    // reservation. Any earlier, later or identical alias still conflicts.
    if auxiliary {
      guard index < self.reserved.length() && self.reserved[index] == (pos, end) else {
        raise Invalid(
          "BigTIFF auxiliary image overlaps TIFF metadata or a preview",
        )
      }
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
fn BigSource::new(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
) -> BigSource raise DngError {
  guard size >= 16 else { raise Invalid("truncated BigTIFF header") }
  BigSource::{
    size: size.reinterpret_as_uint64(),
    read_at,
    read_failed: false,
    remaining: 536870912,
    profile_budget: 134217728UL,
    reserved: [],
  }
}

///|
async fn BigSource::tag_index(self : BigSource) -> TagIndex {
  let other = []
  let (root, raw) = self.scan(other)
  let index = TagIndex::new(root, raw, other)
  let queue = index.start()
  let header = Tiff::{ data: root.file.data[:16].to_owned(), le: root.file.le, }
  for i = 0; i < queue.length(); i = i + 1 {
    let (name, pos) = queue[i]
    let (dir, _, _) = self.directory(header, pos, metadata=true)
    index.add(name, dir, queue)
  }
  index
}

///|
/// List the BigTIFF fields without fetching image blocks or archives.
/// Supply the file size in bytes and an exact reader taking a byte offset
/// and length. Read errors propagate and invalid input raises DngError.
///
/// ```mbt check
/// async test {
///   let file = example_dng()
///   let tags = @moondng.list_tags_at(file.length().to_int64(), (pos, n) => {
///     file[pos.to_int():pos.to_int() + n].to_owned()
///   })
///   assert_true(tags.any(t => t.directory == "ifd0" && t.tag == 50706))
/// }
/// ```
pub async fn list_tags_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
) -> Array[TagInfo] {
  BigSource::new(size, read_at).tag_index().list()
}

///|
async fn BigSource::tag_value(
  self : BigSource,
  dir : Ifd,
  at : Int32,
  limit~ : UInt64 = 0xffff_ffff_ffff_ffffUL,
) -> Bytes {
  let width = tiff_type_size(dir.file.short(at + 2), true)
  guard width > 0 else { raise Unsupported("unknown TIFF field type") }
  let count = dir.entry_count(at)
  guard count <= self.size / width.to_uint64() else {
    raise Invalid("tag outside file")
  }
  let length = count * width.to_uint64()
  if length <= 8 {
    return dir.file.data[at + 12:at + 12 + length.to_int()].to_owned()
  }
  // The compact IFD relocates offsets. Fetch the original slot to read
  // exactly one requested field, even when the block was deliberately skipped.
  let slot = dir.position.reinterpret_as_uint64() +
    (at + 12 - dir.offset).to_uint64()
  let value = Tiff::{ data: self.read(slot, 8), le: dir.file.le, }
  self.read(value.uint64(0), length.min(limit))
}

///|
/// Fetch one BigTIFF field in file byte order. The size, callback offset
/// and requested length are in bytes. Raises DngError for a missing or
/// invalid field and propagates reader errors.
///
/// ```mbt check
/// async test {
///   let file = example_dng()
///   let version = @moondng.tag_bytes_at(
///     file.length().to_int64(),
///     (pos, n) => file[pos.to_int():pos.to_int() + n].to_owned(),
///     "ifd0",
///     50706,
///   )
///   assert_eq(version, b"\x01\x07\x00\x00")
/// }
/// ```
pub async fn tag_bytes_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
  directory : String,
  tag : Int32,
) -> Bytes {
  let source = BigSource::new(size, read_at)
  let (dir, at) = source.tag_index().lookup(directory, tag)
  source.tag_value(dir, at)
}

///|
async fn open_big(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
) -> (BigSource, DngFile) {
  let source = BigSource::new(size, read_at)
  let index = source.tag_index()
  (source, source.parse_image(index))
}

///|
async fn BigSource::extra_profile(source : BigSource, base : UInt64) -> Ifd {
  let (header, relative) = profile_header(source.read(base, 8), 0)
  source.reserved.push((base, base + 8))
  let (dir, _, _) = source.directory(header, base + relative, base~)
  dir
}

///|
async fn BigSource::parse_image(
  source : BigSource,
  index : TagIndex,
) -> DngFile {
  let { root, raw, other, .. } = index
  let extra = []
  let issues = []
  for base in root.profile_offsets(issues) {
    let dir = source.extra_profile(base) catch {
      DngError::Invalid(_) if !source.read_failed => {
        ignored_profile(issues, base)
        continue
      }
      e => raise e
    }
    extra.push(dir)
  }
  source.reserved.sort_by_key(range => range.0)
  let (image, source_offsets) = source.load(raw)
  let owner = if root.entries.get(50740) is Some(at) &&
    root.file.short(at + 2) == 1 {
    private_owner(source.tag_value(root, at, limit=256))
  } else {
    None
  }
  let capture = index.capture(issues, compact=true, owner?)
  let parsed = parse_ifds(
    root,
    image,
    [],
    extra~,
    other~,
    source_offsets~,
    capture~,
  )
  parsed.meta.compatibility.issues.append(issues)
  { root, raw: image, other, extra, reserved: [], main: parsed, }
}

///|
async fn BigSource::masks(
  source : BigSource,
  other : Array[Ifd],
  parsed : Parsed,
) -> Array[SemanticMask] {
  let names = parsed.mask_names()
  let loaded = []
  let offsets = Map([])
  if !names.is_empty() {
    for dir in other {
      if dir.scalar(254, default=0) == 65540 && names.contains(dir.text(52526)) {
        let (mask, original) = source.load(dir, auxiliary=true)
        offsets[loaded.length()] = original
        loaded.push(mask)
      }
    }
  }
  semantic_masks(loaded, names, parsed, source_offsets=offsets)
}

///|
/// Read BigTIFF metadata with a file size and exact ranges in bytes.
/// Read errors propagate. Invalid or unsupported input, including reads
/// over the 512 MiB input budget, raises DngError.
///
/// ```mbt check
/// async test {
///   let file = example_dng()
///   let meta = @moondng.inspect_dng_at(file.length().to_int64(), (pos, n) => {
///     file[pos.to_int():pos.to_int() + n].to_owned()
///   })
///   assert_eq((meta.width, meta.height), (4, 4))
/// }
/// ```
pub async fn inspect_dng_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
) -> Metadata {
  let (_, file) = open_big(size, read_at)
  file.main.meta
}

///|
/// Decode the main BigTIFF image without reading previews or sparse
/// gaps. Supply the file size in bytes and return exactly the requested
/// bytes at each offset. Read errors propagate and short reads or
/// unsupported data raise DngError.
///
/// ```mbt check
/// async test {
///   let file = example_dng()
///   let raw = @moondng.decode_at(file.length().to_int64(), (pos, n) => {
///     file[pos.to_int():pos.to_int() + n].to_owned()
///   })
///   assert_eq(raw.value_at(3, 0), Some(128.0))
/// }
/// ```
pub async fn decode_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
) -> RawImage {
  let (source, file) = open_big(size, read_at)
  let masks = source.masks(file.other, file.main)
  { ..file.main, masks, }.decode_image(file.raw.file.data)
}
