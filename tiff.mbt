// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv struct Tiff {
  data : Bytes
  le : Bool
}

///|
// The header, directory or field enclosing a read is checked as a whole.
// A 32-bit offset with its top bit set cannot index a MoonBit Bytes value.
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
// TIFF fields follow the file order. Opcode readers pass a big-endian
// view because DNG opcode headers and payloads use network byte order.
fn Tiff::real64(self : Tiff, pos : Int32) -> Double raise DngError {
  let a = self.word(pos).reinterpret_as_uint().to_uint64()
  let b = self.word(pos + 4).reinterpret_as_uint().to_uint64()
  let bits = if self.le { (b << 32) | a } else { (a << 32) | b }
  let v = bits.reinterpret_as_double()
  guard v.is_finite() else { raise Invalid("non-finite DOUBLE parameter") }
  v
}

///|
priv struct Ifd {
  file : Tiff
  offset : Int32
  entries : Map[Int32, Int32]
  next : Int32
}

///|
fn Tiff::directory(self : Tiff, offset : Int32) -> Ifd raise DngError {
  guard offset >= 8 && offset <= self.data.length() - 6 else {
    raise Invalid("IFD offset outside file")
  }
  let n = self.short(offset)
  guard n <= 4096 else { raise Unsupported("too many TIFF tags") }
  guard n * 12 <= self.data.length() - offset - 6 else {
    raise Invalid("truncated TIFF directory")
  }
  let entries = Map([])
  for i in 0..<n {
    let at = offset + 2 + 12 * i
    let tag = self.short(at)
    guard !entries.contains(tag) else { raise Invalid("duplicate tag \{tag}") }
    entries[tag] = at
  }
  { file: self, offset, entries, next: self.word(offset + 2 + 12 * n), }
}

///|
// Resolve only tags used in the current IFD. TIFF stores payloads of at
// most four bytes in the entry itself, including in big-endian files.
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
  let n = self.file.word(at + 4)
  guard n > 0 && count.unwrap_or(n) == n else {
    raise Invalid("invalid count for tag \{tag}")
  }
  let size = match kind {
    1 | 2 | 7 => 1 // BYTE, ASCII, UNDEFINED
    3 => 2 // SHORT
    4 | 9 | 11 | 13 => 4 // LONG, SLONG, FLOAT, IFD
    _ => 8 // RATIONAL, SRATIONAL
  }
  let start = if n <= 4 / size { at + 8 } else { self.file.word(at + 8) }
  guard start >= 8 && n <= (self.file.data.length() - start) / size else {
    raise Invalid("tag \{tag} outside file")
  }
  (kind, n, start)
}

///|
fn Ifd::ints(
  self : Ifd,
  tag : Int32,
  count : Int32,
  types~ : Array[Int32] = [3, 4],
) -> Array[Int32] raise DngError {
  let (kind, _, pos) = self.field(tag, types, count~)
  Array::makei(count, i => {
    match kind {
      1 => self.file.data[pos + i].to_int()
      3 => self.file.short(pos + 2 * i)
      _ => {
        let v = self.file.word(pos + 4 * i)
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
  // HDRMerge stores a nonnegative NewSubfileType as SLONG in some
  // compressed IFDs. Keep the unsigned range check in ints().
  if tag == 254 {
    self.ints(tag, 1, types=[3, 4, 9])[0]
  } else {
    self.ints(tag, 1)[0]
  }
}

///|
fn Ifd::numbers(
  self : Ifd,
  tag : Int32,
  count : Int32,
  types : Array[Int32],
  default~ : Array[Double] = [],
) -> Array[Double] raise DngError {
  if !self.entries.contains(tag) {
    return default
  }
  let (kind, _, pos) = self.field(tag, types, count~)
  Array::makei(count, i => {
    match kind {
      3 => self.file.short(pos + 2 * i).to_double()
      4 => self.file.word(pos + 4 * i).reinterpret_as_uint().to_double()
      _ => {
        let a = self.file.word(pos + 8 * i)
        let b = self.file.word(pos + 8 * i + 4)
        guard b != 0 else { raise Invalid("zero denominator in tag \{tag}") }
        if kind == 5 {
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
fn Ifd::text(self : Ifd, tag : Int32) -> String raise DngError {
  if !self.entries.contains(tag) {
    return ""
  }
  let (_, n, pos) = self.field(tag, [1, 2])
  guard n <= 65536 else { raise Unsupported("tag \{tag} string too long") }
  let bytes = self.file.data[pos:pos + n]
  let end = bytes.find(b"\x00").unwrap_or(n)
  @utf8.decode(bytes[:end], ignore_bom=false) catch {
    _ => raise Invalid("invalid UTF-8 in tag \{tag}")
  }
}

///|
// Protect out-of-line tag values as well as the IFD. A corrupt StripOffset
// can otherwise turn a ColorMatrix (or any other field) into sensor data.
// Ignore unknown types here. Reads of the fields we use have stricter checks.
fn Ifd::reserve_metadata(self : Ifd, ranges : Array[(Int32, Int32)]) -> Unit {
  ranges.push((self.offset, self.offset + 6 + 12 * self.entries.length()))
  for _, at in self.entries {
    let size = match self.file.short(at + 2) {
      1 | 2 | 6 | 7 => 1
      3 | 8 => 2
      4 | 9 | 11 | 13 => 4
      5 | 10 | 12 => 8
      _ => continue
    }
    let count = self.file.word(at + 4)
    let start = self.file.word(at + 8)
    if count > 4 / size &&
      start >= 8 &&
      count <= (self.file.data.length() - start) / size {
      ranges.push((start, start + count * size))
    }
  }
}

///|
// Keep reduced images out of the sensor span, including any undeclared
// row margins. This needs only their byte ranges, never a preview decoder.
fn Ifd::reserve_preview(
  self : Ifd,
  ranges : Array[(Int32, Int32)],
) -> Unit raise DngError {
  for (a, b) in [(273, 279), (324, 325), (513, 514)] {
    if !self.entries.contains(a) || !self.entries.contains(b) {
      continue
    }
    let (_, n, _) = self.field(a, [3, 4])
    guard n <= 1_000_000 - ranges.length() else {
      raise Unsupported("too many preview blocks")
    }
    let offsets = self.ints(a, n)
    let counts = self.ints(b, n)
    for i, pos in offsets {
      let size = counts[i]
      if pos >= 8 && size > 0 && pos <= self.file.data.length() - size {
        ranges.push((pos, pos + size))
      }
    }
  }
}

///|
// Choose by image role and resolution before looking at compression. A
// decodable thumbnail must never stand in for a compressed main image.
fn raw_ifds(data : Bytes) -> (Ifd, Ifd, Array[(Int32, Int32)]) raise DngError {
  guard data.length() >= 8 else { raise Invalid("truncated TIFF header") }
  let le = match data[:2] {
    b"II" => true
    b"MM" => false
    _ => raise Invalid("invalid TIFF byte order")
  }
  let file = { data, le, }
  match file.short(2) {
    42 => ()
    43 => raise Unsupported("BigTIFF")
    _ => raise Invalid("invalid TIFF magic")
  }
  let root = file.directory(file.word(4))
  guard root.entries.contains(50706) else {
    raise Invalid("missing DNGVersion")
  }
  let tables = []
  let queue = [root.offset]
  let mut best = root
  let mut area = 0
  for i = 0; i < queue.length(); i = i + 1 {
    let dir = if i == 0 { root } else { file.directory(queue[i]) }
    dir.reserve_metadata(tables)
    let photo = if dir.scalar(254, default=0) == 0 {
      dir.scalar(262, default=0)
    } else {
      0
    }
    if photo == 32803 || photo == 34892 {
      let w = dir.scalar(256)
      let h = dir.scalar(257)
      guard w > 0 && h > 0 else { raise Invalid("empty raw image") }
      guard w <= 100_000 && h <= 100_000 && w <= 100_000_000 / h else {
        raise Unsupported("raw image too large: \{w}x\{h}")
      }
      if w * h > area {
        best = dir
        area = w * h
      }
    } else {
      dir.reserve_preview(tables)
    }
    let children = [dir.next]
    if dir.entries.contains(330) {
      let (_, n, pos) = dir.field(330, [4, 13])
      guard n <= 64 else { raise Unsupported("too many SubIFDs") }
      for j in 0..<n {
        children.push(file.word(pos + j * 4))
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
  guard area > 0 else {
    raise Unsupported("no full-resolution CFA image or LinearRaw image")
  }
  (root, best, tables)
}
