// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// A uniform 8×8 monochrome LinearRaw. Only the HDR sibling in group G
// contains a 2×2 ProfileGainTableMap2. Its right column triples the light.
fn profile_pair(
  group : Int32,
  offset~ : Int32 = 0,
) -> @dng.RawImage raise @dng.DngError {
  let buf = @buffer.Buffer()
  fn ifd(fields : Array[(Int32, Int32, Int32, Int32)]) -> Unit {
    buf.write_uint16_le(fields.length().to_uint16())
    for (tag, kind, n, v) in fields {
      buf.write_uint16_le(tag.to_uint16())
      buf.write_uint16_le(kind.to_uint16())
      buf.write_int_le(n)
      buf.write_int_le(v)
    }
    buf.write_int_le(0)
  }
  buf.write_bytesview(b"II*\x00\x08\x00\x00\x00")
  ifd([
    (256, 3, 1, 8),
    (257, 3, 1, 8),
    (258, 3, 1, 8),
    (259, 3, 1, 1),
    (262, 3, 1, 34892),
    (273, 4, 1, 376),
    (277, 3, 1, 1),
    (278, 3, 1, 8),
    (279, 4, 1, 64),
    (50706, 1, 4, 0x0701),
    (50933, 4, 1, 192),
    (50936, 2, 4, 0x524453),
    (52552, 2, 2, 0x47),
  ])
  buf.write_bytesview(b"\x00".repeat(192 - buf.length()))
  buf.write_bytesview(b"IIRC\x08\x00\x00\x00")
  ifd([
    (50936, 2, 4, 0x524448),
    (51109, 10, 1, 176),
    (52544, 7, 88, 88),
    (52551, 7, 8, 80),
    (52552, 2, 2, group),
  ])
  buf.write_bytesview(b"\x00".repeat(272 - buf.length()))
  buf.write_bytesview(b"\x01\x00\x01\x00")
  buf.write_float_le(4.0F)
  buf.write_int_le(2)
  buf.write_int_le(2)
  for n in [0.5, 0.5, 0.25, 0.25] {
    buf.write_double_le(n)
  }
  buf.write_int_le(2)
  for n in [0.25F, 0.5F, 0.25F, 0.0F, 0.0F] {
    buf.write_float_le(n)
  }
  buf.write_int_le(0)
  for n in [1.0F, 1.0F, 3.0F] {
    buf.write_float_le(n)
  }
  buf.write_bytesview(b"\x00\x00\xff\xff".repeat(2))
  buf.write_int_le(offset)
  buf.write_int_le(1)
  buf.write_bytesview(b"\x80".repeat(64))
  @dng.decode(buf.to_bytes())
}

///|
test "linear rows take the HDR sibling's exposure offset and spatial gain before edits" {
  let raw = profile_pair(0x47, offset=-1)
  let source = hdr_profile(raw)
  assert_eq(raw.meta.camera.baseline_ev, 0.0)
  assert_eq(source.meta.camera.baseline_ev, -1.0)
  let target = source.develop_float(exposure=1.0, look=true)
  let color = source.scene_linear_color()
  let tile = source.scene(linear=true, y=3, height=1)
  color.to_linear(tile.data, 8, 0.5, 3.5, 1.0, 0.0)
  for i in 0..<24 {
    tile.data[i] *= 2.0F
  }
  color.to_display(tile.data, 8, 0.5, 3.5, 1.0, 0.0)
  for i, v in tile.data {
    let expected = read_float(target.pixels, (3 * 24 + i) * 4)
    assert_true((expected - v.to_double()).abs() < 0.00001)
  }
  assert_true(tile.data[0] < 1.0F && tile.data[21] > 1.4F)
  // Run the same exposure through the editor, with an independent SDR
  // scene and the same geometry on both sides of the gain calculation.
  let photo = @edit.Photo::new(8, 8)
  let scene = @edit.Scene::new(8, 8, raw.scene().data)
  let renderer = @edit.Renderer::new(
    photo,
    @edit.Analysis::new(scene, photo),
    scene,
    8,
    8,
  )
  let hdr_photo = @edit.Photo::new(
    8,
    8,
    to_linear=(r, n, x, y, dx, dy) => color.to_linear(r, n, x, y, dx, dy),
    to_display=(r, n, x, y, dx, dy) => color.to_display(r, n, x, y, dx, dy),
  )
  let hdr_scene = @edit.Scene::new(8, 8, source.scene(linear=true).data)
  let edits = { ..@edit.Edits::new(), exposure: 1.0, }
  let writer = @edit.JpegWriter::new(8, 8)
  let map = GainMap::new(writer, scale=1)
  let (scan, gain) = map.render(
    0,
    renderer,
    edits,
    linear=(hdr_photo, hdr_scene),
  )
  let plain = renderer.render_once(edits)
  assert_eq(scan, writer.encode(plain, 0))
  let reference = Array::makei(8 * 8 * 3, i => {
    Float::from_double(read_float(target.pixels, i * 4))
  })
  assert_eq(gain, map.strip(0, plain.bytes(), reference))
}

///|
test "an all-zero gain map produces the ordinary JPEG, including Exif and ICC" {
  let raw = profile_pair(0x47)
  let image = raw.develop(exposure=-5.0)
  let linear = hdr_profile(raw).develop_float(exposure=-5.0)
  let exif = b"II*\x00\x08\x00\x00\x00\x00\x00\x00\x00\x00\x00"
  let plain = jpeg(image, exif~)
  for rgb_gain_map in [false, true] {
    assert_true(jpeg(image, linear~, rgb_gain_map~, exif~) == plain)
  }
}

///|
test "the matching DNG 1.7 profile affects only the linear side and honors local gains" {
  let raw = profile_pair(0x47)
  let source = hdr_profile(raw)
  assert_eq(raw.meta.selected_profile, 0)
  assert_eq(source.meta.selected_profile, 1)
  assert_eq(hdr_profile(source).meta.selected_profile, 1)
  assert_eq(hdr_profile(profile_pair(0x48)).meta.selected_profile, 0)
  let scene = source.develop_float(look=true)
  let off = source.develop_float(profile_gain=false, look=true)
  assert_true(read_float(scene.pixels, 0) < 1.0)
  assert_true(read_float(scene.pixels, 7 * 12) > 1.4)
  assert_eq(read_float(off.pixels, 0), read_float(off.pixels, 7 * 12))
  let image = raw.develop()
  let plain = jpeg(image)
  let hdr = jpeg(image, linear=scene)
  let disabled = jpeg(image, linear=off)
  assert_true(hdr != disabled)
  let plain_scan = plain.find(b"\xff\xda").unwrap()
  let hdr_scan = hdr.find(b"\xff\xda").unwrap()
  let size = hdr.find(b"\xff\xd9\xff\xd8").unwrap() + 2
  assert_eq(plain[plain_scan:], hdr[hdr_scan:size])
  // Same data through a Worker, starting with Float32 triples instead of bytes.
  let map = GainMap::new(@edit.JpegWriter::new(8, 8))
  let pixels = Array::makei(8 * 8 * 3, i => {
    Float::from_double(read_float(scene.pixels, i * 4))
  })
  let gain = map.strip(0, image.pixels, pixels)
  let (header, secondary) = map.finish(size - hdr_scan - 14, gain)
  assert_eq(header + hdr[hdr_scan + 14:size].to_owned() + secondary, hdr)
}
