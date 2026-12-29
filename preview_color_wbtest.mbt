// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn preview_color_fixture(
  gray~ : Bool = false,
  space? : Int32,
  icc? : Array[Int32],
  markers~ : Array[Bytes] = [],
) -> PreviewColor raise DngError {
  let n = if gray { 1 } else { 3 }
  let tags = {
    257: (4, [8 * markers.length().max(1)]),
    259: (3, [if markers.is_empty() { 1 } else { 7 }]),
    262: (3, [if gray { 1 } else { 2 }]),
    277: (3, [n]),
  }
  if space is Some(code) {
    tags[50970] = (4, [code])
  }
  if icc is Some(bytes) {
    tags[34675] = (7, bytes)
  }
  let data = @buffer.Buffer()
  data.write_bytesview(container_fixture(root_extra=tags))
  let offsets = []
  let counts = []
  for app in markers {
    offsets.push(data.length())
    let jpeg = dct_header(8, 8) + app + dct_scan(b"\x03") + b"\xff\xd9"
    // A secondary JPEG after EOI is outside the primary preview's header.
    let block = jpeg +
      b"\xff\xd8" +
      jpeg_part(0xe2, b"ICC_PROFILE\x00\x01\x01bad") +
      b"\xff\xd9"
    data.write_bytesview(block)
    counts.push(block.length())
  }
  let (dir, _, _) = raw_ifds(data.to_bytes())
  let layout = Storage::{
    wider_sof3: false,
    lossy_jxl: false,
    dither_jxl8: false,
    jpeg_tables: None,
    chroma: None,
    baseline_preview: !markers.is_empty(),
    cfa_dct: false,
    tiled: false,
    width: 8,
    height: 8,
    across: 1,
    blocks_per_plane: markers.length().max(1),
    block_planes: n,
    offsets,
    source_offsets: [],
    counts,
    recovered_strip_size: false,
  }
  dir.preview_color(layout, auxiliary_info([dir], 1)[0])
}

///|
test "preview defaults, wide gamuts, and the linear ProPhoto toe" {
  let RGB(r, g, b) = preview_color_fixture(gray=true).apply([0.5])
  check_rgb([r, g, b], Array::make(3, 0.217637640824031))
  let RGB(r, g, b) = preview_color_fixture().apply([0.0, 0.5, 1.0])
  check_rgb([r, g, b], [0.0, 0.214041140482233, 1.0])
  let RGB(r, g, b) = preview_color_fixture(space=3).apply([1.0, 0.5, 0.015625])
  check_rgb([r, g, b], [1.31161157854525, 0.21775552814439, -0.00923683367545])
  let RGB(r, g, b) = preview_color_fixture(space=4).apply([1.0, 0.5, 0.015625])
  check_rgb([r, g, b], [1.8250678109696, 0.12491543150336, -0.05144157778524])
  assert_true(
    (Ok(preview_color_fixture(space=0)) catch { e => Err(e) })
    is Err(Unsupported(_)),
  )
  assert_true(
    (Ok(preview_color_fixture(space=1)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
}

///|
test "preview ICC uses the IFD first, then numbered JPEG APP2 fragments" {
  let curve = b"curv" + opcode_words([0, 0])
  let gray = icc_fixture(b"GRAY", b"kTRC", curve)
  assert_eq(
    preview_color_fixture(gray=true, icc=gray).apply([0.5]).tuple(),
    (0.5, 0.5, 0.5),
  )
  let table = b"mAB " +
    opcode_words([0, 0x03030000, 32, 0, 0, 0, 0]) +
    curve.repeat(3)
  let rgb = icc_fixture(b"RGB ", b"A2B0", table)
  let bytes = Bytes::from_array(rgb.map(x => x.to_byte()))
  let a = jpeg_part(0xe2, b"ICC_PROFILE\x00\x01\x02" + bytes[:73].to_owned())
  let b = jpeg_part(0xe2, b"ICC_PROFILE\x00\x02\x02" + bytes[73:].to_owned())
  let app = b"ICC_PROFILE\x00\x01\x01" + bytes
  let mpf = jpeg_part(0xe2, b"MPF\x00other")
  let k = 32768.0 / 65535.0
  for
    color in [
      preview_color_fixture(space=3, markers=[b + mpf + a, a + b]),
      preview_color_fixture(markers=[jpeg_part(0xe2, app + b"\x00\x00")]),
      preview_color_fixture(icc=rgb, markers=[a]),
    ] {
    let RGB(r, g, b) = color.apply([0.9642 * k, k, 0.8249 * k])
    check_rgb([r, g, b], [1.0, 1.0, 1.0])
  }
  for
    markers in [
      b,
      a + a,
      a + jpeg_part(0xe2, b"ICC_PROFILE\x00\x02\x03x"),
      jpeg_part(0xe2, b"ICC_PROFILE\x00\x00\x01x"),
      jpeg_part(0xe2, b"ICC_PROFILE\x00\x01"),
      jpeg_part(0xe2, b"ICC_PROFILE\x00\x01\x01bad"),
      jpeg_part(0xe2, app + b"\x00\x01"),
      jpeg_part(0xe2, app[:app.length() - 1].to_owned()),
      b"\xff\xe2\xff\xff",
    ] {
    assert_true(
      (Ok(preview_color_fixture(markers=[markers])) catch { e => Err(e) })
      is Err(Invalid(_)),
    )
  }
  let conflict = jpeg_part(
    0xe2,
    b"ICC_PROFILE\x00\x01\x01" + Bytes::from_array(gray.map(x => x.to_byte())),
  )
  assert_true(
    (Ok(preview_color_fixture(markers=[a + b, conflict])) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
  // A three-channel device need not be RGB.
  for icc in [gray, icc_fixture(b"CMY ", b"A2B0", table), [1, 2, 3]] {
    assert_true(
      (Ok(preview_color_fixture(icc~)) catch { e => Err(e) }) is Err(Invalid(_)),
    )
  }
}
