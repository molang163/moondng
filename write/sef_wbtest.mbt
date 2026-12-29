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
  let source = raw + tail
  let saved = convert_verified(source)
  check_dng(pixels, saved)
  assert_true(saved[:].has_suffix(tail))
  verify_prefix(source, saved)
  let damaged = saved[:saved.length() - 1].to_owned() + b"X"
  let wrong = Ok(verify_prefix(source, damaged)) catch { e => Err(e) }
  assert_true(wrong is Err(@dng.Invalid(_)))
  let second = convert_verified(saved)
  assert_eq(saved, second)
  let truncated = saved[:saved.length() - 1].to_owned()
  let bad = Ok(verify(source, truncated)) catch { e => Err(e) }
  assert_true(bad is Err(@dng.Invalid(_)))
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

///|
test "Samsung SEF index must describe the entire contiguous record area" {
  let raw = encode(
    small(4, i => i),
    width=2,
    height=2,
    camera=test_camera(Monochrome),
  )
  let a = b"\x00\x00\x01\x0a\x01\x00\x00\x00Ax"
  let b = b"\x00\x00\xa1\x0a\x01\x00\x00\x00Byy"
  let tail = a +
    b +
    b"SEFH\x6b\x00\x00\x00\x02\x00\x00\x00" +
    b"\x00\x00\x01\x0a\x15\x00\x00\x00\x0a\x00\x00\x00" +
    b"\x00\x00\xa1\x0a\x0b\x00\x00\x00\x0b\x00\x00\x00" +
    b"\x24\x00\x00\x00SEFT"
  let saved = convert_verified(raw + tail)
  assert_true(saved[:].has_suffix(tail))
  // Name length, record type, count, distance, record length and index size.
  let plain = convert_verified(raw)
  for at in [4, 10, 29, 37, 41, 49, 53, 57] {
    let invalid = tail[:at].to_owned() + b"\xff" + tail[at + 1:].to_owned()
    assert_eq(convert_verified(raw + invalid), plain)
  }
}
