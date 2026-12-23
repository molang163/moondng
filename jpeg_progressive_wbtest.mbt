// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn progressive_scan(
  first : Int32,
  last : Int32,
  approx : Int32,
  data : Bytes,
  selectors~ : Bytes = b"\x01\x00",
) -> Bytes {
  jpeg_part(
    0xda,
    Bytes::make(1, (selectors.length() / 2).to_byte()) +
    selectors +
    Bytes::from_array([first.to_byte(), last.to_byte(), approx.to_byte()]),
  ) +
  data
}

///|
fn progressive_read(body : Bytes, w~ : Int32 = 8) -> Samples raise DngError {
  let jpeg = body + b"\xff\xd9"
  decode_dct(jpeg, 0, jpeg.length(), w, 8, planes=1)
}

///|
test "progressive JPEG restores negative DC and AC using different sign rules" {
  let head = dct_header(
    8,
    8,
    marker=0xc2,
    channels=b"\x01\x11\x00",
    q=b"\x00" + Bytes::make(64, 8),
  )
  // DC -8 << 1, AC[1] -1 << 1. Transmit the upper band first,
  // merge both bands in the refinement scan. Its EOB is followed by
  // a correction bit. The DC refinement bit uses byte stuffing.
  let out = progressive_read(
    head +
    progressive_scan(0, 0, 1, b"\x9f") +
    progressive_scan(2, 63, 1, b"\x7f") +
    progressive_scan(1, 1, 1, b"\x9f") +
    progressive_scan(1, 63, 0x10, b"\x7f") +
    progressive_scan(0, 0, 0x10, b"\xff\x00"),
  )
  // DC = -15, AC[1] = -3. Round 113 - 3*sqrt(2)*cos((2x+1)pi/16).
  let row : Array[UInt16] = [109, 109, 111, 112, 114, 115, 117, 117]
  for i in 0..<64 {
    assert_eq(out[i], row[i % 8])
  }
}

///|
test "progressive JPEG EOB runs can use much less than one AC bit per block" {
  // 1024 blocks, DC category zero in each. Symbol 10 selects EOB10,
  // ten zero extra bits denote exactly 1024 blocks.
  let data = dct_header(8192, 8, marker=0xc2, channels=b"\x01\x11\x00", ac=0xa0) +
    progressive_scan(0, 0, 0, Bytes::make(128, 0)) +
    progressive_scan(1, 63, 0, b"\x80\x0f")
  let out = progressive_read(data, w=8192)
  for sample in out {
    assert_eq(sample, 128)
  }
}

///|
test "progressive JPEG validates scan order, tables, runs, precision and entropy" {
  let head = dct_header(8, 8, marker=0xc2, channels=b"\x01\x11\x00")
  let dc = progressive_scan(0, 0, 0, b"\x7f")
  let ac = progressive_scan(1, 63, 0, b"\x7f")
  let initial = progressive_scan(1, 63, 1, b"\x7f")
  for
    (bad, reason) in [
      (ac, "before DC"),
      (dc + dc, "out-of-order"),
      (progressive_scan(0, 1, 0, b"\x7f"), "spectral"),
      (dc + progressive_scan(3, 2, 0, b"\x7f"), "spectral"),
      (dc + progressive_scan(1, 64, 0, b"\x7f"), "spectral"),
      (progressive_scan(0, 0, 14, b"\x7f"), "approximation"),
      (progressive_scan(0, 0, 0x20, b"\x7f"), "approximation"),
      (dc + progressive_scan(1, 63, 0x10, b"\x7f"), "out-of-order"),
      (dc + initial + progressive_scan(1, 63, 0x21, b"\x7f"), "out-of-order"),
      (dc + initial + progressive_scan(2, 63, 0x10, b"\x7f"), "incomplete"),
      (dc + progressive_scan(1, 62, 0, b"\x7f"), "incomplete"),
      (progressive_scan(0, 0, 0, b"\x7f", selectors=b"\x01\x10"), "DC Huffman"),
      (
        dc + progressive_scan(1, 63, 0, b"\x7f", selectors=b"\x01\x01"),
        "AC Huffman",
      ),
      (dc + jpeg_part(0xdb, b"\x00" + Bytes::make(64, 2)) + ac, "quantization"),
      (
        dc +
        jpeg_part(0xc4, jpeg_table(b"\x10", id=16)) +
        progressive_scan(1, 63, 0, b"\x3f"),
        "EOB run",
      ),
      (
        dc +
        jpeg_part(0xc4, jpeg_table(b"\xf0", id=16)) +
        progressive_scan(1, 15, 0, b"\x7f"),
        "past progressive band",
      ),
      (
        dc +
        initial +
        jpeg_part(0xc4, jpeg_table(b"\x02", id=16)) +
        progressive_scan(1, 63, 0x10, b"\x7f"),
        "refinement",
      ),
      (progressive_scan(0, 0, 7, b"\xa3"), "DC coefficient"),
      (dc + progressive_scan(1, 63, 10, b"\xbf"), "AC coefficient"),
      (progressive_scan(0, 0, 0, b"\x00") + ac, "padding"),
      (dc + progressive_scan(1, 63, 0, b""), "unexpected marker"),
    ] {
    guard (Ok(progressive_read(head + bad)) catch { e => Err(e) })
      is Err(Invalid(msg)) else {
      fail("expected progressive JPEG error for \{reason}")
    }
    assert_true(msg.contains(reason), msg~)
  }
}

///|
test "progressive JPEG resets EOB runs at restart boundaries, keeps preview restrictions" {
  let head = dct_header(16, 8, marker=0xc2, channels=b"\x01\x11\x00", ac=0x10) +
    jpeg_part(0xdd, b"\x00\x01") +
    progressive_scan(0, 0, 0, b"\x7f\xff\xd0\x7f")
  let bad = head + progressive_scan(1, 63, 0, b"\x9f\xff\xd0\x7f")
  assert_true(
    (Ok(progressive_read(bad, w=16)) catch { e => Err(e) })
    is Err(Invalid("JPEG EOB run crosses restart")),
  )
  let ok = head + progressive_scan(1, 63, 0, b"\x7f\xff\xd0\x7f")
  assert_eq(progressive_read(ok, w=16)[127], 128)
  let jpeg = ok + b"\xff\xd9"
  for preview in [true, false] {
    assert_true(
      (Ok(
        DctFrame::open(
          jpeg,
          0,
          jpeg.length(),
          16,
          8,
          planes=1,
          preview~,
          baseline_only=!preview,
        ),
      ) catch {
        e => Err(e)
      })
      is Err(Invalid(_)),
    )
  }
}

///|
test "high initial Al preserves negative DC in Huffman and arithmetic scans" {
  // T.81 A.4: arithmetic shifts round -64 down to -1 at Al=13.
  // Only the refinement scans recover the final DC (-64, pixel 120).
  for arithmetic in [false, true] {
    let head = dct_header(
      8,
      8,
      marker=if arithmetic { 0xca } else { 0xc2 },
      channels=b"\x01\x11\x00",
      dc=1,
    )
    let first = if arithmetic { b"\xe0" } else { b"\x9f" }
    let one = if arithmetic { b"\xc0" } else { b"\xff\x00" }
    let zero = if arithmetic { b"" } else { b"\x7f" }
    let mut jpeg = head + progressive_scan(0, 0, 13, first)
    for bit = 13; bit > 0; bit = bit - 1 {
      jpeg += progressive_scan(
        0,
        0,
        (bit << 4) + bit - 1,
        if bit > 6 {
          one
        } else {
          zero
        },
      )
    }
    let ac = progressive_scan(
      1,
      63,
      0,
      if arithmetic {
        b"\xc0"
      } else {
        b"\x7f"
      },
    )
    for sample in progressive_read(jpeg + ac) {
      assert_eq(sample, 120)
    }
    // A zero refinement down to Al=12 cannot produce a legal DC.
    let bad = head +
      progressive_scan(0, 0, 13, first) +
      progressive_scan(0, 0, 0xdc, zero)
    guard (Ok(progressive_read(bad)) catch { e => Err(e) }) is Err(Invalid(msg)) else {
      fail("expected DC precision error")
    }
    assert_true(msg.contains("DC"), msg~)
  }
}
