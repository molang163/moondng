// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// A tiny BigTIFF for the public API examples. IFD 0 describes one RGGB
// strip, with a 1x1 RGB preview in a SubIFD. All offsets fit in 16 bits.
fn example_dng() -> Bytes {
  let data = Array::make(1024, b'\x00')
  fn put(p : Int32, n : Int32) -> Unit {
    data[p] = n.to_byte()
    data[p + 1] = (n >> 8).to_byte()
  }
  fn directory(
    pos : Int32,
    tags : Array[(Int32, Int32, Int32, Int32)],
  ) -> Unit {
    put(pos, tags.length())
    for i, (tag, kind, count, value) in tags {
      let p = pos + 8 + 20 * i
      put(p, tag)
      put(p + 2, kind)
      put(p + 4, count)
      put(p + 12, value)
      put(p + 14, value >> 16)
      if tag == 258 && count == 3 {
        put(p + 16, value)
      }
    }
  }
  put(0, 0x4949)
  put(2, 43)
  put(4, 8)
  put(8, 16)
  // Tag, type, count and inline value or byte offset.
  directory(16, [
    (254, 4, 1, 0),
    (256, 4, 1, 4),
    (257, 4, 1, 4),
    (258, 3, 1, 8),
    (259, 3, 1, 1),
    (262, 3, 1, 32803),
    (273, 4, 1, 1008),
    (274, 3, 1, 1),
    (277, 3, 1, 1),
    (278, 4, 1, 4),
    (279, 4, 1, 16),
    (330, 18, 1, 544),
    (33421, 3, 2, 0x00020002),
    (33422, 1, 4, 0x02010100),
    (50706, 1, 4, 0x0701),
    (50707, 1, 4, 0x0701),
    (50708, 2, 5, 0x74736554),
    (50717, 4, 1, 255),
    (50721, 10, 9, 832),
    (50728, 5, 3, 904),
    (50778, 3, 1, 21),
    (50828, 7, 23, 928),
    (50973, 1, 16, 952),
  ])
  for i in 0..<9 {
    put(832 + 8 * i, if i % 4 == 0 { 1 } else { 0 })
    put(836 + 8 * i, 1)
  }
  // AsShotNeutral = (1, 1, 1). The archive is a single zlib block
  // containing "RAW", followed here by its OriginalRawFileDigest.
  for i in 0..<6 {
    put(904 + 4 * i, 1)
  }
  let packet = b"\x00\x00\x00\x03\x00\x00\x00\x0c\x00\x00\x00\x17\x78\x9c\x0b\x72\x0c\x07\x00\x01\xd2\x00\xeb"
  let digest = b"\x8d\x09\x28\x88\x4a\xed\x3e\xbd\x84\xcc\x27\x4d\x39\x6a\x17\xc0"
  for i, byte in packet {
    data[928 + i] = byte
  }
  for i, byte in digest {
    data[952 + i] = byte
  }
  directory(544, [
    (254, 4, 1, 1),
    (256, 4, 1, 1),
    (257, 4, 1, 1),
    (258, 3, 3, 0x00080008),
    (259, 3, 1, 1),
    (262, 3, 1, 2),
    (273, 4, 1, 1000),
    (277, 3, 1, 3),
    (278, 4, 1, 1),
    (279, 4, 1, 3),
    (284, 3, 1, 1),
  ])
  for i in 1000..<1024 {
    data[i] = b'\x80'
  }
  Bytes::from_array(data)
}
