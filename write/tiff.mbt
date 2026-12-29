// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv struct Directory {
  id : Int32
  next : Int32
  fields : Map[Int32, @dng.TiffValue]
}

///|
priv struct Container {
  dirs : Array[Directory]
  raw : Directory
  le : Bool
  mask : Bytes?
  movable_notes : Bool
}

///|
fn num(out : @buffer.Buffer, le : Bool, size : Int32, v : Int64) -> Unit {
  match size {
    2 =>
      if le {
        out.write_uint16_le(v.to_int().to_uint16())
      } else {
        out.write_uint16_be(v.to_int().to_uint16())
      }
    4 =>
      if le {
        out.write_int_le(v.to_int())
      } else {
        out.write_int_be(v.to_int())
      }
    _ => if le { out.write_int64_le(v) } else { out.write_int64_be(v) }
  }
}

///|
fn shorts(le : Bool, values : Array[Int32]) -> @dng.TiffValue {
  let buf = @buffer.Buffer()
  for v in values {
    num(buf, le, 2, v.to_int64())
  }
  Field(3, values.length(), buf.to_bytes()[:])
}

///|
fn longs(le : Bool, values : Array[Int32]) -> @dng.TiffValue {
  let buf = @buffer.Buffer()
  for v in values {
    num(buf, le, 4, v.to_int64())
  }
  Field(4, values.length(), buf.to_bytes()[:])
}

///|
fn bytes(value : Bytes) -> @dng.TiffValue {
  Field(1, value.length(), value[:])
}

///|
fn ascii(value : String) -> @dng.TiffValue raise @dng.DngError {
  let data = @utf8.encode(value)
  guard !value.trim().is_empty() && data.iter().all(b => b > 0 && b < 128) else {
    raise @dng.InvalidOption("camera name must be nonempty ASCII without NUL")
  }
  Field(2, data.length() + 1, (data + b"\x00")[:])
}

///|
fn rationals(
  le : Bool,
  values : Array[Double],
  signed~ : Bool = false,
) -> @dng.TiffValue raise @dng.DngError {
  let buf = @buffer.Buffer()
  for x in values {
    guard x.is_finite() && x.abs() <= 2147483647.0 && (signed || x >= 0.0) else {
      raise @dng.InvalidOption("invalid rational value")
    }
    let mut scale = 1000000
    while x.abs() * scale.to_double() > 2147483647.0 {
      scale /= 10
    }
    let scaled = x * scale.to_double()
    let rounded = if scaled < 0.0 { scaled - 0.5 } else { scaled + 0.5 }
    num(buf, le, 4, rounded.to_int().to_int64())
    num(buf, le, 4, scale.to_int64())
  }
  Field(if signed { 10 } else { 5 }, values.length(), buf.to_bytes()[:])
}

///|
// A TIFF header consists of short directories and borrowed tag/preview
// ranges. Defer copying the latter until a consumer requests a flat header.
priv struct Prefix {
  spans : Array[(Int32, BytesView)]
  notes : Array[BytesView]
  mut length : Int32
  align : Int32
}

///|
// Without MakerNoteSafety=1, offsets inside an opaque MakerNote can be
// absolute. Allocate directories and other values around its source range.
fn Prefix::reserve(
  self : Prefix,
  len : Int32,
  sector~ : Int32 = 1,
) -> Int32 raise @dng.DngError {
  let align = self.align
  // For a sector-padded JPEG the *end* of the strip must stay aligned,
  // including when a pinned MakerNote pushes the strip further forward.
  fn place(at : Int32) -> Int32 raise @dng.DngError {
    let gap = (0 - len - at) & (sector - 1)
    guard gap % align == 0 && at <= 0x7fffffff - gap else {
      raise @dng.Unsupported("cannot align auxiliary JPEG sector")
    }
    at + gap
  }
  let mut start = place(self.length)
  for note in self.notes {
    let pos = note.start_offset()
    if len <= pos - start {
      break
    }
    if start < pos + note.length() {
      guard pos + note.length() <= 0x7fffffff - align + 1 else {
        raise @dng.Unsupported("MakerNote exceeds metadata buffer")
      }
      start = place((pos + note.length() + align - 1) & (0 - align))
    }
  }
  guard len <= 0x7fffffff - start - (align - 1) else {
    raise @dng.Unsupported("TIFF metadata exceeds the byte buffer limit")
  }
  self.length = (start + len + align - 1) & (0 - align)
  start
}

///|
fn Prefix::append(
  self : Prefix,
  value : BytesView,
  sector~ : Int32 = 1,
) -> Int32 raise @dng.DngError {
  let start = self.reserve(value.length(), sector~)
  self.spans.push((start, value))
  start
}

///|
// The final size is known. Fill a single zeroed array so alignment gaps and
// immovable MakerNotes don't require a second copy of the entire file.
fn Prefix::flatten(
  self : Prefix,
  chunks : Array[Bytes],
) -> Bytes raise @dng.DngError {
  let mut size = self.length
  for chunk in chunks {
    guard size <= 0x7fffffff - chunk.length() else {
      raise @dng.Unsupported(
        "DNG exceeds Bytes capacity, use the streaming Encoder",
      )
    }
    size += chunk.length()
  }
  let out = FixedArray::make(size, b'\x00')
  self.spans.sort_by_key(pair => pair.0)
  let mut end = 0
  for (start, span) in self.spans {
    guard start >= end && start <= self.length - span.length() else {
      raise @dng.Invalid("overlapping TIFF metadata")
    }
    out.blit_from_bytesview(start, span)
    end = start + span.length()
  }
  let mut pos = self.length
  for chunk in chunks {
    out.blit_from_bytes(pos, chunk, 0, chunk.length())
    pos += chunk.length()
  }
  out.unsafe_reinterpret_as_bytes()
}

///|
// DJI FC-series EXIF stores a small little-endian IFD in MakerNote.
// The values of 0x1001 (when present) and 0x1002 live *outside* that IFD
// and use absolute file offsets. Pin just those bytes, not the gap.
fn dji_values(note : BytesView) -> BytesView? {
  let (start, pos, len) = match note {
    [u16le(1), u16le(0x1002), u16le(7), i32le(n), i32le(p), i32le(0)] =>
      (p, p, n)
    [
      u16le(4),
      u16le(0x1001),
      u16le(1),
      i32le(20),
      i32le(a),
      u16le(0x1002),
      u16le(7),
      i32le(n),
      i32le(p),
      u16le(0x1003),
      u16le(3),
      i32le(1),
      i32le(_),
      u16le(0x1004),
      u16le(11),
      i32le(1),
      i32le(_),
      i32le(0),
    ] if p >= 20 && a == p - 20 => (a, p, n)
    _ => return None
  }
  let source = note.data()
  guard start >= note.start_offset() + note.length() &&
    len > 4 &&
    pos <= source.length() - len else {
    return None
  }
  Some(source[start:pos + len])
}

///|
// The primary image offset/count entries are populated after encoding.
// All other offsets are relocated here, never guessed from tag contents.
fn Container::prefix(
  self : Container,
  big : Bool,
  sizes : Array[Int32],
  first : Int64,
) -> Prefix raise @dng.DngError {
  let le = self.le
  let (word, head, stride) = if big { (8, 8, 20) } else { (4, 2, 12) }
  let align = if big { 8 } else { 2 }
  let notes : Array[BytesView] = []
  if !self.movable_notes {
    let dji = le &&
      self.dirs[0].fields.get(271) is Some(Field(2, 4, make)) &&
      make.equal_to_bytes(b"DJI\x00")
    for dir in self.dirs {
      if dir.fields.get(37500) is Some(Field(kind, _, v)) && v.length() > word {
        notes.push(v)
        if dji && kind == 7 && dji_values(v) is Some(values) {
          notes.push(values)
        }
      }
    }
    notes.sort_by_key(v => v.start_offset())
  }
  let prefix = Prefix::{
    spans: notes.map(v => (v.start_offset(), v)),
    notes,
    length: 0,
    align,
  }
  guard prefix.reserve(2 * word) == 0 else {
    raise @dng.Invalid("MakerNote overlaps TIFF header")
  }
  let addresses = { 0: 0 }
  for dir in self.dirs {
    guard dir.fields.length() <= 4096 else {
      raise @dng.Unsupported("too many TIFF fields")
    }
    addresses[dir.id] = prefix.reserve(
      head + dir.fields.length() * stride + word,
    )
  }
  let header = @buffer.Buffer()
  header.write_bytesview(if le { b"II" } else { b"MM" })
  num(header, le, 2, if big { 43L } else { 42L })
  if big {
    num(header, le, 2, 8)
    num(header, le, 2, 0)
  }
  num(header, le, word, addresses[self.dirs[0].id].to_int64())
  prefix.spans.push((0, header.to_bytes()[:]))
  for dir in self.dirs {
    let out = @buffer.Buffer()
    num(out, le, head, dir.fields.length().to_int64())
    let tags = dir.fields.keys().collect()
    tags.sort()
    for tag in tags {
      let (kind, n, value) = if dir.id == self.raw.id &&
        tag is (273 | 279 | 324 | 325) {
        let buf = @buffer.Buffer(capacity=sizes.length() * word)
        let offsets = tag == 273 || tag == 324
        let mut pos = first
        for size in sizes {
          num(
            buf,
            le,
            if offsets {
              word
            } else {
              4
            },
            if offsets {
              pos
            } else {
              size.to_int64()
            },
          )
          pos += size.to_int64() + (size & 1).to_int64()
        }
        (if offsets && big { 16 } else { 4 }, sizes.length(), buf.to_bytes()[:])
      } else {
        match dir.fields[tag] {
          Field(kind, count, v) =>
            if !big && kind is (16 | 17) {
              // In a small BigTIFF even the preview counts may use LONG8.
              let buf = @buffer.Buffer()
              for i in 0..<count {
                guard v[i * 8:i * 8 + 8] is [u64le(a)] else {
                  raise @dng.Invalid("short LONG8")
                }
                guard v[i * 8:i * 8 + 8] is [u64be(b)] else {
                  raise @dng.Invalid("short LONG8")
                }
                let bits = if le { a } else { b }
                let x = bits.reinterpret_as_int64()
                let fits = if kind == 17 {
                  x >= -2147483648L && x <= 2147483647L
                } else {
                  bits <= 0xffffffffUL
                }
                guard fits else {
                  raise @dng.Unsupported(
                    "64-bit TIFF value cannot fit classic TIFF",
                  )
                }
                num(buf, le, 4, x)
              }
              (if kind == 16 { 4 } else { 9 }, count, buf.to_bytes()[:])
            } else {
              (kind, count, v)
            }
          Directories(original, links) => {
            let buf = @buffer.Buffer()
            for id in links {
              guard addresses.get(id) is Some(pos) else {
                raise @dng.Invalid("unresolved IFD pointer in tag \{tag}")
              }
              num(buf, le, 4, pos.to_int64())
            }
            (
              if original is (13 | 18) {
                13
              } else {
                4
              },
              links.length(),
              buf.to_bytes()[:],
            )
          }
          Payloads(parts) => {
            let buf = @buffer.Buffer()
            let jpeg = tag is (273 | 324) &&
              dir.fields.get(259) is Some(Field(_, 1, compression)) &&
              (if le {
                compression is ([7] | [u16le(7)] | [u32le(7)] | [u64le(7)])
              } else {
                compression is ([7] | [u16be(7)] | [u32be(7)] | [u64be(7)])
              })
            for part in parts {
              let at = if part.is_empty() {
                0
              } else if jpeg {
                prefix.append(part, sector=auxiliary_sector(part))
              } else {
                prefix.append(part)
              }
              num(buf, le, 4, at.to_int64())
            }
            (4, parts.length(), buf.to_bytes()[:])
          }
        }
      }
      num(out, le, 2, tag.to_int64())
      num(out, le, 2, kind.to_int64())
      num(out, le, word, n.to_int64())
      if value.length() <= word {
        out.write_bytesview(value)
        for _ in value.length()..<word {
          out.write_byte(0)
        }
      } else if tag == 37500 && !self.movable_notes {
        num(out, le, word, value.start_offset().to_int64())
      } else {
        num(out, le, word, prefix.append(value).to_int64())
      }
    }
    guard addresses.get(dir.next) is Some(next) else {
      raise @dng.Invalid("unresolved next IFD")
    }
    num(out, le, word, next.to_int64())
    prefix.spans.push((addresses[dir.id], out.to_bytes()[:]))
  }
  if notes.last() is Some(note) {
    let end = note.start_offset() + note.length()
    guard end <= 0x7fffffff - align + 1 else {
      raise @dng.Unsupported("MakerNote exceeds metadata buffer")
    }
    prefix.length = prefix.length.max((end + align - 1) & (0 - align))
  }
  prefix
}
