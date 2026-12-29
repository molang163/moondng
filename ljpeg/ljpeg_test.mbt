// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "all precisions, channel counts and predictors round trip in frame order" {
  let mut seed = 737
  for bits in 2..<=16 {
    let mask = (1 << bits) - 1
    for channels in 1..<=4 {
      let samples = FixedArray::makei(9 * 7 * channels, i => {
        seed = seed * 1664525 + 1013904223
        let v = match i {
          0 => 0
          1 => mask
          2 => 1 << (bits - 1)
          _ => (seed >> 9) & mask
        }
        v.to_uint16()
      })
      for predictor in 1..<=7 {
        let stream = @ljpeg.encode(
          samples,
          width=9,
          height=7,
          channels~,
          bits~,
          predictor~,
        )
        let header = @ljpeg.read_header(stream)
        assert_eq(
          (header.width, header.height, header.channels),
          (9, 7, channels),
        )
        assert_eq((header.bits, header.predictor), (bits, predictor))
        let image = @ljpeg.decode(stream)
        assert_eq(image.header, header)
        assert_eq(image.samples, samples)
      }
    }
  }
}

///|
test "auto chooses above for repeated rows and the gradient for a plane" {
  for (dy, expected) in [(0, 2), (29, 4)] {
    let samples = FixedArray::makei(24, i => {
      (10 + i % 6 * 7 + i / 6 * dy).to_uint16()
    })
    let stream = @ljpeg.encode(samples, width=6, height=4, channels=1, bits=16)
    let image = @ljpeg.decode(stream)
    assert_eq(image.header.predictor, expected)
    assert_eq(image.samples, samples)
  }
  for (w, h) in [(1, 1), (1, 4), (4, 1)] {
    let samples = FixedArray::makei(w * h, i => i.to_uint16())
    let stream = @ljpeg.encode(samples, width=w, height=h, channels=1, bits=2)
    assert_eq(@ljpeg.decode(stream).samples, samples)
  }
}

///|
test "a header prefix is sufficient and a single changed predictor changes a known sample" {
  // The four differences are +1, -5, -3, +2. The last sample uses
  // the selected predictor. Pt=2 appends two zero bits to each value.
  let start = b"\xff\xd8\xff\xc4\x00\x17\x00\x00\x00\x04" +
    Bytes::make(13, 0) +
    b"\x00\x01\x02\x03" +
    b"\xff\xc3\x00\x0b\x0a\x00\x02\x00\x02\x01\x00\x11\x00" +
    b"\xff\xda\x00\x08\x01\x00\x00"
  for i, last in [128, 126, 131, 123, 125, 124, 127] {
    let prefix = start + Bytes::from_array([(i + 1).to_byte(), 0, 2])
    let header = @ljpeg.read_header(prefix)
    assert_eq((header.predictor, header.point_transform), (i + 1, 2))
    let image = @ljpeg.decode(prefix + b"\x36\x90\xaf\xff\xd9")
    assert_eq(image.header, header)
    assert_eq(image.samples, [516, 496, 504, (last << 2).to_uint16()])
  }
}

///|
fn[T] failure(f : () -> T raise @ljpeg.JpegError) -> @ljpeg.JpegError raise {
  ignore(f()) catch {
    err => return err
  }
  fail("unexpected SOF3 success")
}

///|
test "row restarts reset the predictor and require the right RST sequence" {
  let start = b"\xff\xd8\xff\xc3\x00\x0b\x08\x00\x05\x00\x02\x01\x00\x11\x00" +
    b"\xff\xc4\x00\x14\x00\x01" +
    Bytes::make(15, 0) +
    b"\x01" +
    b"\xff\xdd\x00\x04\x00\x04\xff\xda\x00\x08\x01\x00\x00\x02\x00\x00"
  let image = @ljpeg.decode(start + b"\x45\xff\xd0\x01\xff\xd1\x5f\xff\xd9")
  assert_eq(image.header.restart_interval, 4)
  assert_eq(image.samples, [129, 128, 130, 129, 127, 126, 126, 127, 129, 130])
  let bad = failure(() => {
    @ljpeg.decode(start + b"\x45\xff\xd0\x01\xff\xd2\x5f\xff\xd9")
  })
  assert_true(bad is @ljpeg.JpegError::Invalid(_))
}

///|
test "no prefix truncation succeeds and a frame cannot lie about its size" {
  let stream = @ljpeg.encode(
    [0, 32768, 65535, 1],
    width=2,
    height=2,
    channels=1,
    bits=16,
  )
  for n in 0..<stream.length() {
    ignore(failure(() => @ljpeg.decode(stream[:n].to_owned())))
  }
  let cut = failure(() => @ljpeg.decode(stream[:stream.length() - 1].to_owned()))
  assert_true(cut is @ljpeg.JpegError::Truncated(_))
  let extra = failure(() => @ljpeg.decode(stream + b"\x00"))
  assert_true(extra is @ljpeg.JpegError::Invalid(_))
  let sof0 = failure(() => @ljpeg.read_header(b"\xff\xd8\xff\xc0"))
  assert_true(sof0 is @ljpeg.JpegError::Unsupported(_))
  let huge = stream[:7].to_owned() +
    b"\xff\xff\xff\xff" +
    stream[11:].to_owned()
  let limit = failure(() => @ljpeg.decode(huge))
  assert_true(limit is @ljpeg.JpegError::LimitExceeded(_))
  let short = stream[:7].to_owned() +
    b"\x27\x10\x27\x10" +
    stream[11:].to_owned()
  assert_eq(@ljpeg.read_header(short).width, 10000)
  let few = failure(() => @ljpeg.decode(short))
  assert_true(few is @ljpeg.JpegError::Truncated(_))
}

///|
test "reject options, shape and sample values before encoding" {
  for
    (width, height, channels, bits, predictor) in [
      (0, 1, 1, 8, 1),
      (1, 65536, 1, 8, 1),
      (1, 1, 0, 8, 1),
      (1, 1, 5, 8, 1),
      (1, 1, 1, 1, 1),
      (1, 1, 1, 17, 1),
      (1, 1, 1, 8, 0),
      (1, 1, 1, 8, 8),
      (1, 2, 1, 8, 1),
    ] {
    let bad = failure(() => {
      @ljpeg.encode([0], width~, height~, channels~, bits~, predictor~)
    })
    assert_true(bad is @ljpeg.JpegError::InvalidArgument(_))
  }
  let value = failure(() => {
    @ljpeg.encode([256], width=1, height=1, channels=1, bits=8)
  })
  assert_true(value is @ljpeg.JpegError::InvalidArgument(_))
  let limit = failure(() => {
    @ljpeg.encode([], width=65535, height=65535, channels=4, bits=16)
  })
  assert_true(limit is @ljpeg.JpegError::LimitExceeded(_))
}

///|
test "large grouped and separate scans keep the preceding row and check the last scan" {
  // 1024 x 513 x 2 just crosses the threshold for the rolling decode.
  // Both planes have 2x2 sampling. A grouped MCU pads the bottom row.
  // Category 1 has code 0. Four +1 differences are 0x55, four -1 are 0.
  let start = b"\xff\xd8\xff\xc3\x00\x0e\x10\x02\x01\x04\x00\x02\x00\x22\x00\x01\x22\x00" +
    b"\xff\xc4\x00\x14\x00\x01" +
    Bytes::make(15, 0) +
    b"\x01"
  let grouped = start +
    b"\xff\xda\x00\x0a\x02\x00\x00\x01\x00\x02\x00\x00" +
    Bytes::make(1024 * 514 * 2 / 4, 0x55)
  let split = start +
    b"\xff\xda\x00\x08\x01\x00\x00\x02\x00\x00" +
    Bytes::make(1024 * 513 / 4, 0x55) +
    b"\xff\xda\x00\x08\x01\x01\x00\x02\x00\x00" +
    Bytes::make(1024 * 513 / 4, 0)
  for (body, sign) in [(grouped, 1), (split, -1)] {
    let image = @ljpeg.decode(body + b"\xff\xd9")
    assert_eq(image.samples.length(), 1024 * 513 * 2)
    for y in [0, 1, 2, 511, 512] {
      for x in [0, 1, 1023] {
        let pos = (y * 1024 + x) * 2
        assert_eq(image.samples[pos].to_int(), 32768 + x + y + 1)
        assert_eq(image.samples[pos + 1].to_int(), 32768 + sign * (x + y + 1))
      }
    }
    let corrupt = body[:body.length() - 1].to_owned() + b"\x80\xff\xd9"
    ignore(failure(() => @ljpeg.decode(corrupt)))
  }
}
