// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Samsung's SEF trailer is outside the TIFF directory. In these two
// samples the LE footer gives the 24 bytes from SEFH to the end of
// the index. Its one entry gives the distance back from SEFH and the
// byte length of the record (type, name length, name, value).
fn check_sef_tail(record : Bytes, entry : Bytes) -> Unit raise {
  let pixels = small(8, i => i * 31)
  let raw = encode(
    pixels,
    width=4,
    height=2,
    bits=8,
    camera=test_camera(Monochrome),
  )
  let header = b"SEFH\x6b\x00\x00\x00\x01\x00\x00\x00"
  let tail = record + header + entry + b"\x18\x00\x00\x00SEFT"
  let saved = convert_verified(raw + tail)
  check_dng(pixels, saved)
  assert_true(saved[:].has_suffix(tail))
}

///|
test "Samsung SEF capture mode survives a DNG copy" {
  // Galaxy S23 (#6734), 24-byte name and a one-byte value.
  check_sef_tail(
    b"\x00\x00\x61\x0c\x18\x00\x00\x00Camera_Capture_Mode_Info2", b"\x00\x00\x61\x0c\x21\x00\x00\x00\x21\x00\x00\x00",
  )
}

///|
test "Samsung SEF pro white balance survives a DNG copy" {
  // Galaxy S22 (#7783), 22-byte name and a five-byte value.
  check_sef_tail(
    b"\x00\x00\x71\x0c\x16\x00\x00\x00Pro_White_Balance_Info9400K", b"\x00\x00\x71\x0c\x23\x00\x00\x00\x23\x00\x00\x00",
  )
}
