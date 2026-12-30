// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0

///|
test "invalid dimensions, shapes, bit depths and samples fail before encoding" {
  for
    (w, h, c, n) in [
      (0, 1, 1, 8),
      (-1, 1, 1, 8),
      (1, 0, 1, 8),
      (1, 1, 2, 8),
      (1, 1, 4, 8),
      (1, 1, 1, 7),
      (1, 1, 1, 17),
      (1, 2, 1, 8),
    ] {
    try @jxl.encode([0], width=w, height=h, channels=c, bits=n) catch {
      InvalidArgument(_) => ()
      e => fail(Show::to_string(e))
    } noraise {
      _ => fail("bad shape accepted")
    }
  }
  for n in 8..<16 {
    try
      @jxl.encode([(1 << n).to_uint16()], width=1, height=1, channels=1, bits=n)
    catch {
      InvalidArgument(_) => ()
      e => fail(Show::to_string(e))
    } noraise {
      _ => fail("out-of-range sample accepted")
    }
  }
}

///|
test "reject oversized images before multiplying dimensions or inspecting samples" {
  for (w, h) in [(262145, 1), (1, 2147483647), (65536, 65536), (16000, 10001)] {
    try @jxl.encode([], width=w, height=h, channels=1, bits=16) catch {
      LimitExceeded(_) => ()
      e => fail(Show::to_string(e))
    } noraise {
      _ => fail("oversized image accepted")
    }
  }
}

///|
test "one frame for gray and RGB, including partial and narrow groups" {
  for (w, h) in [(1, 1), (256, 256), (1, 257), (513, 3), (3, 2049), (8193, 1)] {
    for channels in [1, 3] {
      for bits in [8, 10, 12, 16] {
        let mask = (1 << bits) - 1
        let samples = FixedArray::makei(w * h * channels, i => {
          ((i * 65521) & mask).to_uint16()
        })
        let data = @jxl.encode(samples, width=w, height=h, channels~, bits~)
        assert_true(data[:].has_prefix(b"\xff\x0a"))
        assert_true(data.length() > 12)
      }
    }
  }
}

///|
// djxl 0.13 decoded each of these streams to the exact input codes.
// These byte comparisons run on targets with no file system or djxl.
test "16-bit gradient, reversible RGB and a partial last group" {
  let rgb : FixedArray[UInt16] = [
    1, 1, 1, 0, 0, 0, 0, 0, 0, 65535, 65535, 65535,
  ]
  assert_eq(
    @jxl.encode(rgb, width=2, height=2, channels=3, bits=16, linear=true),
    b"\xff\x0a\x08\x00\x02\xe0\x07\xa0\x68\x11\x08\x02\x01\x00\x88\x00\x19\x00\xf9\xa5\x42\x85\x92\x15\xa8\x2a\xa2\xaa\x2a\x24\x06\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xe0\xd5\xfd\xff\x00",
  )
  let edge : FixedArray[UInt16] = FixedArray::make(257, 0)
  edge[256] = 65535
  assert_eq(
    @jxl.encode(edge, width=257, height=1, channels=1, bits=16, linear=true),
    b"\xff\x0a\x00\x00\x00\xe2\x07\x28\x5a\x04\x08\x02\x01\x00\x18\x00\x00\x00\x80\x01\x28\x00\x89\xfc\x52\xa1\x42\x09\x22\xbf\x54\xa8\x50\x02\x22\xbf\x54\xa8\x50\xb2\x42\x84\xfe\x7f",
  )
  assert_eq(
    @jxl.encode([255, 0, 0, 0, 128, 255], width=2, height=1, channels=3, bits=8),
    b"\xff\x0a\x00\x00\x02\x00\x80\xe2\x46\x08\x02\x01\x00\x68\x00\x89\xfc\x52\xa1\x42\x49\x0a\xaa\x8a\xa8\xaa\x8a\x00\x00\x00\x00\x00\x00\x00\x80\x90\x5f\xbf\x01\xf1\x03",
  )
}
