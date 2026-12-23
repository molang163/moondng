// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "SOF15 applies signed point-transformed differences and resets arithmetic state at RST0" {
  // T.81 J.1.3.2 codes these differences directly. DAC table 2 uses
  // L=2, U=3, so |d| <= 2 counts as zero and 3..8 counts as small.
  let differences = [
    [8, 8, 15, 9, -2, -3, 2, 0],
    [-8, -10, 31, -9, 8, -9, -8, -3],
    [-8, 8, 9, 9, -9, -9, -3, 3],
    [3, -8, 1, 3, -2, 17, -32, 9],
  ]
  // Independently encoded in raster order using F.4 and F.6–9 with
  // Table H.3 and Annex D. All 25 (left, above) pairs in Fig. H.2
  // occur, with X1=129 for a large difference above, 100 otherwise.
  let interval = b"\xce\xdf\xfd\x9b\xe5\xbe\xee\xe5\xba\x42\x4f\x3c\x22\xd0\x58" +
    b"\xbe\x70\xce\x62\xca\x69\xec\x98\x63\x90\xb0\xff\x00\xbc"
  // Insert DHP after SOI. A single SOF0 block (DC=0, EOB) gives 128.
  let base = dct_header(8, 8, channels=b"\x00\x11\x00")
  let start = b"\xff\xd8" +
    jpeg_frame(8, 8, marker=0xde) +
    base[2:].to_owned() +
    dct_scan(b"\x3f", selectors=b"\x00\x00") +
    jpeg_frame(8, 8, marker=0xcf) +
    jpeg_part(0xcc, b"\x02\x32") +
    jpeg_part(0xdd, b"\x00\x20") +
    jpeg_scan(predictor=0, point=2, selectors=b"\x00\x20") +
    interval
  let jpg = start + b"\xff\xd0" + interval + b"\xff\xd9"
  let samples = decode_dct(jpg, 0, jpg.length(), 8, 8, planes=1)
  assert_eq(samples.length(), 64)
  for i in 0..<64 {
    assert_eq(samples[i].to_int(), 128 + 4 * differences[i / 8 % 4][i % 8])
  }
  let bad = start + b"\xff\xd1" + interval + b"\xff\xd9"
  assert_true(
    (Ok(decode_dct(bad, 0, bad.length(), 8, 8, planes=1)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
}
