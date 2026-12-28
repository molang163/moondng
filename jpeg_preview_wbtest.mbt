// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "copy a standalone preview verbatim and leave multi-strip JPEG to decoding" {
  let stream = dct_header(8, 8, channels=b"\x01\x11\x00") +
    dct_scan(b"\x3f", selectors=b"\x01\x00") +
    b"\xff\xd9"
  for be in [true, false] {
    let tags = {
      256: (4, [8]),
      257: (4, [8]),
      258: (3, [8]),
      259: (3, [7]),
      262: (3, [1]),
      273: (4, [700]),
      278: (4, [8]),
      279: (4, [stream.length()]),
    }
    fn header() -> Bytes {
      container_fixture(be~, root_omit=[50931, 50932], root_extra=tags)
    }
    let data = header() + stream
    assert_eq(jpeg_preview(data), Some(stream))
    assert_eq(jpeg_preview(data, index=0), Some(stream))
    assert_true(
      (Ok(jpeg_preview(data, index=1)) catch { e => Err(e) })
      is Err(InvalidOption(_)),
    )
    let broken = data[:data.length() - 2].to_owned() + b"\x00\x00"
    assert_true(
      (Ok(jpeg_preview(broken)) catch { e => Err(e) }) is Err(Invalid(_)),
    )
    tags[257] = (4, [16])
    tags[273] = (4, [700, 700 + stream.length()])
    tags[279] = (4, [stream.length(), stream.length()])
    let both = header() + stream + stream
    assert_eq(jpeg_preview(both), None)
    assert_eq(decode_auxiliary(both).data.length(), 128)
  }
}
