// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0

///|
test "read back every precision with partial groups in both directions" {
  for bits in 8..<=16 {
    for channels in [1, 3] {
      let width = 257
      let height = if bits == 12 { 259 } else { 7 }
      let n = width * height * channels
      let mask = (1 << bits) - 1
      let input : FixedArray[UInt16] = FixedArray::makei(n, i => {
        if i == 0 {
          0
        } else if i == n - 1 {
          mask.to_uint16()
        } else {
          ((i * 65521 + (i >> 2)) & mask).to_uint16()
        }
      })
      let data = @jxl.encode(
        input,
        width~,
        height~,
        channels~,
        bits~,
        linear=bits != 8,
      )
      let header = @jxl.read_header(data)
      assert_eq(header.width, width)
      assert_eq(header.height, height)
      assert_eq(header.channels, channels)
      assert_eq(header.bit_depth, bits)
      assert_false(header.floating)
      let out : FixedArray[UInt16] = FixedArray::make(n, 0)
      assert_eq(@jxl.decode_into(data, out), header)
      let decoded = @jxl.decode(data)
      assert_eq(decoded.header, header)
      for i, sample in input {
        guard out[i] == sample && decoded.samples[i] == sample else {
          fail("sample \{i}, depth \{bits}, channels \{channels}")
        }
      }
    }
  }
}

///|
test "damaged data and the wrong output length do not report success" {
  let data = @jxl.encode([12, 65, 4095], width=3, height=1, channels=1, bits=12)
  for end in 0..<data.length() {
    try @jxl.decode(data[:end]) catch {
      _ => ()
    } noraise {
      _ => fail("truncation accepted at \{end}")
    }
  }
  for n in [2, 4] {
    let out : FixedArray[UInt16] = FixedArray::make(n, 4)
    try @jxl.decode_into(data, out) catch {
      Invalid(_) => ()
      e => fail(Show::to_string(e))
    } noraise {
      _ => fail("wrong output length accepted")
    }
    for v in out {
      assert_eq(v.to_int(), 4)
    }
  }
}
