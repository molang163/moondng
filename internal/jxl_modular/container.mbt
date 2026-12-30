// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
const MAX_INPUT : Int32 = 128 * 1024 * 1024

///|
// ISO/IEC 18181-2. The signature and file type boxes have fixed contents.
// In the common case the compressed tile remains a view into the DNG.
fn codestream(data : BytesView) -> BytesView raise DecodeError {
  guard data.length() <= MAX_INPUT else { raise LimitExceeded("input bytes") }
  guard data.length() >= 2 else { raise Truncated("signature") }
  if data[:2] == b"\xff\x0a" {
    return data
  }
  let prefix = b"\x00\x00\x00\x0cJXL \x0d\x0a\x87\x0a\x00\x00\x00\x14ftypjxl \x00\x00\x00\x00jxl "
  guard data.length() >= prefix.length() else {
    raise Truncated("container header")
  }
  guard data[:prefix.length()] == prefix else {
    raise Invalid("signature or file type")
  }
  let fragments : Array[BytesView] = []
  let mut complete = false
  let mut offset = prefix.length()
  let mut total = 0
  let mut boxes = 0
  while offset < data.length() {
    boxes += 1
    guard boxes <= 65536 else { raise LimitExceeded("box count") }
    let left = data.length() - offset
    guard left >= 8 else { raise Truncated("box header") }
    let kind = data[offset + 4:offset + 8]
    let small = data.unsafe_read_uint32_be(offset)
    let header = if small == 1U { 16 } else { 8 }
    guard header <= left else { raise Truncated("extended box header") }
    let length = match small {
      0U => left
      1U => {
        let n = data.unsafe_read_uint64_be(offset + 8)
        guard n <= left.to_uint64() else { raise Truncated("extended box") }
        n.to_int()
      }
      n => {
        guard n <= left.reinterpret_as_uint() else { raise Truncated("box") }
        n.reinterpret_as_int()
      }
    }
    guard length >= header else { raise Invalid("box length") }
    let payload = data[offset + header:offset + length]
    offset += length
    if kind == b"jxlc" {
      guard fragments.is_empty() else { raise Invalid("duplicate codestream") }
      fragments.push(payload)
      complete = true
    } else if kind == b"jxlp" {
      guard !complete && payload.length() >= 4 else {
        raise Invalid("codestream part")
      }
      let index = payload.unsafe_read_uint32_be(0)
      guard (index & 0x7fffffffU).reinterpret_as_int() == fragments.length() else {
        raise Invalid("codestream part number")
      }
      fragments.push(payload[4:])
      total += payload.length() - 4
      complete = index >> 31 != 0U
    }
  }
  guard complete else { raise Truncated("missing codestream or final part") }
  if fragments.length() == 1 {
    return fragments[0]
  }
  // Only a fragmented stream needs a copy. Its total is bounded by the
  // disjoint box extents checked above.
  let buffer = FixedArray::make(total, b'\x00')
  let mut cursor = 0
  for part in fragments {
    buffer.blit_from_bytesview(cursor, part)
    cursor += part.length()
  }
  Bytes::from_array(buffer[:])[:]
}
