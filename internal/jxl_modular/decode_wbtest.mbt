// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "one group reconstructs flat and varying planes without scaling" {
  for
    (w, h, ch, bits) in [
      (1, 1, 1, 8),
      (3, 4, 1, 16),
      (34, 31, 3, 8),
      (256, 256, 3, 16),
    ] {
    for mode in 0..<3 {
      let pixels : FixedArray[UInt16] = FixedArray::makei(w * h * ch, i => {
        let k = i / ch
        let code = match mode {
          0 => 0
          1 => k * 65521 + i % ch
          _ => ((i * 40503) ^ (k >> 5)) + k * k
        }
        (code & ((1 << bits) - 1)).to_uint16()
      })
      let data = @enc.encode(pixels, w, h, ch, bits)
      let image = decode(data)
      assert_eq(image.header, read_header(data))
      assert_true(image.samples == pixels)
    }
  }
}

///|
test "Bayer west-west and binary16 bit patterns from the local writer" {
  let samples : FixedArray[UInt16] = [
    0, 0x8000, 1, 32769, 65535, 42, 8, 9, 999, 0x7c00,
  ]
  for bayer in [true, false] {
    let stream = @enc.encode(samples, 5, 2, 1, 16, bayer~, floating=!bayer)
    let image = decode(stream)
    assert_true(image.samples == samples)
  }
}

///|
// One shared gradient leaf. Each 256-pixel group uses one literal zero
// and a run of 255. The final group has room for just the literal.
test "prefix runs end at a group boundary" {
  let head = b"\xff\x0a\x00\x80\x00\x04\x08\x8a\x0b\x01\x08\x02" +
    b"\x01\x00\x38\x00\x00\x00\x40\x00\x04\x40\x00\xcb" +
    b"\x2f\x15\x2a\x02\xce\xff\x91\x3b\x14\x00\xee\x71" +
    b"\x00"
  let image = decode(head + b"\x23\x23\x03")
  assert_eq(image.samples.length(), 513)
  assert_true(image.samples.iter().all(x => x == 0))
  let long = head + b"\x23\x23\x13"
  assert_true((Ok(decode(long)) catch { e => Err(e) }) is Err(Invalid(_)))
}

///|
test "prefix construction rejects overfull and incomplete lengths" {
  let cases : Array[FixedArray[Int32]] = [[1, 1, 1], [2, 2], [0, 0]]
  for lengths in cases {
    assert_true(
      (Ok(Prefix::canonical(lengths)) catch { e => Err(e) }) is Err(Invalid(_)),
    )
  }
}
