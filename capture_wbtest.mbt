// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "prefer separate Exif, preserve MakerNote safety, raw identity and private data" {
  let m = inspect_dng(exif_fixture())
  assert_eq(m.capture.iso, Some(800))
  assert_false(m.capture.maker_note_safe)
  assert_eq(m.capture.packets.length(), 1)
  assert_eq(m.capture.packets[0].kind, "maker-note")
  assert_eq(m.capture.packets[0].directory, "exif")
  let data = container_fixture(root_extra={
    50709: (1, [65, 66, 0]),
    50736: (5, [24, 1, 70, 1, 0, 0, 0, 0]),
    50740: (1, [65, 66, 67, 0, 10, 11, 12, 13]),
    50741: (3, [1]),
    50781: (1, Array::makei(16, i => i + 240)),
  })
  let c = inspect_dng(data).capture
  assert_eq(c.localized_camera_model, Some("AB"))
  assert_eq(c.private_owner, Some("ABC"))
  assert_true(c.maker_note_safe)
  assert_eq(c.lens_info, [Some(24.0), Some(70.0), None, None])
  assert_eq(c.raw_data_unique_id, Some("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"))
  assert_eq(tag_bytes(data, "ifd0", 50740), b"ABC\x00\x0a\x0b\x0c\x0d")
  assert_eq(private_owner(b"binary\xfa\x00"), None)
  assert_eq(private_owner(b"unterminated"), None)
  assert_true(
    container_error(container_fixture(root_extra={ 50741: (3, [2]) }))
    is Invalid(_),
  )
  assert_true(
    container_error(container_fixture(root_extra={ 50781: (1, [0, 1, 2]) }))
    is Invalid(_),
  )
}

///|
test "TIFF/EP and raw field fallbacks work in either byte order" {
  for be in [false, true] {
    let data = container_fixture(
      be~,
      root_extra={
        33434: (5, [1, 125]),
        33437: (5, [28, 10]),
        34855: (3, [320]),
        37380: (10, [-3, 2]),
        37386: (5, [35, 1]),
      },
      extra={ 50781: (1, Array::make(16, 0)) },
    )
    let c = inspect_dng(data).capture
    assert_eq(c.iso, Some(320))
    assert_eq(c.f_number, Some(2.8))
    assert_eq(c.exposure_time, Some(0.008))
    assert_eq(c.exposure_bias, Some(-1.5))
    assert_eq(c.focal_length, Some(35.0))
    assert_eq(c.raw_data_unique_id, Some("00000000000000000000000000000000"))
  }
}

///|
test "GPS signs, minutes, zero denominators and missing hemisphere" {
  let gps = container_fixture(root_extra={
    1: (2, [83, 0]),
    2: (5, [35, 1, 30, 1, 0, 1]),
    3: (2, [87, 0]),
    4: (5, [45, 1, 0, 1, 0, 0]),
  })
  let (root, _, _) = raw_ifds(gps)
  let c = root.gps_info()
  assert_eq(c.latitude, Some(-35.5))
  assert_eq(c.longitude, None)
  let (dir, _, _) = raw_ifds(
    container_fixture(root_extra={
      2: (5, [45, 1, 0, 1, 0, 1]),
      5: (1, [1]),
      6: (5, [17, 2]),
    }),
  )
  assert_eq(dir.gps_info().latitude, None)
  assert_eq(dir.gps_info().altitude, Some(-8.5))
}

///|
test "IPTC IIM repetition, UTF-8, binary values, extended sizes and LONG padding" {
  let packet = b"\x1c\x01\x5a\x00\x03\x1b%G\x1c\x02\x19\x00\x02AB\x1c\x02\x19\x80\x04\x00\x00\x00\x05caf\xc3\xa9\x1c\x02\x00\x00\x02\x00\x02\x00\x00"
  let entries = parse_iptc(packet)
  assert_eq(entries.length(), 4)
  assert_eq(entries[1].dataset, 25)
  assert_eq(entries[1].text, Some("AB"))
  assert_eq(entries[2].dataset, 25)
  assert_eq(entries[2].text, Some("café"))
  assert_eq(entries[3].text, None)
  for be in [true, false] {
    let m = inspect_dng(
      container_fixture(be~, root_extra={ 33723: (4, [0x1c021900, 0x02414200]) }),
    )
    assert_eq(m.capture.iptc[0].text, Some("AB"))
  }
  for
    damaged in [
      b"bad", b"\x1c\x02\x19\x00\x02A", b"\x1c\x02\x19\x80\x00", b"\x1c\x02\x19\x80\x04\xff\xff\xff\xff",
      b"\x1c\x02\x19\x80\x02\x00", b"\x1c\x02\x19\x00\x01A\x01",
    ] {
    let err = Ok(parse_iptc(damaged)) catch { e => Err(e) }
    assert_true(err is Err(DngError::Invalid(_)))
  }
}
