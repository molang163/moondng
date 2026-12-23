// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DNG's on-disk checksum format requires MD5 (RFC 1321 §3). Keep it
// private to the file reader. A checksum is not proof of authorship.
priv struct DngMd5 {
  mut a : UInt32
  mut b : UInt32
  mut c : UInt32
  mut d : UInt32
  words : FixedArray[UInt32]
  mut length : Int32
}

///|
fn DngMd5::new() -> DngMd5 {
  {
    a: 0x67452301U,
    b: 0xefcdab89U,
    c: 0x98badcfeU,
    d: 0x10325476U,
    words: FixedArray::make(16, 0U),
    length: 0,
  }
}

///|
// floor(2^32 * abs(sin(i + 1))) for i = 0..63.
let md5_sine : FixedArray[UInt32] = [
  0xd76aa478U, 0xe8c7b756U, 0x242070dbU, 0xc1bdceeeU, 0xf57c0fafU, 0x4787c62aU, 0xa8304613U,
  0xfd469501U, 0x698098d8U, 0x8b44f7afU, 0xffff5bb1U, 0x895cd7beU, 0x6b901122U, 0xfd987193U,
  0xa679438eU, 0x49b40821U, 0xf61e2562U, 0xc040b340U, 0x265e5a51U, 0xe9b6c7aaU, 0xd62f105dU,
  0x02441453U, 0xd8a1e681U, 0xe7d3fbc8U, 0x21e1cde6U, 0xc33707d6U, 0xf4d50d87U, 0x455a14edU,
  0xa9e3e905U, 0xfcefa3f8U, 0x676f02d9U, 0x8d2a4c8aU, 0xfffa3942U, 0x8771f681U, 0x6d9d6122U,
  0xfde5380cU, 0xa4beea44U, 0x4bdecfa9U, 0xf6bb4b60U, 0xbebfbc70U, 0x289b7ec6U, 0xeaa127faU,
  0xd4ef3085U, 0x04881d05U, 0xd9d4d039U, 0xe6db99e5U, 0x1fa27cf8U, 0xc4ac5665U, 0xf4292244U,
  0x432aff97U, 0xab9423a7U, 0xfc93a039U, 0x655b59c3U, 0x8f0ccc92U, 0xffeff47dU, 0x85845dd1U,
  0x6fa87e4fU, 0xfe2ce6e0U, 0xa3014314U, 0x4e0811a1U, 0xf7537e82U, 0xbd3af235U, 0x2ad7d2bbU,
  0xeb86d391U,
]

///|
let md5_rotations : FixedArray[Int32] = [
  7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21,
]

///|
fn DngMd5::block(self : DngMd5) -> Unit {
  let mut a = self.a
  let mut b = self.b
  let mut c = self.c
  let mut d = self.d
  for i in 0..<64 {
    let round = i >> 4
    let (mix, j) = match round {
      0 => ((b & c) | (b.lnot() & d), i)
      1 => ((b & d) | (c & d.lnot()), (5 * i + 1) & 15)
      2 => (b ^ c ^ d, (3 * i + 5) & 15)
      _ => (c ^ (b | d.lnot()), (7 * i) & 15)
    }
    let word = a + mix + self.words[j] + md5_sine[i]
    let shift = md5_rotations[4 * round + (i & 3)]
    let sum = b + ((word << shift) | (word >> (32 - shift)))
    a = d
    d = c
    c = b
    b = sum
  }
  self.a += a
  self.b += b
  self.c += c
  self.d += d
}

///|
// All DNG sample streams use uniform, naturally aligned little-endian
// words. The largest supported pixel stream is 300M × 4 bytes.
fn DngMd5::push(self : DngMd5, v : UInt32, size : Int32) -> Unit {
  let index = (self.length >> 2) & 15
  let shift = (self.length & 3) * 8
  self.words[index] = if shift == 0 {
    v
  } else {
    self.words[index] | (v << shift)
  }
  self.length += size
  if (self.length & 63) == 0 {
    self.block()
  }
}

///|
fn DngMd5::update(self : DngMd5, bytes : BytesView) -> Unit {
  let mut rest = bytes
  while !rest.is_empty() && (self.length & 3) != 0 {
    self.push(rest[0].to_uint(), 1)
    rest = rest[1:]
  }
  while rest is [u32le(word), .. tail] {
    self.push(word, 4)
    rest = tail
  }
  for b in rest {
    self.push(b.to_uint(), 1)
  }
}

///|
fn DngMd5::finish(self : DngMd5) -> Bytes {
  let length = self.length.reinterpret_as_uint()
  self.push(0x80, 1)
  while (self.length & 63) != 56 {
    self.push(0, 1)
  }
  self.push(length << 3, 4)
  self.push(length >> 29, 4)
  let out = @buffer.Buffer(capacity=16)
  out.write_uint_le(self.a)
  out.write_uint_le(self.b)
  out.write_uint_le(self.c)
  out.write_uint_le(self.d)
  out.to_bytes()
}

///|
fn dng_md5(data : BytesView) -> Bytes {
  let digest = DngMd5::new()
  digest.update(data)
  digest.finish()
}
