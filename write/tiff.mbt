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
  body : @buffer.Buffer
  spans : Array[BytesView]
  mut length : Int32
  align : Int32
}

///|
fn Prefix::append(
  self : Prefix,
  value : BytesView,
) -> Int32 raise @dng.DngError {
  let start = self.length
  let pad = (0 - value.length()) & (self.align - 1)
  guard value.length() <= 0x7fffffff - start - pad else {
    raise @dng.Unsupported("TIFF metadata exceeds the byte buffer limit")
  }
  self.spans.push(value)
  self.length += value.length() + pad
  if pad > 0 {
    self.spans.push(Bytes::make(pad, 0)[:])
  }
  start
}

///|
fn Prefix::flatten(self : Prefix) -> Bytes {
  let out = @buffer.Buffer(capacity=self.length)
  out.write_bytesview(self.body.to_bytes())
  for span in self.spans {
    out.write_bytesview(span)
  }
  out.to_bytes()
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
  let mut end = 2 * word
  let addresses = { 0: 0 }
  for dir in self.dirs {
    guard dir.fields.length() <= 4096 else {
      raise @dng.Unsupported("too many TIFF fields")
    }
    addresses[dir.id] = end
    end += head + dir.fields.length() * stride + word
    end = (end + align - 1) & (0 - align)
  }
  let out = @buffer.Buffer(capacity=end)
  let prefix = Prefix::{ body: out, spans: [], length: end, align, }
  out.write_bytesview(if le { b"II" } else { b"MM" })
  num(out, le, 2, if big { 43L } else { 42L })
  if big {
    num(out, le, 2, 8)
    num(out, le, 2, 0)
  }
  num(out, le, word, (2 * word).to_int64())
  for dir in self.dirs {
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
                let x = if le { a } else { b }
                guard x <= 0xffffffffUL else {
                  raise @dng.Unsupported(
                    "64-bit TIFF value cannot fit classic TIFF",
                  )
                }
                num(buf, le, 4, x.reinterpret_as_int64())
              }
              (if kind == 16 { 4 } else { 9 }, count, buf.to_bytes()[:])
            } else {
              (kind, count, v)
            }
          Directories(links) => {
            let buf = @buffer.Buffer()
            for id in links {
              guard addresses.get(id) is Some(pos) else {
                raise @dng.Invalid("unresolved IFD pointer in tag \{tag}")
              }
              num(buf, le, 4, pos.to_int64())
            }
            (4, links.length(), buf.to_bytes()[:])
          }
          Payloads(parts) => {
            let buf = @buffer.Buffer()
            for part in parts {
              let at = if part.is_empty() { 0 } else { prefix.append(part) }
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
      } else {
        num(out, le, word, prefix.append(value).to_int64())
      }
    }
    guard addresses.get(dir.next) is Some(next) else {
      raise @dng.Invalid("unresolved next IFD")
    }
    num(out, le, word, next.to_int64())
    while (out.length() & (align - 1)) != 0 {
      out.write_byte(0)
    }
  }
  prefix
}
