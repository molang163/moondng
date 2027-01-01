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
      let out : FixedArray[UInt16] = FixedArray::make(pixels.length(), 0xffff)
      assert_eq(decode_into(data, out), image.header)
      assert_true(out == pixels)
    }
  }
}

///|
test "reject short and oversized output before writing any sample" {
  for n in [47, 49] {
    let out : FixedArray[UInt16] = FixedArray::make(n, 0xffff)
    assert_true(
      (Ok(decode_into(ans_row, out)) catch { e => Err(e) })
      is Err(Invalid("output length")),
    )
    for v in out {
      assert_eq(v.to_int(), 65535)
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
  // The last group starts with a copy from its own zero history.
  assert_true(decode(long).samples == image.samples)
  assert_true(
    (Ok(decode(long[:long.length() - 1].to_owned())) catch { e => Err(e) })
    is Err(_),
  )
}

///|
test "the final prefix run may outlive the plane but cannot hide nonzero padding" {
  let head = b"\xff\x0a\x10\x00\x12\xe0\x07\x28\x5a\x04\x08\x02\x01\x00\x44\x00" +
    b"\x89\xfc\x52\xa1\x22\xe0\x0c\xf0\xf0\x21\x05"
  let image = decode(head + b"\x00\xf0\x63\x00\x00\x0c")
  assert_eq(image.samples.length(), 30)
  for i, v in image.samples {
    assert_eq(v.to_int(), i / 10 + i % 10)
  }
  let bad = head + b"\x22\xf0\xc3\x00\x00\x0c"
  assert_true((Ok(decode(bad)) catch { e => Err(e) }) is Err(_))
}

///|
test "implicit palette entries work without a stored colour" {
  let data = b"\xff\x0a\x18\x40\x10\x50\x5c\x08\x08\x00\x01\x00\x44\x00\x59\x20" +
    b"\x00\x00\xf9\xa5\x42\x85\x3f\xa4\x04\x64\xab\xaa\xaa\x02\x00"
  let image = decode(data)
  let first = b"\x5f\x20\x20\x9f\x20\x20\xdf\x20\x20\x20\x5f\x20\x5f\x5f\x20\x9f\x5f\x20"
  let rest = b"\x5f\x20\x20\xdf\x20\x20\x9f\x20\x20\x20\x5f\x20\x20\x5f\x20\x9f\x5f\x20"
  let expected = first + rest + rest + rest
  assert_eq(image.samples.length(), expected.length())
  for i, v in image.samples {
    assert_eq(v.to_int(), expected[i].to_int())
  }
}

///|
// One 16-bit extension, two unit residuals and a repeat across two rows.
test "gradient residuals combine prefix and extra bits up to the final byte" {
  let data = b"\xff\x0a\x10\x00\x12\xe0\x07\x28\x5a\x04\x08\x02\x01\x00\x44\x00" +
    b"\x89\xfc\x52\xa1\x22\xe0\x0c\xf0\xf0\x21\x05\x22\xf0\x63\x00\x00" +
    b"\x0c"
  let image = decode(data)
  assert_eq(image.samples.length(), 30)
  for i, v in image.samples {
    assert_eq(v.to_int(), 32768 + i / 10 + i % 10)
  }
  // Shorten the TOC along with the stream. Lookahead is not data.
  for end in 30..<33 {
    let size = ((end - 16) * 4).to_byte()
    let short = data[:14].to_owned() +
      Bytes::from_array([size, 0]) +
      data[16:end].to_owned()
    assert_true((Ok(decode(short)) catch { e => Err(e) }) is Err(_))
  }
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

///|
// Canonical lengths 1, 2, ..., 15, 15. Tokens 15, 10, 0, 11, 14, 9, 1, 15
// cross the short-lookup boundary repeatedly, including in the last byte.
test "gradient short lookup defers long codewords without consuming a bit" {
  let table = Prefix::canonical(FixedArray::makei(16, i => (i + 1).min(15)))
  let config : Hybrid = { split: 0, msb: 0, lsb: 0, }
  let code : EntropyCode = {
    contexts: [0],
    configs: [config],
    tables: [table],
    ans: [],
    first_run: 32768,
    min_run: 0,
    length: config,
  }
  let data = b"\xff\xff\x15\xe1\x7f\x72\xfd\xdf\x65\xff\x3f\x03\xf1\x5f\x53\xff\xff\x15\x01"
  let r = Reader::new(data)
  let result = FixedArray::make(8, 0)
  code.start(r, pixels=true).gradient_plane(0, 8, 1, result, 0)
  assert_eq(r.bit, 149)
  assert_true(
    result == [-8470, -8029, -8029, -8745, -4390, -4557, -4558, -13028],
  )
}
