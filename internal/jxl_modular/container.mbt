// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// The lossless writer can emit a stream larger than an individual
// bit-addressed section (160 million samples, up to 31 bits per sample).
const MAX_STREAM_BYTES : Int32 = 640 * 1024 * 1024

///|
const MAX_SECTION_BYTES : Int32 = 128 * 1024 * 1024

///|
fn codestream(data : BytesView) -> BytesView raise DecodeError {
  guard data.length() <= MAX_STREAM_BYTES else {
    raise LimitExceeded("input bytes")
  }
  unbox(data, tiff=false, padded=None)
}

///|
/// ISO/IEC 18181-2. Leave raw streams and single codestream boxes in
/// place. The caller may opt in to TIFF padding after the final box.
/// This never removes bytes from a payload, including a box of size 0.
fn unbox(
  data : BytesView,
  tiff~ : Bool,
  padded~ : Ref[Bool]?,
) -> BytesView raise DecodeError {
  guard data.length() >= 2 else { raise Truncated("signature") }
  if data[:2] == b"\xff\x0a" {
    return data
  }
  let prefix = b"\x00\x00\x00\x0cJXL \x0d\x0a\x87\x0a"
  guard data.length() >= prefix.length() else {
    raise Truncated("container header")
  }
  guard data[:prefix.length()] == prefix else { raise Invalid("signature") }
  let fragments = @buffer.Buffer()
  let mut single : BytesView? = None
  let mut parts = 0
  let mut complete = false
  let mut offset = prefix.length()
  let mut boxes = 0
  while offset < data.length() {
    if tiff && complete && data[offset:].iter().all(byte => byte == 0) {
      if padded is Some(flag) {
        flag.val = true
      }
      break
    }
    boxes += 1
    guard tiff || boxes <= 65536 else { raise LimitExceeded("box count") }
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
    guard (boxes == 1) == (kind == b"ftyp") && kind != b"JXL " else {
      raise Invalid("misplaced signature or file type")
    }
    if kind == b"ftyp" {
      guard payload.length() >= 12 &&
        payload.length() % 4 == 0 &&
        payload[:4] == b"jxl " else {
        raise Invalid("file type")
      }
    } else if kind == b"jxlc" {
      guard !complete && parts == 0 else {
        raise Invalid("duplicate codestream")
      }
      single = Some(payload)
      complete = true
    } else if kind == b"jxlp" {
      guard !complete && payload.length() >= 4 else {
        raise Invalid("codestream part")
      }
      let index = payload.unsafe_read_uint32_be(0)
      guard (index & 0x7fffffffU).reinterpret_as_int() == parts else {
        raise Invalid("codestream part number")
      }
      guard tiff ||
        payload.length() - 4 <= MAX_SECTION_BYTES - fragments.length() else {
        raise LimitExceeded("codestream fragments")
      }
      parts += 1
      fragments.write_bytesview(payload[4:])
      complete = index >> 31 != 0U
    }
  }
  guard complete else { raise Truncated("missing codestream or final part") }
  if single is Some(stream) {
    return stream
  }
  fragments.to_bytes()[:]
}
