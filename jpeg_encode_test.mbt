// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "CFA regrouping preserves row stride and stays within four components" {
  assert_eq(@ljpeg.layout(256, 96, 1, 2, 2), (128, 96, 2))
  assert_eq(@ljpeg.layout(256, 96, 1, 4, 2), (64, 96, 4))
  assert_eq(@ljpeg.layout(256, 96, 2, 4, 4), (128, 96, 4))
  assert_eq(@ljpeg.layout(256, 96, 3, 2, 2), (256, 96, 3))
  assert_eq(@ljpeg.layout(256, 96, 1, 6, 6), (256, 96, 1))
  assert_eq(@ljpeg.layout(256, 96, 3, 0, 0), (256, 96, 3))
  assert_eq(@ljpeg.layout(6, 1, 1, 4, 4), (3, 1, 2))
  assert_eq(@ljpeg.layout(5, 1, 1, 2, 2), (5, 1, 1))
}

///|
// Wrap a single strip for the public DNG decoder. The TIFF raster can
// also describe adjacent sites grouped into JPEG components.
fn round_trip(
  data : FixedArray[UInt16],
  width : Int32,
  height : Int32,
  planes : Int32,
  bits : Int32,
  cfa~ : Int32 = 0,
) -> Bytes raise {
  let (w, h, n) = @ljpeg.layout(width, height, planes, cfa, cfa)
  let jpeg = @ljpeg.encode(data, w, h, n, bits)
  let header = Array::make(144, b'\x00')
  fn set(at : Int32, v : Int32) -> Unit {
    header[at] = v.to_byte()
    header[at + 1] = (v >> 8).to_byte()
  }
  let tags = [
    (256, 3, 1, width),
    (257, 3, 1, height),
    (258, 3, planes, 136),
    (259, 3, 1, 7),
    (262, 3, 1, 34892),
    (273, 4, 1, header.length()),
    (277, 3, 1, planes),
    (278, 3, 1, height),
    (279, 4, 1, jpeg.length()),
    (50706, 1, 4, 0x0101),
  ]
  set(0, 0x4949)
  set(2, 42)
  set(4, 8)
  set(8, tags.length())
  for i, tag in tags {
    let p = 10 + 12 * i
    set(p, tag.0)
    set(p + 2, tag.1)
    set(p + 4, tag.2)
    set(p + 8, tag.3)
    set(p + 10, tag.3 >> 16)
  }
  let depths = if planes <= 2 { 10 + 2 * 12 + 8 } else { 136 }
  for c in 0..<planes {
    set(depths + 2 * c, bits)
  }
  let image = @moondng.decode(Bytes::from_array(header) + jpeg)
  assert_eq(image.samples.length(), data.length())
  for i in 0..<data.length() {
    assert_eq(image.samples[i], data[i])
  }
  jpeg
}

///|
test "interleaved random samples and first-column predictions at every precision" {
  let mut seed = 1234567
  for bits in 8..<=16 {
    for components in 1..<=4 {
      for (w, h) in [(1, 17), (31, 9)] {
        let data = FixedArray::makei(w * h * components, _ => {
          seed = seed * 1664525 + 1013904223
          ((seed >> (32 - bits)) & ((1 << bits) - 1)).to_uint16()
        })
        ignore(round_trip(data, w, h, components, bits))
      }
    }
  }
}

///|
test "category 16 takes no magnitude bits, padding uses ones, and FF is stuffed" {
  let one = round_trip([0], 1, 1, 1, 16)
  assert_true(one.has_suffix(b"\x01\x00\x00\x7f\xff\xd9"))
  let eight = round_trip([0, 32768, 0, 32768, 0, 32768, 0, 32768], 8, 1, 1, 16)
  assert_true(eight.has_suffix(b"\x01\x00\x00\x00\xff\xd9"))
  let stuffed = round_trip([65535], 1, 1, 1, 16)
  assert_true(stuffed.has_suffix(b"\x7f\xff\x00\xff\xd9"))
  let sites : FixedArray[UInt16] = [
    0, 65535, 65535, 0, 32767, 32768, 65535, 0, 0, 65535, 32768, 32767,
  ]
  for cfa in [2, 4] {
    ignore(round_trip(sites, 4, 3, 1, 16, cfa~))
  }
}

///|
test "a skewed 17-category histogram still fits JPEG's 16-bit code limit" {
  // Fibonacci weights produce a 17-level tree including the dummy leaf.
  let samples : Array[UInt16] = []
  let mut v = 32768
  for i = 0, a = 1, b = 2; i < 17; i = i + 1, a = b, b = a + b {
    let delta = if i == 16 { 0 } else { 1 << (15 - i) }
    for _ in 0..<a {
      v = (v + delta) & 65535
      samples.push(v.to_uint16())
    }
  }
  let data = FixedArray::from_array(samples)
  ignore(round_trip(data, data.length(), 1, 1, 16))
}
