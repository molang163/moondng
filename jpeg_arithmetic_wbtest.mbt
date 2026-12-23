// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn arithmetic_scan(
  entropy : Bytes,
  dac~ : JpegDac = JpegDac::new(),
) -> JpegArith raise DngError {
  let data = b"\xff\xd8" + entropy + b"\xff\xd9"
  JpegArith::new(JpegReader::open(data, 0, data.length(), 8, 8, 8), dac)
}

///|
// libjpeg-turbo 3.2.1, grayscale quality 75. Each pixel is
// 19 + 17 * (x / 8) + 3 * (x % 8) + 5 * y. The nonzero entries of
// jpeg_read_coefficients are given here in zigzag order.
fn check_arithmetic_ramp(
  coeff : DctCoefficients,
  at : Int32,
  x : Int32,
) -> Unit raise Error {
  for k in 0..<64 {
    let expected = match k {
      0 => -81 + 17 * x
      1 => -9
      2 => -15
      6 | 9 => -1
      _ => 0
    }
    assert_eq(coeff[at + k], expected)
  }
}

///|
test "SOF9 DAC, stuffing, restart and DC prediction" {
  let dac = JpegDac::new()
  dac.parse(b"\x03\x41\x13\x01")
  let scan = arithmetic_scan(
    b"\xff\x00\xba\xa7\x56\x71\xd1\x43\x3b\x0a\x40\xff\xd0" +
    b"\xff\x00\x71\x45\x6c\xb8\xe8\xa1\x94\xc0\xa0",
    dac~,
  )
  let coeff = DctCoefficients(make_samples(64))
  for x in 0..<4 {
    if x == 2 {
      scan.restart(0)
    }
    coeff[63] = 7
    scan.block(0, 3, 3, 0, 63, 0, 0, coeff, 0)
    check_arithmetic_ramp(coeff, 0, x)
  }
  scan.finish()
  assert_eq(scan.reader.marker(), 0xd9)
}

///|
test "SOF10 first bands and refinements including a zero-byte scan" {
  // jpeg_simple_progression for the first two blocks of the same ramp.
  let coeff = DctCoefficients(make_samples(128))
  let scans : Array[(Int32, Int32, Int32, Int32, Bytes)] = [
    (0, 0, 0, 1, b"\xff\x00\x75\x40"),
    (1, 5, 0, 2, b"\x1e\x9d\x94"),
    (6, 63, 0, 2, b"\xc0"),
    (1, 63, 2, 1, b""),
    (0, 0, 1, 0, b"\xc0"),
    (1, 63, 1, 0, b"\xd5\x22\x30"),
  ]
  for (ss, se, ah, al, data) in scans {
    let scan = arithmetic_scan(data)
    for x in 0..<2 {
      scan.block(0, 0, 0, ss, se, ah, al, coeff, x * 64)
    }
    scan.finish()
  }
  for x in 0..<2 {
    check_arithmetic_ramp(coeff, x * 64, x)
  }
}

///|
test "differential arithmetic DCT keeps DC conditioning without prediction" {
  // Quality 100, black block then white. DC differences -1024, +2040.
  // J.2.3.1 interprets the differences as the actual DC coefficients.
  let coeff = DctCoefficients(make_samples(128))
  let scan = arithmetic_scan(b"\xff\x00\xf8\x5e\xa0\xc0")
  for x in 0..<2 {
    scan.block(0, 0, 0, 0, 63, 0, 0, coeff, x * 64, differential=true)
  }
  scan.finish()
  assert_eq(coeff[0], -1024)
  assert_eq(coeff[64], 2040)
}

///|
test "reject invalid arithmetic conditioning, restart, extra bytes and malformed coefficient data" {
  let dac = JpegDac::new()
  for
    bad in [
      b"", b"\x00", b"\x04\x10", b"\x14\x01", b"\x20\x10", b"\x00\x12", b"\x10\x00",
      b"\x10\x40",
    ] {
    assert_true((Ok(dac.parse(bad)) catch { e => Err(e) }) is Err(Invalid(_)))
  }
  let rst = arithmetic_scan(b"\xff\xd1")
  assert_true((Ok(rst.restart(0)) catch { e => Err(e) }) is Err(Invalid(_)))
  let extra = arithmetic_scan(b"\x00\x00\x12")
  assert_true((Ok(extra.finish()) catch { e => Err(e) }) is Err(Invalid(_)))
  let dc = arithmetic_scan(b"\xff\x00\xf0\x8d\x6c")
  let block = DctCoefficients(make_samples(64))
  // No EOB followed by a zero run in a one-coefficient band.
  let run = arithmetic_scan(b"\x60")
  assert_true(
    (Ok(run.block(0, 0, 0, 1, 1, 0, 0, block, 0)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
  // The black block's DC was encoded with Al=1. Al=2 would produce -2048.
  assert_true(
    (Ok(dc.block(0, 0, 0, 0, 0, 0, 2, block, 0)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
}

///|
test "SOF9 and SOF10 strips without DHT or explicit DAC" {
  // Quality 100 black and white blocks have no AC coefficients.
  let q = jpeg_part(0xdb, b"\x00" + Bytes::make(64, 1))
  let seq = jpeg_frame(16, 8, marker=0xc9) +
    jpeg_part(0xda, b"\x01\x00\x00\x00\x3f\x00") +
    b"\xff\x00\xf8\x5e\xa0\xc0"
  let prog = jpeg_frame(16, 8, marker=0xca) +
    jpeg_part(0xda, b"\x01\x00\x00\x00\x00\x01") +
    b"\xff\x00\xf0\x8d\x6c" +
    jpeg_part(0xda, b"\x01\x00\x00\x01\x3f\x00") +
    b"\xc0" +
    jpeg_part(0xda, b"\x01\x00\x00\x00\x00\x10") +
    b"\x80"
  for body in [seq, prog] {
    let jpg = b"\xff\xd8" + q + body + b"\xff\xd9"
    let samples = decode_dct(jpg, 0, jpg.length(), 16, 8, planes=1)
    for i in 0..<128 {
      assert_eq(samples[i], if i % 16 < 8 { 0 } else { 255 })
    }
  }
  // A single neutral block needs zero bytes between SOS and EOI.
  let gray = b"\xff\xd8" +
    q +
    jpeg_frame(8, 8, marker=0xc9) +
    jpeg_part(0xda, b"\x01\x00\x00\x00\x3f\x00") +
    b"\xff\xd9"
  let samples = decode_dct(gray, 0, gray.length(), 8, 8, planes=1)
  for sample in samples {
    assert_eq(sample, 128)
  }
}
