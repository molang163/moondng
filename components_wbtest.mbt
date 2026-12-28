// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "read IFD0 without a DNG version or an image" {
  let data = b"II\x2a\x00\x08\x00\x00\x00\x01\x00" +
    b"\x00\x01\x04\x00\x01\x00\x00\x00\x80\x02\x00\x00" +
    b"\x00\x00\x00\x00"
  let fields = tiff_fields(data)
  assert_eq(fields.length(), 1)
  assert_eq(fields[0].tag, 256)
  assert_eq(fields[0].field_type, 4)
  assert_eq(fields[0].count, 1)
  let result = Ok(tiff_fields(data[:24].to_owned())) catch { e => Err(e) }
  assert_true(result is Err(Invalid(_)))
}

///|
test "read only the first BigTIFF directory in either byte order" {
  for be in [true, false] {
    let data = big_tiff_fixture(be~)
    let fields = tiff_fields(data)
    assert_eq(fields.length(), 7)
    let expected = list_tags(data).filter(f => f.directory == "ifd0")
    assert_eq(fields.length(), expected.length())
    for i, field in fields {
      assert_eq(field.directory, "ifd0")
      assert_eq(field.tag, expected[i].tag)
      assert_eq(field.field_type, expected[i].field_type)
      assert_eq(field.count, expected[i].count)
    }
  }
}

///|
test "standalone lossless JPEG checks the expected sample count" {
  let data = b"\xff\xd8" +
    jpeg_part(0xc4, jpeg_table(b"\x00")) +
    jpeg_frame(1, 1) +
    jpeg_scan() +
    b"\x7f\xff\xd9"
  let samples = decode_lossless_jpeg(data, samples=1)
  assert_eq(samples[0].to_int(), 128)
  let mismatch = Ok(decode_lossless_jpeg(data, samples=2)) catch { e => Err(e) }
  assert_true(mismatch is Err(Invalid(_)))
  for n in [-1, 0, 100_000_001] {
    let bad = Ok(decode_lossless_jpeg(data, samples=n)) catch { e => Err(e) }
    assert_true(bad is Err(InvalidOption(_)))
  }
}

///|
test "standalone JPEG returns components interleaved in frame order" {
  let data = b"\xff\xd8" +
    jpeg_frame(2, 2, channels=b"\x07\x11\x00\x0d\x11\x01") +
    jpeg_part(0xc4, jpeg_table(b"\x01") + jpeg_table(b"\x02", id=1)) +
    jpeg_scan(selectors=b"\x07\x00\x0d\x10") +
    b"\x40\xc2\xaf\xff\xd9"
  let pixels = decode_lossless_jpeg(data, samples=8)
  assert_eq(Array::makei(8, i => pixels[i].to_int()), [
    129, 125, 128, 128, 128, 123, 129, 125,
  ])
}
