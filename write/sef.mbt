// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Samsung SEF 107 lies outside TIFF. The footer locates the little-endian
// index, whose entries point backwards from SEFH. Only copy a complete
// contiguous chain of matching records, never an arbitrary file suffix.
fn samsung_tail(source : Bytes) -> BytesView {
  let end = source.length() - 8
  guard end >= 24 &&
    source[end + 4:].equal_to_bytes(b"SEFT") &&
    source[end:end + 4] is [i32le(size)] &&
    size >= 24 &&
    size <= end &&
    size % 12 == 0 else {
    return b""[:]
  }
  let head = end - size
  guard source[head:head + 4].equal_to_bytes(b"SEFH") &&
    source[head + 4:head + 12] is [i32le(107), i32le(count)] &&
    count == size / 12 - 1 else {
    return b""[:]
  }
  let mut start = head
  for i in 0..<count {
    let at = end - 12 * (i + 1)
    guard source[at:at + 12] is [i32le(code), i32le(back), i32le(len)] &&
      len >= 9 &&
      len <= start - 8 &&
      back == head - start + len &&
      source[start - len:start - len + 8] is [i32le(kind), i32le(name)] &&
      kind == code &&
      name > 0 &&
      name <= len - 8 else {
      return b""[:]
    }
    start -= len
  }
  source[start:]
}
