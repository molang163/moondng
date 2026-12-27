// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Original RAW and .THM file data, macOS resource forks and four-byte
/// type and creator codes. Missing forks are empty and unknown codes are zero.
///
/// ```mbt check
/// test {
///   let archive = @moondng.embedded_original(example_dng())
///   assert_eq(archive.raw, b"RAW")
///   assert_eq(archive.thm.length(), 0)
/// }
/// ```
#derive(Debug)
pub struct OriginalArchive {
  raw : Bytes
  resource : Bytes
  raw_type : UInt32
  raw_creator : UInt32
  thm : Bytes
  thm_resource : Bytes
  thm_type : UInt32
  thm_creator : UInt32
}

///|
/// Unpack a big-endian OriginalRawFileData packet (tag 50828) without
/// checking a separate digest. Invalid blocks raise Invalid and expansion
/// beyond 512 MiB across the four forks raises Unsupported.
/// Omitted trailing blocks take their defaults. Extensions after the
/// eighth block are ignored.
///
/// ```mbt check
/// test {
///   let packet = @moondng.tag_bytes(example_dng(), "ifd0", 50828)
///   let archive = @moondng.unpack_original(packet[:])
///   assert_eq(archive.raw, b"RAW")
/// }
/// ```
pub fn unpack_original(data : BytesView) -> OriginalArchive raise DngError {
  let mut rest = data
  let mut budget = 536_870_912U
  fn word() -> UInt32 raise DngError {
    match rest {
      [] => 0
      [u32be(n), .. tail] => {
        rest = tail
        n
      }
      _ => raise Invalid("truncated OriginalRawFileData field")
    }
  }
  fn fork(name : String) -> Bytes raise DngError {
    // Offsets include this fork's length word and its entire index.
    let start = rest
    let size = word()
    if size == 0 {
      return b""
    }
    guard size <= budget else {
      raise Unsupported("OriginalRawFileData expands beyond 512 MiB")
    }
    budget -= size
    let length = size.reinterpret_as_int()
    let blocks = (length + 65535) / 65536
    let mut offset = 4 * (blocks + 2)
    guard start.length() >= offset && word() == offset.reinterpret_as_uint() else {
      raise Invalid("invalid OriginalRawFileData \{name} index")
    }
    let out = @buffer.Buffer()
    for i in 0..<blocks {
      let end = word().reinterpret_as_int()
      guard end > offset && end <= start.length() else {
        raise Invalid("invalid OriginalRawFileData \{name} block \{i} offset")
      }
      let n = (length - out.length()).min(65536)
      let part = @zlib.decompress(start[offset:end], max_output_bytes=n) catch {
        e =>
          raise Invalid("invalid OriginalRawFileData \{name} block \{i}: \{e}")
      }
      guard part.length() == n else {
        raise Invalid("short OriginalRawFileData \{name} block \{i}")
      }
      out.write_bytesview(part)
      offset = end
    }
    rest = start[offset:]
    out.to_bytes()
  }
  let raw = fork("RAW")
  let resource = fork("RAW resource")
  let raw_type = word()
  let raw_creator = word()
  let thm = fork("THM")
  let thm_resource = fork("THM resource")
  let thm_type = word()
  let thm_creator = word()
  {
    raw,
    resource,
    raw_type,
    raw_creator,
    thm,
    thm_resource,
    thm_type,
    thm_creator,
  }
}

///|
fn Ifd::original_payload(self : Ifd) -> BytesView raise DngError {
  let (_, size, pos) = self.field(50828, [7])
  self.file.data[pos:pos + size]
}

///|
async fn BigSource::original_payload(self : BigSource, root : Ifd) -> Bytes {
  guard root.entries.get(50828) is Some(at) &&
    root.entry_count(at) > 0 &&
    root.file.short(at + 2) == 7 else {
    raise Invalid("missing or invalid OriginalRawFileData")
  }
  self.tag_value(root, at)
}

///|
fn Ifd::recover_original(
  self : Ifd,
  data : BytesView,
) -> OriginalArchive raise DngError {
  if self.identifier(50973) is Some(expected) &&
    expected != @hex.encode(dng_md5(data)) {
    raise Invalid("OriginalRawFileDigest mismatch")
  }
  unpack_original(data)
}

///|
/// Extract the original RAW and companion data after checking any
/// OriginalRawFileDigest against the complete compressed packet.
/// A missing, damaged or oversized archive or a digest mismatch raises
/// DngError. No filesystem path is inferred from camera metadata.
///
/// ```mbt check
/// test {
///   let archive = @moondng.embedded_original(example_dng())
///   assert_eq(archive.raw.length(), 3)
/// }
/// ```
pub fn embedded_original(data : Bytes) -> OriginalArchive raise DngError {
  let (index, _) = TagIndex::open(data)
  index.root.recover_original(index.root.original_payload())
}

///|
/// Recover the original from BigTIFF without reading the sensor blocks.
/// The file size and ranges are in bytes. Read errors propagate and a
/// missing, invalid or oversized archive or digest mismatch raises DngError.
///
/// ```mbt check
/// async test {
///   let file = example_dng()
///   let archive = @moondng.embedded_original_at(file.length().to_int64(), (pos, n) => {
///     file[pos.to_int():pos.to_int() + n].to_owned()
///   })
///   assert_eq(archive.raw, b"RAW")
/// }
/// ```
pub async fn embedded_original_at(
  size : Int64,
  read_at : async (Int64, Int32) -> Bytes,
) -> OriginalArchive {
  let source = BigSource::new(size, read_at)
  let root = source.tag_index().root
  root.recover_original(source.original_payload(root))
}
