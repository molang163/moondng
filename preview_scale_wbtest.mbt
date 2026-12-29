// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn preview_raster(w : Int32, h : Int32, data : Bytes, jpeg~ : Bool) -> Bytes {
  container_fixture(root_omit=[50730, 50931, 50932], root_extra={
    256: (4, [w]),
    257: (4, [h]),
    258: (3, [8, 8, 8]),
    259: (3, [if jpeg { 7 } else { 1 }]),
    262: (3, [if jpeg { 6 } else { 2 }]),
    273: (4, [700]),
    277: (3, [3]),
    278: (4, [h]),
    279: (4, [data.length()]),
  }) +
  data
}

///|
test "a reduced camera JPEG uses the actual odd-sized chroma grid and checks EOI" {
  let stream = dct_header(
      13,
      9,
      channels=b"\x01\x22\x00\x02\x11\x00\x03\x11\x00",
    ) +
    dct_scan(b"\x00\x0f") +
    b"\xff\xd9"
  for edge in [1, 7, 12, 1600] {
    let file = preview_raster(13, 9, stream, jpeg=true)
    let image = decode_preview(file, edge~)
    let side = edge.min(13)
    assert_eq((image.width, image.height), ((9 * side + 6) / 13, side))
    assert_eq(image.pixels, Bytes::make(image.width * image.height * 3, 128))
  }
  let broken = preview_raster(
    13,
    9,
    stream[:stream.length() - 2].to_owned(),
    jpeg=true,
  )
  assert_true(
    (Ok(decode_preview(broken, edge=4)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
}

///|
test "area reduction of an RGB preview precedes display orientation" {
  let line = b"\xff\x00\x00\x00\xff\x00\x00\x00\xff\x00\x00\xff"
  let source = preview_raster(4, 2, line + line, jpeg=false)
  let image = decode_preview(source, edge=2, orientation=1)
  assert_eq((image.width, image.height), (2, 1))
  assert_eq(image.pixels, b"\x80\x80\x00\x00\x00\xff")
  let rotated = decode_preview(source, index=0, edge=2)
  assert_eq((rotated.width, rotated.height), (1, 2))
  assert_eq(rotated.pixels, image.pixels)
  assert_eq(
    decode_preview(source, edge=1600).pixels,
    decode_auxiliary(source).develop().pixels,
  )
  for (edge, direction) in [(0, 1), (2, 9)] {
    let bad = Ok(decode_preview(source, edge~, orientation=direction)) catch {
      e => Err(e)
    }
    assert_true(bad is Err(InvalidOption(_)))
  }
}
