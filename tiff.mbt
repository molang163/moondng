// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
const MAX_IMAGE_SIDE : Int32 = 100_000

///|
const MAX_IMAGE_PIXELS : Int32 = 256_000_000

///|
// Raw samples can expand to four bytes each, even for packed input.
// Bound the whole image and each padded block before multiplying by depth.
const MAX_IMAGE_SAMPLES : Int32 = 512_000_000

///|
fn fits_image_size(w : Int32, h : Int32) -> Bool {
  w > 0 &&
  h > 0 &&
  w <= MAX_IMAGE_SIDE &&
  h <= MAX_IMAGE_SIDE &&
  w <= MAX_IMAGE_PIXELS / h
}

///|
priv struct Tiff {
  data : Bytes
  le : Bool
}

///|
// The header, directory or field enclosing a read is checked as a whole.
fn Tiff::short(self : Tiff, at : Int32) -> Int32 {
  let a = self.data[at].to_int()
  let b = self.data[at + 1].to_int()
  if self.le {
    a | (b << 8)
  } else {
    (a << 8) | b
  }
}

///|
fn Tiff::word(self : Tiff, at : Int32) -> Int32 {
  let a = self.short(at)
  let b = self.short(at + 2)
  if self.le {
    a | (b << 16)
  } else {
    (a << 16) | b
  }
}

///|
fn Tiff::uint64(self : Tiff, pos : Int32) -> UInt64 {
  let a = self.word(pos).reinterpret_as_uint().to_uint64()
  let b = self.word(pos + 4).reinterpret_as_uint().to_uint64()
  if self.le {
    (b << 32) | a
  } else {
    (a << 32) | b
  }
}

///|
// A Bytes index is signed 32-bit. Map unrepresentable BigTIFF offsets
// and byte counts to an invalid index before any narrowing conversion.
fn Tiff::index(self : Tiff, pos : Int32, wide : Bool) -> Int32 {
  if !wide {
    return self.word(pos)
  }
  let value = self.uint64(pos)
  if value <= self.data.length().to_uint64() {
    value.to_int()
  } else {
    -1
  }
}

///|
// TIFF fields follow the file order. Opcode readers pass a big-endian
// view because DNG opcode headers and payloads use network byte order.
fn Tiff::real64(self : Tiff, pos : Int32) -> Double raise DngError {
  let v = self.uint64(pos).reinterpret_as_double()
  guard v.is_finite() else { raise Invalid("non-finite DOUBLE parameter") }
  v
}

///|
priv struct Ifd {
  file : Tiff
  big : Bool
  base : Int32
  offset : Int32
  // Original file position, preserved when a large IFD is relocated.
  position : Int64
  end : Int32
  // Keep the physical tag index for list_tags/tag_bytes. Decoders use
  // entries, where a count of zero is equivalent to a missing field.
  stored : Map[Int32, Int32]
  entries : Map[Int32, Int32]
  // Readers use the last entry. All payloads still occupy file space.
  shadowed : Array[Int32]
  next : Int32
  mut next_in_value : Bool
  mut auxiliary_issue : String?
  mut nv21_bytes : Int32
}

///|
// DNG 1.7.1 pp. 18–19. A BigTIFF directory has an eight-byte tag
// count, twenty bytes per tag, then an eight-byte next-IFD link.
fn Tiff::directory(
  self : Tiff,
  offset : Int32,
  big : Bool,
  base~ : Int32 = 0,
  image~ : Bool = false,
) -> Ifd raise DngError {
  let (prefix, stride, tail) = if big { (8, 20, 8) } else { (2, 12, 4) }
  guard offset >= base &&
    offset - base >= 2 * tail &&
    offset <= self.data.length() - prefix - tail else {
    raise Invalid("IFD offset outside file")
  }
  let count = if big {
    self.uint64(offset)
  } else {
    self.short(offset).to_uint64()
  }
  guard count <= 4096 else { raise Unsupported("too many TIFF tags") }
  let first = offset + prefix
  let entries = Map([])
  let shadowed = []
  let mut n = 0
  while n < count.to_int() {
    let at = first + stride * n
    // Some cameras count the zero NextIFD as an entry. Never read
    // following image bytes as more tags (DNG SDK, ParseIFD).
    if image && !big && self.word(at) == 0 {
      break
    }
    guard at <= self.data.length() - tail - stride else {
      raise Invalid("truncated TIFF directory")
    }
    n += 1
    let tag = self.short(at)
    if entries.get(tag) is Some(previous) {
      shadowed.push(previous)
    }
    entries[tag] = at
  }
  let link = first + stride * n
  let dir : Ifd = {
    file: self,
    big,
    base,
    offset,
    position: offset.to_int64(),
    end: link + tail,
    stored: entries,
    entries,
    shadowed,
    next: self.index(link, big),
    next_in_value: false,
    auxiliary_issue: None,
    nv21_bytes: 0,
  }
  if n < count.to_int() {
    guard image_role(dir.scalar(254, default=0)) is Some(_) else {
      raise Invalid("truncated TIFF directory")
    }
    dir.auxiliary_issue = Some("overstated IFD count, stopped at zero next-IFD")
  }
  // Filter after resolving duplicates so an empty last entry never
  // resurrects an earlier value. Required reads still fail when absent.
  if entries.values().any(at => dir.entry_count(at) == 0) {
    { ..dir, entries: entries.filter((_, at) => dir.entry_count(at) > 0), }
  } else {
    dir
  }
}

///|
fn Ifd::all_slots(self : Ifd) -> Iter[Int32] {
  self.stored.values().concat(self.shadowed.iter())
}

///|
fn Ifd::entry_count(self : Ifd, at : Int32) -> UInt64 {
  if self.big {
    self.file.uint64(at + 4)
  } else {
    self.file.word(at + 4).reinterpret_as_uint().to_uint64()
  }
}

///|
fn tiff_type_size(kind : Int32, big : Bool) -> Int32 {
  match kind {
    1 | 2 | 6 | 7 => 1
    3 | 8 => 2
    4 | 9 | 11 | 13 => 4
    5 | 10 | 12 => 8
    16 | 17 | 18 if big => 8 // LONG8, SLONG8, IFD8
    _ => 0
  }
}

///|
// Resolve a field the same way for consumers and for overlap checks.
// Up to one offset's worth of data is stored directly in the entry.
fn Ifd::payload(self : Ifd, at : Int32, kind : Int32) -> (Int32, Int32, Int32)? {
  let size = tiff_type_size(kind, self.big)
  guard size > 0 else { return None }
  let count = self.entry_count(at)
  let limit = self.file.data.length()
  guard count > 0 && count <= (limit / size).to_uint64() else { return None }
  let n = count.to_int()
  let bytes = n * size
  let width = if self.big { 8 } else { 4 }
  let slot = at + 4 + width
  let start = if bytes <= width {
    slot
  } else {
    let relative = self.file.index(slot, self.big)
    guard relative >= 2 * width && relative <= limit - self.base else {
      return None
    }
    self.base + relative
  }
  guard start >= 2 * width && start <= limit - bytes else { return None }
  Some((n, start, bytes))
}

///|
fn Ifd::field(
  self : Ifd,
  tag : Int32,
  types : Array[Int32],
  count? : Int32,
) -> (Int32, Int32, Int32) raise DngError {
  guard self.entries.get(tag) is Some(at) else {
    raise Invalid("missing TIFF tag \{tag}")
  }
  let kind = self.file.short(at + 2)
  guard types.contains(kind) else {
    raise Invalid("invalid type for tag \{tag}")
  }
  guard self.payload(at, kind) is Some((n, start, _)) else {
    raise Invalid("tag \{tag} outside file or empty")
  }
  guard count.unwrap_or(n) == n else {
    raise Invalid("invalid count for tag \{tag}")
  }
  (kind, n, start)
}

///|
// Only storage offsets and byte counts gain LONG8 as an alternative
// to SHORT and LONG. Keep the original types for dimensions and flags.
fn Ifd::int_types(self : Ifd, tag : Int32) -> Array[Int32] {
  match tag {
    254 => [3, 4, 9] // HDRMerge stores nonnegative NewSubfileType as SLONG.
    273 | 279 | 324 | 325 | 513 | 514 if self.big => [3, 4, 16]
    _ => [3, 4]
  }
}

///|
fn Ifd::ints(
  self : Ifd,
  tag : Int32,
  count : Int32,
  types? : Array[Int32],
) -> Array[Int32] raise DngError {
  let (kind, _, pos) = self.field(
    tag,
    types.unwrap_or(self.int_types(tag)),
    count~,
  )
  Array::makei(count, i => {
    match kind {
      1 => self.file.data[pos + i].to_int()
      3 => self.file.short(pos + 2 * i)
      _ => {
        let wide = kind == 16 || kind == 18
        let v = self.file.index(pos + (if wide { 8 } else { 4 }) * i, wide)
        guard v >= 0 else { raise Invalid("tag \{tag} out of range") }
        v
      }
    }
  })
}

///|
fn Ifd::scalar(
  self : Ifd,
  tag : Int32,
  default? : Int32,
) -> Int32 raise DngError {
  if !self.entries.contains(tag) && default is Some(value) {
    return value
  }
  self.ints(tag, 1)[0]
}

///|
fn Ifd::numbers(
  self : Ifd,
  tag : Int32,
  count : Int32,
  types : Array[Int32],
  default~ : Array[Double] = [],
  recover? : (String, Array[CompatibilityIssue]),
  first~ : Bool = false,
) -> Array[Double] raise DngError {
  if !self.entries.contains(tag) {
    return default
  }
  let (kind, n, pos) = self.field(tag, types)
  guard n == count || (first && count == 1) else {
    raise Invalid("invalid count for tag \{tag}")
  }
  let mut reported = false
  Array::makei(count, i => {
    match kind {
      1 => self.file.data[pos + i].to_int().to_double()
      3 => self.file.short(pos + 2 * i).to_double()
      4 | 13 => self.file.word(pos + 4 * i).reinterpret_as_uint().to_double()
      6 => (self.file.data[pos + i].to_int() << 24 >> 24).to_double()
      8 => (self.file.short(pos + 2 * i) << 16 >> 16).to_double()
      9 => self.file.word(pos + 4 * i).to_double()
      11 => {
        let x = Float::reinterpret_from_int(self.file.word(pos + 4 * i)).to_double()
        guard x.is_finite() else { raise Invalid("non-finite FLOAT parameter") }
        x
      }
      12 => self.file.real64(pos + 8 * i)
      16 | 18 => self.file.uint64(pos + 8 * i).to_double()
      17 => self.file.uint64(pos + 8 * i).reinterpret_as_int64().to_double()
      _ => {
        let a = self.file.word(pos + 8 * i)
        let b = self.file.word(pos + 8 * i + 4)
        if b == 0 {
          // Only callers with a defined fallback opt in. Keep the other
          // components, and report the field once even for a long delta row.
          guard recover is Some((field, issues)) else {
            raise Invalid("zero denominator in tag \{tag}")
          }
          if !reported {
            issues.push({
              field,
              message: if default.is_empty() {
                "zero denominator, treating affected entries as zero"
              } else {
                "zero denominator, using the default for affected entries"
              },
            })
            reported = true
          }
          default.get(i).unwrap_or(0.0)
        } else if kind == 5 {
          a.reinterpret_as_uint().to_double() /
          b.reinterpret_as_uint().to_double()
        } else {
          a.to_double() / b.to_double()
        }
      }
    }
  })
}

///|
fn Ifd::text(
  self : Ifd,
  tag : Int32,
  multiple~ : Bool = false,
) -> String raise DngError {
  if !self.entries.contains(tag) {
    return ""
  }
  let (_, n, pos) = self.field(tag, [1, 2])
  guard n <= 65536 else { raise Unsupported("tag \{tag} string too long") }
  let bytes = self.file.data[pos:pos + n]
  let end = if multiple { n } else { bytes.find(b"\x00").unwrap_or(n) }
  @utf8.decode(bytes[:end], ignore_bom=false) catch {
    _ => raise Invalid("invalid UTF-8 in tag \{tag}")
  }
}

///|
// The Redmi Note points NextIFD into ForwardMatrix2. Only fixed-width
// numeric values establish a conflict. Opaque packets may embed directories.
fn numeric_payload(kind : Int32) -> Bool {
  kind is (3 | 4 | 5 | 8 | 9 | 10 | 11 | 12 | 16 | 17)
}

///|
// A bad tag count can cover a real, larger main image. Only discard a
// conflicting link if it cannot describe a directory or lead to another one.
fn Ifd::check_next_conflict(
  self : Ifd,
  probe : Bytes,
  next : UInt64,
  size : UInt64,
) -> Unit raise DngError {
  let head = Tiff::{ data: probe, le: self.file.le, }
  let n = if self.big { head.uint64(0) } else { head.short(0).to_uint64() }
  if n == 0 {
    let tail = if self.big {
      head.uint64(8)
    } else {
      head.word(2).reinterpret_as_uint().to_uint64()
    }
    if tail == 0 || tail >= size {
      return
    }
  } else if n > 4096 {
    // An unsupported count alone does not prove the pointer is garbage.
    // On the Redmi the alleged 65535 entries would run into the RAW strip.
    let mut limit = size
    for (offsets, counts) in [(273, 279), (324, 325)] {
      guard self.entries.get(offsets) is Some(a) &&
        self.entry_count(a) == 1 &&
        self.entries.get(counts) is Some(b) &&
        self.entry_count(b) == 1 else {
        continue
      }
      let start = self.addresses(offsets, 1)[0]
      let length = self.addresses(counts, 1)[0]
      if start > next && start < limit && length > 0 && length <= size - start {
        limit = start
      }
    }
    let stride = if self.big { 20UL } else { 12UL }
    let header = probe.length().to_uint64()
    if limit - next < header || n > (limit - next - header) / stride {
      return
    }
  }
  raise Invalid("ambiguous NextIFD inside numeric tag value")
}

///|
// Protect out-of-line tag values as well as the IFD. A corrupt StripOffset
// can otherwise turn a ColorMatrix (or any other field) into sensor data.
// Ignore unknown types here. Reads of the fields we use have stricter checks.
fn Ifd::reserve_metadata(
  self : Ifd,
  ranges : Array[(Int32, Int32)],
  compact~ : Bool = false,
) -> Unit raise DngError {
  ranges.push((self.offset, self.end))
  let inline = if self.big { 8 } else { 4 }
  for at in self.all_slots() {
    let kind = self.file.short(at + 2)
    match self.payload(at, kind) {
      Some((_, start, bytes)) if bytes > inline => {
        ranges.push((start, start + bytes))
        if !compact &&
          self.next >= start &&
          self.next < start + bytes &&
          (self.next < self.offset || self.next >= self.end) &&
          numeric_payload(kind) {
          self.next_in_value = true
        }
      }
      // The random-access reader checks every original range before
      // dropping unneeded values from its compact directory.
      None if !compact &&
        tiff_type_size(kind, self.big) > 0 &&
        self.entry_count(at) > 0 =>
        raise Invalid("metadata tag \{self.file.short(at)} outside file")
      _ => ()
    }
  }
}

///|
// Samsung stores one NV21 strip. The original reports the size of RGB
// triples, so require the exact half-size payload at EOF. A repacked DNG
// can store the same strip elsewhere with its correct byte count.
fn Ifd::packed_preview(
  self : Ifd,
  available : UInt64,
  reported : UInt64,
) -> Int32 raise DngError {
  guard reported > 0 &&
    self.scalar(254, default=0) == 1 &&
    self.scalar(262) == 6 &&
    self.scalar(259) == 1 &&
    self.scalar(277) == 3 &&
    self.scalar(284, default=1) == 1 &&
    (!self.entries.contains(530) || self.ints(530, 2) == [2, 2]) else {
    return 0
  }
  let width = self.scalar(256)
  let height = self.scalar(257)
  guard width > 0 &&
    height > 0 &&
    width % 2 == 0 &&
    height % 2 == 0 &&
    self.scalar(278) == height else {
    return 0
  }
  let actual = width.to_uint64() * height.to_uint64() / 2 * 3
  guard actual <= 0x7fff_ffffUL &&
    (
      (reported == actual && available >= actual) ||
      (reported == actual * 2 && available == actual)
    ) else {
    return 0
  }
  let types = if self.big { [4, 16] } else { [4] }
  ignore(self.field(273, types, count=1))
  ignore(self.field(279, types, count=1))
  let (_, n, _) = self.field(258, [3])
  guard n is (1 | 3) && self.ints(258, n) is ([4, 2, 0] | [12]) else {
    return 0
  }
  actual.to_int()
}

///|
// Keep reduced images out of the sensor span, including any undeclared
// row margins. This needs only their byte ranges, never a preview decoder.
fn Ifd::reserve_preview(
  self : Ifd,
  size : UInt64,
  available : Int32,
  reserve : (UInt64, UInt64) -> Unit,
) -> Unit raise DngError {
  let header = if self.big { 16UL } else { 8UL }
  let mut limit = available
  for (a, b) in [(273, 279), (324, 325), (513, 514)] {
    if !self.entries.contains(a) || !self.entries.contains(b) {
      continue
    }
    let (offsets, counts) = (self.addresses(a, limit), self.addresses(b, limit)) catch {
      Invalid(message) => {
        guard image_role(self.scalar(254, default=0)) is Some(_) else {
          raise Invalid(message)
        }
        self.auxiliary_issue = Some(message)
        continue
      }
      e => raise e
    }
    guard offsets.length() == counts.length() else {
      raise Invalid("mismatched preview offsets and counts")
    }
    limit -= offsets.length()
    for i, pos in offsets {
      let length = counts[i]
      // Both public APIs use signed Int64 file positions.
      guard pos <= 0x7fff_ffff_ffff_ffffUL && length <= 0x7fff_ffff_ffff_ffffUL else {
        raise Invalid("preview block out of range")
      }
      if a == 273 && offsets.length() == 1 && pos >= header && pos <= size {
        let packed = self.packed_preview(size - pos, length) catch { _ => 0 }
        if packed > 0 {
          self.nv21_bytes = packed
          self.auxiliary_issue = Some(
            "nonstandard YCbCr strip, reading \{packed} bytes as NV21",
          )
          reserve(pos, pos + packed.to_uint64())
          continue
        }
      }
      if pos >= header && pos <= size && length > 0 && length <= size - pos {
        reserve(pos, pos + length)
      } else {
        self.auxiliary_issue = Some("block \{i} outside file or empty")
      }
    }
  }
}

///|
fn tiff_header(data : Bytes) -> (Tiff, Bool) raise DngError {
  guard data.length() >= 8 else { raise Invalid("truncated TIFF header") }
  let le = match data[:2] {
    b"II" => true
    b"MM" => false
    _ => raise Invalid("invalid TIFF byte order")
  }
  let file = { data, le, }
  let big = match file.short(2) {
    42 => false
    43 => {
      guard data.length() >= 16 else {
        raise Invalid("truncated BigTIFF header")
      }
      guard file.short(4) == 8 && file.short(6) == 0 else {
        raise Invalid("invalid BigTIFF offset size or reserved field")
      }
      true
    }
    _ => raise Invalid("invalid TIFF magic")
  }
  (file, big)
}

///|
// A malformed role on an explicitly non-camera image must not prevent
// reading the sensor. Never guess the role of a CFA or LinearRaw image.
fn Ifd::subfile_type(self : Ifd) -> Int32 raise DngError {
  self.scalar(254, default=0) catch {
    Invalid(message) => {
      guard self.scalar(262) is (0 | 1 | 2 | 4 | 6 | 51177 | 52527) else {
        raise Invalid(message)
      }
      -1
    }
    e => raise e
  }
}

///|
fn Ifd::raw_area(self : Ifd) -> Int32 raise DngError {
  let photo = if self.subfile_type() == 0 {
    self.scalar(262, default=0)
  } else {
    0
  }
  if photo == 32803 || photo == 34892 {
    let w = self.scalar(256)
    let h = self.scalar(257)
    guard w > 0 && h > 0 else { raise Invalid("empty raw image") }
    guard fits_image_size(w, h) else {
      raise Unsupported("raw image too large: \{w}x\{h}")
    }
    return w * h
  }
  0
}

///|
// Choose by image role and resolution before looking at compression. A
// decodable thumbnail must never stand in for a compressed main image.
fn raw_ifds(
  data : Bytes,
  other~ : Array[Ifd] = [],
) -> (Ifd, Ifd, Array[(Int32, Int32)]) raise DngError {
  let (file, big) = tiff_header(data)
  let first = file.index(if big { 8 } else { 4 }, big)
  let root = file.directory(first, big, image=true)
  guard root.entries.contains(50706) else {
    raise Invalid("missing DNGVersion")
  }
  let tables = [(0, if big { 16 } else { 8 })]
  let queue = [root.offset]
  let mut best = root
  let mut area = 0
  for i = 0; i < queue.length(); i = i + 1 {
    let dir = if i == 0 {
      root
    } else {
      file.directory(queue[i], big, image=true)
    }
    let children = [dir.next]
    if dir.entries.get(330) is Some(at) {
      let n = dir.entry_count(at)
      guard n <= 64 else { raise Unsupported("too many SubIFDs") }
      let types = if big { [4, 13, 16, 18] } else { [4, 13] }
      for ptr in dir.ints(330, n.to_int(), types~) {
        children.push(ptr)
      }
    }
    dir.reserve_metadata(tables)
    if i == 0 && dir.next_in_value {
      let length = if big { 16 } else { 6 }
      guard dir.next <= data.length() - length else {
        raise Invalid("truncated NextIFD inside numeric tag value")
      }
      dir.check_next_conflict(
        data[dir.next:dir.next + length].to_owned(),
        dir.next.to_uint64(),
        data.length().to_uint64(),
      )
      children[0] = 0
    }
    let candidate = dir.raw_area()
    if candidate > area {
      best = dir
      area = candidate
    } else if candidate == 0 {
      other.push(dir)
      dir.reserve_preview(
        data.length().to_uint64(),
        1_000_000 - tables.length(),
        (a, b) => tables.push((a.to_int(), b.to_int())),
      )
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
  guard area > 0 else {
    raise Unsupported("no full-resolution CFA image or LinearRaw image")
  }
  (root, best, tables)
}
