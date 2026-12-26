// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "TIFF table slots are local to an IFD, independent of a strip's restart state" {
  let empty = read_jpeg_tables(b"\xff\xd8\xff\xd9", true)
  assert_true(empty.dc[0] is None)
  // A later definition in the same tables-only stream replaces the first.
  // Category zero samples are prediction 128. DRI=1 must not carry over.
  let table = jpeg_part(0xc4, jpeg_table(b"\x00"))
  let bytes = b"\xff\xd8" +
    jpeg_part(0xc4, jpeg_table(b"\x10")) +
    table +
    jpeg_part(0xdd, b"\x00\x01") +
    b"\xff\xd9"
  let shared = read_jpeg_tables(bytes[:], true)
  assert_true(shared.has_dri)
  assert_false(empty.has_dri)
  let scan = jpeg_frame(2, 1) + jpeg_scan() + b"\x3f\xff\xd9"
  let image = b"\xff\xd8" + scan
  let dc = decode_sof3(image, 0, image.length(), 2, 1, 8, false, shared~)
  assert_eq([dc[0], dc[1]], [128, 128])
  // A strip may update a slot, without changing the next strip's table.
  let updated = b"\xff\xd8" +
    jpeg_part(0xc4, jpeg_table(b"\x01")) +
    jpeg_frame(2, 1) +
    jpeg_scan() +
    b"\x5f\xff\xd9"
  let step = decode_sof3(updated, 0, updated.length(), 2, 1, 8, false, shared~)
  assert_eq([step[0], step[1]], [129, 130])
  let again = decode_sof3(image, 0, image.length(), 2, 1, 8, false, shared~)
  assert_eq([again[0], again[1]], [128, 128])
  let missing = Ok(check_sof3(image, 0, image.length(), 2, 1, 8, shared=empty)) catch {
    e => Err(e)
  }
  assert_true(missing is Err(Invalid(_)))
  let ac = b"\xff\xd8" +
    jpeg_part(0xc4, jpeg_table(b"\x01", id=0x10)) +
    b"\xff\xd9"
  let invalid = Ok(read_jpeg_tables(ac[:], true)) catch { e => Err(e) }
  assert_true(invalid is Err(Unsupported(_)))
}

///|
test "TIFF JPEGTables cannot carry image data or hide trailing bytes" {
  for
    bad in [
      b"", b"\xff\xd8\xff\xd9\xff\xd9", b"\xff\xd8\xff\xc3\x00\x02\xff\xd9", b"\xff\xd8\xff\xdd\x00\x03\x00\xff\xd9",
      b"\xff\xd8\xff\xdb\xff\xff\xff\xd9",
    ] {
    let result = Ok(read_jpeg_tables(bad[:], false)) catch { e => Err(e) }
    assert_true(result is Err(Invalid(_)))
  }
}
