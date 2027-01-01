// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "DJI external MakerNote values keep their absolute file offsets" {
  // A single UNDEFINED at 2048, or a BYTE array at 2028 followed by
  // that UNDEFINED and two inline fields. The gap is not a private value.
  let blob = b"\x02\x10\x07\x00\x08\x00\x00\x00\x00\x08\x00\x00"
  let one = b"\x01\x00" + blob + b"\x00\x00\x00\x00"
  let outside = b"\x01\x00\x02\x10\x07\x00\x08\x00\x00\x00\x00\x7f\x00\x00\x00\x00\x00\x00"
  let four = b"\x04\x00\x01\x10\x01\x00\x14\x00\x00\x00\xec\x07\x00\x00" +
    blob +
    b"\x03\x10\x03\x00\x01\x00\x00\x00\x90\x06\x00\x00" +
    b"\x04\x10\x0b\x00\x01\x00\x00\x00\x00\x00\x80\x3f\x00\x00\x00\x00"
  for
    (make, note, data) in [
      ("DJI", one, b"position"),
      ("DJI", four, b"1234567890abcdefghijposition"),
      ("Lab", one, b"position"),
      ("DJI", one + b"x", b"position"),
      ("DJI", outside, b"position"),
    ] {
    let l = layout(2, 2, 1, 0, 0, Unsigned(16), Uncompressed)
    let file = test_camera(Monochrome).container(l)
    file.raw.fields[271] = ascii(make)
    file.raw.fields[34665] = Directories(4, [200])
    file.dirs.push({
      id: 200,
      next: 0,
      fields: { 37500: @dng.TiffValue::Field(7, note.length(), note[:]) },
    })
    let enc = start(file, l, None)
    let base = enc.assemble(enc.push(small(4, i => 11 * i)))
    let pos = 2056 - data.length()
    let source = base + Bytes::make(pos - base.length(), 0xa5) + data
    let result = convert_verified(source)
    guard @dng.tiff_directories(result)[1].fields[37500] is Field(7, _, stored) else {
      fail("missing MakerNote")
    }
    assert_eq(stored.to_owned(), note)
    if make == "DJI" && (note == one || note == four) {
      assert_true(result.length() >= 2056)
      assert_eq(result[pos:2056].to_owned(), data)
      assert_eq(result[pos - 1], b'\x00')
      let second = convert_verified(result)
      assert_eq(second[pos:2056].to_owned(), data)
    } else {
      assert_true(result.length() < pos)
    }
  }
}
