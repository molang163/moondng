// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// The helpers only frame the markers. The entropy bits and expected
// samples below are hand-computed independently of the decoder.
fn jpeg_part(marker : Int32, payload : Bytes) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_byte(0xff)
  buf.write_byte(marker.to_byte())
  buf.write_uint16_be((payload.length() + 2).to_uint16())
  buf.write_bytesview(payload)
  buf.to_bytes()
}

///|
fn jpeg_frame(
  cols : Int32,
  rows : Int32,
  marker~ : Int32 = 0xc3,
  bits~ : Int32 = 8,
  channels~ : Bytes = b"\x00\x11\x00",
) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_byte(bits.to_byte())
  buf.write_uint16_be(rows.to_uint16())
  buf.write_uint16_be(cols.to_uint16())
  buf.write_byte((channels.length() / 3).to_byte())
  buf.write_bytesview(channels)
  jpeg_part(marker, buf.to_bytes())
}

///|
fn jpeg_table(
  symbols : Bytes,
  counts~ : Bytes = b"\x01",
  id~ : Int32 = 0,
) -> Bytes {
  Bytes::make(1, id.to_byte()) +
  counts +
  Bytes::make(16 - counts.length(), 0) +
  symbols
}

///|
fn jpeg_scan(
  predictor~ : Int32 = 1,
  point~ : Int32 = 0,
  selectors~ : Bytes = b"\x00\x00",
) -> Bytes {
  jpeg_part(
    0xda,
    Bytes::make(1, (selectors.length() / 2).to_byte()) +
    selectors +
    Bytes::from_array([predictor.to_byte(), 0, point.to_byte()]),
  )
}

///|
fn jpeg_read(
  body : Bytes,
  count : Int32,
  bits~ : Int32 = 8,
  legacy~ : Bool = false,
) -> Array[Int32] raise DngError {
  // A one-row DNG strip can contain a differently shaped JPEG raster.
  let data = b"\xff\xd8" + body + b"\xff\xd9"
  let out = decode_sof3(data, 0, data.length(), count, 1, bits, legacy)
  Array::makei(out.length(), i => out[i].to_int())
}

///|
fn jpeg_error(
  body : Bytes,
  count~ : Int32 = 1,
  bits~ : Int32 = 8,
  legacy~ : Bool = false,
) -> DngError raise {
  let _ = jpeg_read(body, count, bits~, legacy~) catch { e => return e }
  fail("unexpected JPEG success for \{body}")
}

///|
test "SOF3 predictors 1 through 7, signed half differences, point transform" {
  // The codes 000..011 denote categories 0..3. Differences +1,-5,-3,+2
  // produce c=129, b=124, a=126. The last prediction depends on Ss.
  let dht = jpeg_part(
    0xc4,
    jpeg_table(b"\x00\x01\x02\x03", counts=b"\x00\x00\x04"),
  )
  for pt in [0, 2] {
    let frame = jpeg_frame(2, 2, bits=8 + pt)
    for i, last in [128, 126, 131, 123, 125, 124, 127] {
      let body = dht +
        frame +
        jpeg_scan(predictor=i + 1, point=pt) +
        b"\x36\x90\xaf"
      let actual = jpeg_read(body, 4, bits=16)
      assert_eq(actual, [129 << pt, 124 << pt, 126 << pt, last << pt])
    }
  }
}

///|
test "SOF3 predicts independently for each interleaved component" {
  let frame = jpeg_frame(2, 2, channels=b"\x07\x11\x00\x0d\x11\x01")
  let dht = jpeg_part(0xc4, jpeg_table(b"\x01") + jpeg_table(b"\x02", id=1))
  let sos = jpeg_scan(selectors=b"\x07\x00\x0d\x10")
  // The two components receive (+1,-1,-1,+1) and (-3,+3,-2,+2).
  let stream = b"\xff\xd8\xff" +
    jpeg_part(0xe1, b"\xff\xd9") +
    frame +
    dht +
    jpeg_part(0xfe, b"note") +
    sos +
    b"\x40\xc2\xaf\xff\xd9"
  let data = b"before" + stream + b"after"
  let header = check_sof3(data, 6, stream.length(), 2, 4, 16)
  assert_eq(
    (
      header.precision,
      header.components,
      header.predictor,
      header.point_transform,
    ),
    (8, 2, 1, 0),
  )
  let actual = decode_sof3(data, 6, stream.length(), 2, 4, 8, false)
  assert_eq(Array::makei(8, i => actual[i].to_int()), [
    129, 125, 128, 128, 128, 123, 129, 125,
  ])
}

///|
test "paired predictor restarts independently after a vertical prediction" {
  let frame = jpeg_frame(3, 3, bits=12, channels=b"\x00\x11\x00\x01\x11\x00")
  let dht = jpeg_part(0xc4, jpeg_table(b"\x01") + jpeg_table(b"\x02", id=1))
  let scan = jpeg_scan(selectors=b"\x00\x00\x01\x10")
  // Differences by row: (-1,+3),(+1,-2),(+1,-3), then
  // (-1,+2),(+1,+3),(-1,+3). RST0 resets both components to 2048.
  let body = frame +
    dht +
    jpeg_part(0xdd, b"\x00\x06") +
    scan +
    b"\x1a\x50\x25\x8f\xff\xd0\x00\x83"
  assert_eq(jpeg_read(body, 18, bits=12), [
    2047, 2051, 2048, 2049, 2049, 2046, 2046, 2053, 2047, 2056, 2046, 2059, 2047,
    2045, 2046, 2047, 2045, 2045,
  ])
}

///|
test "paired predictor rejects either component outside its precision" {
  let frame = jpeg_frame(1, 1, channels=b"\x00\x11\x00\x01\x11\x00")
  let dht = jpeg_part(0xc4, jpeg_table(b"\x00") + jpeg_table(b"\x08", id=1))
  // Category 8 with magnitude 0x80: 128 + 128 exceeds 8 bits.
  for
    (selectors, data) in [
      (b"\x00\x10\x01\x00", b"\x40\x00"),
      (b"\x00\x00\x01\x10", b"\x20\x00"),
    ] {
    let body = frame + dht + jpeg_scan(selectors~) + data
    assert_true(
      jpeg_error(body, count=2) is Invalid("JPEG sample exceeds precision"),
    )
  }
}

///|
test "SOF3 four tables, byte stuffing and multiple scans in frame order" {
  let frame = jpeg_frame(
    1,
    1,
    channels=b"\x00\x11\x00\x01\x11\x00\x02\x11\x00\x03\x11\x00",
  )
  let tables = jpeg_table(b"\x00") +
    jpeg_table(b"\x01", id=1) +
    jpeg_table(b"\x02", id=2) +
    jpeg_table(b"\x03", id=3)
  let sos = jpeg_scan(selectors=b"\x00\x00\x01\x10\x02\x20\x03\x30")
  let start = frame + jpeg_part(0xc4, tables) + sos
  // 0 | 01 | 001 | 0111, then six pad bits and the stuffed zero.
  assert_eq(jpeg_read(start + b"\x25\xff\x00", 4), [128, 129, 126, 135])
  assert_true(jpeg_error(start + b"\x25\xff", count=4) is Invalid(_))
  let three = jpeg_frame(1, 2, channels=b"\x00\x11\x00\x01\x11\x00\x02\x11\x00")
  let first = three +
    jpeg_part(0xc4, jpeg_table(b"\x00")) +
    jpeg_scan(selectors=b"\x01\x00") +
    b"\x3f"
  let next = first + jpeg_part(0xc4, jpeg_table(b"\x01"))
  let last = jpeg_scan(selectors=b"\x00\x00\x02\x00") + b"\x44"
  assert_eq(jpeg_read(next + last, 6), [129, 128, 127, 130, 128, 126])
  for
    bad in [
      first,
      next + jpeg_scan(selectors=b"\x01\x00") + b"\x44",
      next + jpeg_scan(selectors=b"\x02\x00\x00\x00") + b"\x44",
    ] {
    assert_true(jpeg_error(bad, count=6) is Invalid(_))
  }
}

///|
test "SOF3 counts frame components separately from scan components" {
  let ids = @buffer.Buffer()
  let scans = @buffer.Buffer()
  for id in 0..<255 {
    ids.write_bytesview(Bytes::from_array([id.to_byte(), 0x11, 0]))
    scans.write_bytesview(
      jpeg_scan(selectors=Bytes::from_array([id.to_byte(), 0])),
    )
    scans.write_byte(if id % 2 == 0 { 0x7f } else { 0x3f })
  }
  let channels = ids.to_bytes()
  let dht = jpeg_part(0xc4, jpeg_table(b"\x01"))
  let frame = jpeg_frame(1, 1, channels~) + dht
  assert_eq(
    jpeg_read(frame + scans.to_bytes(), 255),
    Array::makei(255, i => if i % 2 == 0 { 129 } else { 127 }),
  )
  let five = jpeg_scan(selectors=b"\x00\x00\x01\x00\x02\x00\x03\x00\x04\x00")
  let small = jpeg_frame(1, 1, channels=channels[:15].to_owned()) + dht
  assert_true(jpeg_error(small + five + b"\x55\x7f", count=5) is Invalid(_))
}

///|
test "SOF3 2x2 interleave drops coded edge samples and restarts at MCU rows" {
  let header = jpeg_frame(3, 3, channels=b"\x00\x22\x00\x01\x22\x00") +
    jpeg_part(0xc4, jpeg_table(b"\x01"))
  let scan = jpeg_scan(predictor=2, selectors=b"\x00\x00\x01\x00")
  // One byte per 2x2 component, 01 for +1 and 00 for -1. Only the
  // top line of each two-line MCU row uses the horizontal predictor.
  let entropy = b"\x45\x04\x41\x15\xff\xd0\x15\x51\x55\x00"
  let start = header + jpeg_part(0xdd, b"\x00\x02") + scan
  assert_eq(jpeg_read(start + entropy, 18), [
    129, 127, 128, 126, 129, 125, 130, 128, 129, 125, 128, 126, 127, 129, 128, 130,
    129, 129,
  ])
  for
    bad in [
      header + jpeg_part(0xdd, b"\x00\x03") + scan + entropy,
      start + entropy[:9].to_owned(),
      start + b"\x45\x04\x41\x15\xff\xd1\x15\x51\x55\x00",
    ] {
    assert_true(jpeg_error(bad, count=18) is Invalid(_))
  }
}

///|
test "SOF3 noninterleaved scans always use one sample per MCU" {
  let frame = jpeg_frame(2, 2, channels=b"\x00\x21\x00\x01\x21\x00\x02\x21\x00")
  let dht = jpeg_part(0xc4, jpeg_table(b"\x01"))
  let both = jpeg_part(0xdd, b"\x00\x01") +
    jpeg_scan(selectors=b"\x00\x00\x01\x00") +
    b"\x54\xff\xd0\x01"
  let last = jpeg_part(0xdd, b"\x00\x02") +
    jpeg_scan(point=1, selectors=b"\x02\x00") +
    b"\x1f\xff\xd0\x5f"
  assert_eq(jpeg_read(frame + dht + both + last, 12), [
    129, 129, 126, 130, 128, 128, 127, 127, 130, 126, 128, 132,
  ])
  let single = jpeg_frame(2, 2, channels=b"\x00\x44\x00") +
    dht +
    jpeg_scan() +
    b"\x54"
  assert_eq(jpeg_read(single, 4), [129, 130, 130, 129])
}

///|
test "grouped SOF3 preserves the full signed difference range" {
  let frame = jpeg_frame(2, 1, bits=16, channels=b"\x00\x21\x00\x01\x21\x00")
  let dht = jpeg_part(0xc4, jpeg_table(b"\x10") + jpeg_table(b"\x0f", id=1))
  let sos = jpeg_scan(selectors=b"\x00\x00\x01\x10")
  // Two category-16 codes (-32768), then two category-15 codes (+32767).
  let body = frame + dht + sos + b"\x1f\xff\x00\xdf\xff\x00\xff\x00"
  assert_eq(jpeg_read(body, 4, bits=16), [0, 65535, 32768, 32766])
}

///|
test "SOF3 rejects malformed factors, oversized MCUs and subsampled raw planes" {
  let dht = jpeg_part(0xc4, jpeg_table(b"\x00"))
  let both = dht + jpeg_scan(selectors=b"\x00\x00\x01\x00")
  for hv in [0x10, 0x01, 0x51, 0x15] {
    let frame = jpeg_frame(
      1,
      1,
      channels=Bytes::from_array([0, hv.to_byte(), 0]),
    )
    assert_true(jpeg_error(frame + dht + jpeg_scan() + b"\x7f") is Invalid(_))
  }
  let large = jpeg_frame(2, 3, channels=b"\x00\x23\x00\x01\x23\x00")
  assert_true(jpeg_error(large + both + b"\x00\x0f", count=12) is Invalid(_))
  let mixed = jpeg_frame(2, 1, channels=b"\x00\x21\x00\x01\x11\x00")
  assert_true(jpeg_error(mixed + both + b"\x0f", count=4) is Unsupported(_))
}

///|
test "SOF3 can store right-aligned TIFF codes at a wider precision" {
  // The 16-bit predictor starts at 32768. A category-15 difference of
  // -28673 gives 4095, the largest code that fits a 12-bit TIFF sample.
  let start = jpeg_frame(1, 1, bits=16) +
    jpeg_part(0xc4, jpeg_table(b"\x0f")) +
    jpeg_scan()
  assert_eq(jpeg_read(start + b"\x0f\xfe", 1, bits=12), [4095])
  // A one-code overshoot is still a positive sample in the wider frame.
  assert_eq(jpeg_read(start + b"\x0f\xff\x00", 1, bits=12), [4096])
  assert_eq(jpeg_read(start + b"\x10\x7e", 1, bits=12), [4223])
  assert_true(
    jpeg_error(start + b"\x10\x7f", bits=12)
    is Invalid("JPEG sample exceeds BitsPerSample range"),
  )
  assert_true(
    jpeg_error(start + b"\x00\xff\x00", bits=8)
    is Invalid("JPEG sample exceeds BitsPerSample range"),
  )
}

///|
test "SOF3 short prefixes use the entire signed range of each magnitude" {
  let frame = jpeg_frame(1, 1, bits=16)
  for n in 1..<=15 {
    let dht = jpeg_part(0xc4, jpeg_table(Bytes::make(1, n.to_byte())))
    let half = 1 << (n - 1)
    let mask = 2 * half - 1
    for
      (magnitude, delta) in [
        (0, -mask),
        (half - 1, -half),
        (half, half),
        (mask, mask),
      ] {
      // One-bit code 0 followed by the magnitude, then zero fill.
      let bits = magnitude << (15 - n)
      let buf = @buffer.Buffer()
      buf.write_byte((bits >> 8).to_byte())
      if n >= 8 {
        buf.write_byte(bits.to_byte())
        if (bits & 255) == 255 {
          buf.write_byte(0)
        }
      }
      let body = frame + dht + jpeg_scan() + buf.to_bytes()
      assert_eq(jpeg_read(body, 1, bits=16), [32768 + delta])
    }
  }
}

///|
test "SOF3 wide arithmetic, modulo 65536 and 16-bit Huffman code words" {
  // Differences +32767,-1,0,+2. The last predictor averages 65535 and
  // 65534 with a 17-bit sum. Adding two then wraps to zero.
  let dht = jpeg_part(
    0xc4,
    jpeg_table(b"\x0f\x01\x00\x02", counts=b"\x00\x00\x04"),
  )
  let body = jpeg_frame(2, 2, bits=16) +
    dht +
    jpeg_scan(predictor=7) +
    b"\x1f\xff\x00\xc9\x3b"
  assert_eq(jpeg_read(body, 4, bits=16), [65535, 65534, 65535, 0])
  let lengths = b"\x01" + Bytes::make(14, 0) + b"\x01"
  let table = jpeg_table(b"\x00\x02", counts=lengths)
  let start = jpeg_frame(1, 1) + jpeg_part(0xc4, table) + jpeg_scan()
  assert_eq(jpeg_read(start + b"\x80\x00\x3f", 1), [125])
  assert_true(jpeg_error(start + b"\x80\x01\x3f") is Invalid(_))
}

///|
test "SOF3 mixed short and long codes stop at the restart boundary" {
  // 0 denotes category 1 and 1000...0 (16 bits) denotes category 2.
  // Row one is +1, +2, -1 then two zero pad bits. Row two is +1, -1, +1.
  let lengths = b"\x01" + Bytes::make(14, 0) + b"\x01"
  let start = jpeg_frame(3, 2) +
    jpeg_part(0xc4, jpeg_table(b"\x01\x02", counts=lengths)) +
    jpeg_part(0xdd, b"\x00\x03") +
    jpeg_scan()
  let tail = b"\xff\xd0\x47"
  let row = b"\x60\x00\x20"
  assert_eq(jpeg_read(start + row + tail, 6), [129, 131, 130, 129, 128, 129])
  // Neither a truncated long code nor a full extra byte of zeros is padding.
  for bad in [b"\x60\x00", row + b"\x00"] {
    assert_true(jpeg_error(start + bad + tail, count=6) is Invalid(_))
  }
}

///|
test "DNG 1.0 and 1.1 category 16 consume different bit counts" {
  let dht = jpeg_part(0xc4, jpeg_table(b"\x10\x01", counts=b"\x01\x01"))
  let start = jpeg_frame(2, 1, bits=16) + dht + jpeg_scan()
  // A category-16 code (0) followed by a +1 (101). Only the older
  // encoding includes the explicit 0x7fff magnitude for -32768.
  let old = start + b"\x3f\xff\x00\xdf"
  let modern = start + b"\x5f"
  assert_eq(jpeg_read(modern, 2, bits=16), [0, 1])
  assert_eq(jpeg_read(old, 2, bits=16, legacy=true), [0, 1])
  assert_true(jpeg_error(modern, count=2, bits=16, legacy=true) is Invalid(_))
  assert_true(jpeg_error(old, count=2, bits=16) is Invalid(_))
  // A legacy writer can store the full difference before reducing modulo
  // 65536. Magnitude 0x7ffe gives -32769, then +1 wraps back to zero.
  let wrap = start + b"\x3f\xff\x00\x5f"
  assert_eq(jpeg_read(wrap, 2, bits=16, legacy=true), [65535, 0])
  assert_true(jpeg_error(wrap, count=2, bits=16) is Invalid(_))
  assert_true(
    jpeg_error(start + b"\x3f\xff\x00", count=2, bits=16, legacy=true)
    is Invalid(_),
  )
}

///|
test "legacy SOF3 carries positive and negative full-width differences" {
  let dht = jpeg_part(0xc4, jpeg_table(b"\x10\x01", counts=b"\x01\x01"))
  // Three category-16 magnitudes observed on YIAC 3 (#3229), followed by
  // one short code. 0x51bf, 0x9780, 0x76bf -> -44608, +38784, -35136.
  let body = jpeg_frame(4, 1, bits=16) +
    dht +
    jpeg_scan() +
    b"\x28\xdf\xa5\xe0\x0e\xd7\xf7"
  assert_eq(jpeg_read(body, 4, bits=16, legacy=true), [
    53696, 26944, 57344, 57345,
  ])
  assert_true(jpeg_error(body, count=4, bits=16) is Invalid(_))
}

///|
test "SOF3 row restarts reset predictors, wrap RST7 to RST0 and allow a short last interval" {
  let prefix = jpeg_frame(2, 5) + jpeg_part(0xc4, jpeg_table(b"\x01"))
  let scan = jpeg_scan(predictor=2)
  let start = prefix + jpeg_part(0xdd, b"\x00\x04") + scan
  let entropy = b"\x45\xff\xd0\x01\xff\xd1\x5f"
  assert_eq(jpeg_read(start + entropy, 10), [
    129, 128, 130, 129, 127, 126, 126, 127, 129, 130,
  ])
  for
    body in [
      prefix + jpeg_part(0xdd, b"\x00\x03") + scan + entropy,
      start + b"\x45\x01\x5f",
      start + b"\x45\xff\xd1\x01\xff\xd0\x5f",
      start + entropy + b"\xff\xd2",
    ] {
    assert_true(jpeg_error(body, count=10) is Invalid(_))
  }
  let mut wrap = jpeg_frame(1, 10) +
    jpeg_part(0xc4, jpeg_table(b"\x01")) +
    jpeg_part(0xdd, b"\x00\x01") +
    jpeg_scan() +
    b"\x7f"
  for i in 0..<9 {
    wrap = wrap + Bytes::from_array([0xff, (0xd0 + i % 8).to_byte(), 0x7f])
  }
  assert_eq(jpeg_read(wrap, 10), Array::make(10, 129))
}

///|
test "restart counts interleaved MCUs and accepts a complete camera Huffman tree" {
  let frame = jpeg_frame(1, 2, channels=b"\x00\x11\x00\x01\x11\x00")
  // Some cameras include a duplicate category on the all-ones code.
  // One MCU per row. The first channel has differences +1 then -1.
  let dht = jpeg_part(0xc4, jpeg_table(b"\x01\x00\x00", counts=b"\x01\x02"))
  let scan = jpeg_scan(selectors=b"\x00\x00\x01\x00")
  let body = frame +
    dht +
    jpeg_part(0xdd, b"\x00\x01") +
    scan +
    b"\x7f\xff\xd0\x2f"
  assert_eq(jpeg_read(body, 4), [129, 128, 127, 128])
}

///|
test "camera fill conventions do not admit arbitrary trailing entropy" {
  let dht = jpeg_part(0xc4, jpeg_table(b"\x00"))
  let scan = jpeg_scan()
  let aligned = jpeg_frame(8, 1) + dht + scan + b"\x00"
  let fill = aligned + b"\xff\x00"
  assert_eq(jpeg_read(fill, 8, legacy=true), Array::make(8, 128))
  assert_true(jpeg_error(fill, count=8) is Invalid(_))
  assert_true(
    jpeg_error(fill + b"\xff\x00", count=8, legacy=true) is Invalid(_),
  )
  let short = jpeg_frame(1, 1) + dht + scan
  assert_eq(jpeg_read(short + b"\x00", 1), [128])
  for data in [b"\x05", b"\x7f\x12", b"\x7f\xff\xd9", b"\xff\x00\xff\x00"] {
    assert_true(jpeg_error(short + data) is Invalid(_))
  }
}

///|
test "reject invalid SOF3 fields, missing tables, unsupported JPEG modes and malformed DHT" {
  let frame = jpeg_frame(1, 1)
  let table = jpeg_table(b"\x00")
  let dht = jpeg_part(0xc4, table)
  let scan = jpeg_scan()
  let tail = dht + scan + b"\x7f"
  // This used to be rejected even though a single-component scan ignores H/V.
  assert_eq(jpeg_read(jpeg_frame(1, 1, channels=b"\x00\x21\x00") + tail, 1), [
    128,
  ])
  for marker in [0xc0, 0xc1, 0xc2, 0xcb] {
    assert_true(jpeg_error(jpeg_part(marker, b"") + tail) is Unsupported(_))
  }
  for
    bad in [
      tail,
      frame + frame + tail,
      jpeg_frame(0, 1) + tail,
      // Adobe TIFF Technical Notes p. 6 forbids DNL, even for SOF3.
      jpeg_frame(1, 0) + tail + jpeg_part(0xdc, b"\x00\x01"),
      frame + tail + jpeg_part(0xdc, b"\x00\x01"),
      jpeg_frame(65535, 65535) + tail,
      jpeg_frame(1, 1, bits=9) + tail,
      frame + scan + b"\x7f",
      frame + jpeg_part(0xdd, b"\x00") + tail,
      frame + jpeg_part(0xc4, jpeg_table(b"\x08")) + scan + b"\x40\x7f",
    ] {
    assert_true(jpeg_error(bad) is Invalid(_))
  }
  let two = jpeg_frame(1, 1, channels=b"\x01\x11\x00\x01\x11\x00")
  assert_true(jpeg_error(two + tail, count=2) is Invalid(_))
  for
    bad in [
      jpeg_scan(predictor=0),
      jpeg_scan(predictor=8),
      jpeg_scan(point=8),
      jpeg_scan(point=0x28),
      jpeg_scan(selectors=b"\x01\x00"),
      jpeg_scan(selectors=b"\x00\x01"),
      jpeg_scan(selectors=b"\x00\x10"),
      jpeg_scan(selectors=b"\x00\xff"),
    ] {
    assert_true(jpeg_error(frame + dht + bad + b"\x7f") is Invalid(_))
  }
  for
    bad in [
      b"",
      table[:16].to_owned(),
      Bytes::make(17, 0),
      jpeg_table(b"\x00\x01\x02", counts=b"\x03"),
      jpeg_table(b"\x01", counts=b"\x02"),
      jpeg_table(b"\x11"),
      jpeg_table(b"\x00", id=4),
    ] {
    assert_true(
      jpeg_error(frame + jpeg_part(0xc4, bad) + scan + b"\x7f") is Invalid(_),
    )
  }
}

///|
test "SOF3 ignores unused Tq, Se and Ah and uses the low four point bits" {
  let dht = jpeg_part(0xc4, jpeg_table(b"\x01"))
  for (tq, se, pt) in [(255, 0, 1), (0, 63, 1), (0, 0, 0xf1)] {
    // No earlier field may supply this case's warning.
    let issues : Array[CompatibilityIssue] = []
    let frame = jpeg_frame(
      1,
      1,
      channels=Bytes::from_array([0, 0x11, tq.to_byte()]),
    )
    let scan = jpeg_part(
      0xda,
      Bytes::from_array([1, 0, 0, 1, se.to_byte(), pt.to_byte()]),
    )
    let body = frame + dht + scan + b"\x7f"
    assert_eq(jpeg_read(body, 1), [130])
    let data = b"\xff\xd8" + body + b"\xff\xd9"
    for _ in 0..<2 {
      let info = check_sof3(data, 0, data.length(), 1, 1, 8, issues~)
      assert_eq(info.point_transform, 1)
    }
    assert_eq(issues.length(), 1)
    assert_eq(issues[0].field, "SOF3")
  }
}

///|
test "SOF3 header bounds, truncated entropy and marker lengths cannot cross a segment" {
  let body = jpeg_frame(1, 1) +
    jpeg_part(0xc4, jpeg_table(b"\x03")) +
    jpeg_scan() +
    b"\x7f"
  let data = b"\xff\xd8" + body + b"\xff\xd9"
  let n = data.length()
  ignore(check_sof3(data, 0, n, 1, 1, 8))
  for
    (offset, size) in [
      (-1, n),
      (1, n),
      (0, -1),
      (0, n - 1),
      (0x7fffffff, n),
      (1, 0x7fffffff),
    ] {
    let _ = check_sof3(data, offset, size, 1, 1, 8) catch {
      Invalid(_) => continue
      e => raise e
    }
    fail("invalid JPEG range accepted")
  }
  for i in 0..<body.length() {
    let err = jpeg_error(body[:i].to_owned())
    assert_true(err is Invalid(_), msg="cut at \{i}, \{err}")
  }
  for bad in [b"\xff\xe0\x00\x01", b"\xff\xfe\xff\xff", b"\x00"] {
    assert_true(jpeg_error(bad + body) is Invalid(_))
  }
  let start = jpeg_frame(1, 1, bits=16) +
    jpeg_part(0xc4, jpeg_table(b"\x0f")) +
    jpeg_scan()
  assert_true(jpeg_error(start + b"\x00", bits=16) is Invalid(_))
}

///|
test "padded blocks still end at a real EOI after all samples" {
  let image = b"\xff\xd8" +
    jpeg_frame(1, 1) +
    jpeg_part(0xc4, jpeg_table(b"\x00")) +
    jpeg_scan() +
    b"\x7f\xff\xd9"
  let aligned = Bytes::make(512 - image.length(), 0xa5)
  // A page-aligned camera tile can contain stale bytes, even a second
  // FF D9, after the actual end of the scan.
  let page = Bytes::make(4096 - image.length(), 0xa5)
  let marker = b"\xff\xd9" + page[2:].to_owned()
  for pad in [Bytes::make(972, 0), aligned, page, marker] {
    let data = image + pad
    ignore(check_sof3(data, 0, data.length(), 1, 1, 8))
    assert_eq(
      decode_sof3(data, 0, data.length(), 1, 1, 8, false)[0].to_int(),
      128,
    )
  }
  for
    data in [
      image + b"\x12",
      image + Bytes::make(4096, 0),
      image + page + Bytes::make(4096, 0xa5),
      image + page[1:].to_owned(),
      image[:image.length() - 2].to_owned() + aligned + b"\x00\x00",
    ] {
    let result = Ok(check_sof3(data, 0, data.length(), 1, 1, 8)) catch {
      e => Err(e)
    }
    assert_true(result is Err(Invalid(_)))
  }
  let shifted = b"\x00" + image + page[1:].to_owned()
  let result = Ok(check_sof3(shifted, 1, 4095, 1, 1, 8)) catch { e => Err(e) }
  assert_true(result is Err(Invalid(_)))
  // A later FF D9 cannot stand in for a missing EOI, or hide a full
  // extra page after the marker reached by the decoder.
  for
    data in [
      image[:image.length() - 2].to_owned() + b"\xa5\xa5" + marker,
      image + page + Bytes::make(4094, 0xa5) + b"\xff\xd9",
    ] {
    ignore(check_sof3(data, 0, data.length(), 1, 1, 8))
    let result = Ok(decode_sof3(data, 0, data.length(), 1, 1, 8, false)) catch {
      e => Err(e)
    }
    assert_true(result is Err(Invalid(_)))
  }
}

///|
test "LinearRaw retains positive SOF3 headroom with a warning, never a wrapped negative" {
  let body = jpeg_frame(1, 1, channels=b"\x00\x11\x00\x01\x11\x00\x02\x11\x00") +
    jpeg_part(0xc4, jpeg_table(b"\x08\x00", counts=b"\x02")) +
    jpeg_scan(selectors=b"\x00\x00\x01\x00\x02\x00")
  let n = Ref(0)
  fn rgb(entropy : Bytes) -> Samples raise DngError {
    let d = b"\xff\xd8" + body + entropy + b"\xff\xd9"
    decode_sof3(d, 0, d.length(), 1, 1, 8, false, planes=3, rgb_overrange=n)
  }
  // 128 + 128 = 256, followed by two zero residuals.
  assert_eq(rgb(b"\x40\x7f").iter().to_array(), [256, 128, 128])
  assert_eq(n.val, 1)
  assert_true(jpeg_error(body + b"\x40\x7f", count=3) is Invalid(_))
  // 128 - 129 must not become a bright 65535.
  assert_true((Ok(rgb(b"\x3f\x7f")) catch { e => Err(e) }) is Err(Invalid(_)))
}

///|
test "three CFA readings never inherit the LinearRaw SOF3 headroom exception" {
  let stream = b"\xff\xd8" +
    jpeg_frame(1, 1, channels=b"\x00\x11\x00\x01\x11\x00\x02\x11\x00") +
    jpeg_part(0xc4, jpeg_table(b"\x08\x00", counts=b"\x02")) +
    jpeg_scan(selectors=b"\x00\x00\x01\x00\x02\x00") +
    b"\x40\x7f\xff\xd9"
  let data = container_fixture(omit=[50829, 50719, 50720, 50713, 50714], extra={
      256: (3, [1]),
      257: (3, [1]),
      258: (3, [8, 8, 8]),
      259: (3, [7]),
      273: (4, [700]),
      277: (3, [3]),
      278: (4, [1]),
      279: (4, [stream.length()]),
    }) +
    stream
  assert_eq(inspect_dng(data).samples_per_pixel, 3)
  assert_true((Ok(decode(data)) catch { e => Err(e) }) is Err(Invalid(_)))
}
