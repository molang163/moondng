// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// A uniform 8×8 monochrome LinearRaw. Only the HDR sibling in group G
// contains a 2×2 ProfileGainTableMap2. Its right column triples the light.
fn profile_pair(group : Int32) -> @dng.RawImage raise @dng.DngError {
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
    (273, 4, 1, 352),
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
    (52544, 7, 88, 72),
    (52551, 7, 8, 64),
    (52552, 2, 2, group),
  ])
  buf.write_uint16_le(0)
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
  buf.write_bytesview(b"\x80".repeat(64))
  @dng.decode(buf.to_bytes())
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
