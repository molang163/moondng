// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn main {
  // A 2x2 SOF3 frame with predictor 1 and four Huffman symbols.
  let data = b"\xff\xd8\xff\xc4\x00\x17\x00\x00\x00\x04" +
    Bytes::make(13, 0) +
    b"\x00\x01\x02\x03" +
    b"\xff\xc3\x00\x0b\x08\x00\x02\x00\x02\x01\x00\x11\x00" +
    b"\xff\xda\x00\x08\x01\x00\x00\x01\x00\x00\x36\x90\xaf\xff\xd9"
  let codes = @dng.decode_lossless_jpeg(data, samples=4)
  for code in codes {
    println(code.to_int())
  }
}
