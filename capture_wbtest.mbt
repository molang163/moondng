// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "prefer separate Exif, preserve MakerNote safety, raw identity and private data" {
  let m = inspect_dng(exif_fixture())
  assert_eq(m.capture.iso, Some(800))
  assert_eq(m.capture.iso_tag, None)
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
  let invalid = inspect_dng(
    container_fixture(root_extra={ 50741: (3, [2]), 50781: (1, [0, 1, 2]) }),
  )
  assert_false(invalid.capture.maker_note_safe)
  assert_eq(invalid.capture.raw_data_unique_id, None)
  assert_true(
    invalid.compatibility.issues.any(i => i.field == "MakerNoteSafety"),
  )
  assert_true(
    invalid.compatibility.issues.any(i => i.field == "RawDataUniqueID"),
  )
}

///|
test "malformed annotations are isolated from pixels and valid fields" {
  let data = container_fixture(
    root_extra={
      271: (3, [4]),
      700: (3, [1]),
      33434: (5, [1, 100]),
      33723: (7, [98, 97, 100]),
      34855: (4, [80]),
      50740: (7, [1, 2, 3, 4]),
    },
    root_omit=[50931, 50932],
  )
  let m = decode(data).meta
  assert_eq(m.make, "")
  assert_eq(m.capture.exposure_time, Some(0.01))
  assert_eq(m.capture.iso, None)
  assert_eq(m.capture.private_owner, None)
  assert_eq(m.capture.packets.map(p => p.kind), ["iptc"])
  assert_true(m.capture.iptc.is_empty())
  for name in ["Make", "ifd0.700", "ISO", "ifd0.50740", "IPTC"] {
    assert_true(m.compatibility.issues.any(i => i.field == name))
  }
  assert_eq(tag_bytes(data, "ifd0", 33723), b"bad")
  let malformed = container_fixture(root_extra={
    50708: (3, [1]),
    50736: (5, [1, 2]),
    50828: (1, [1, 2]),
    42036: (2, [0xff, 0]),
  })
  let capture = decode(malformed).meta.capture
  assert_eq(capture.unique_camera_model, None)
  assert_eq(capture.lens_info, [])
  assert_eq(capture.lens_model, None)
  assert_true(capture.packets.is_empty())
  let archive = Ok(embedded_original(malformed)) catch { e => Err(e) }
  assert_true(archive is Err(DngError::Invalid(_)))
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
test "signed Exif quantities retain their values and signs, including the MADV aperture and shutter" {
  for be in [false, true] {
    let m = inspect_dng(
      container_fixture(be~, root_extra={
        33434: (10, [373, 1000000]),
        33437: (10, [200, 100]),
        37386: (10, [35, 1]),
        37380: (10, [-1, 3]),
        50736: (10, [24, 1, 70, 1, 0, 0, 0, 0]),
      }),
    )
    assert_eq(m.capture.exposure_time, Some(0.000373))
    assert_eq(m.capture.f_number, Some(2.0))
    assert_eq(m.capture.focal_length, Some(35.0))
    assert_eq(m.capture.exposure_bias, Some(-1.0 / 3))
    assert_eq(m.capture.lens_info, [Some(24.0), Some(70.0), None, None])
    for field in ["ExposureTime", "FNumber", "FocalLength", "LensInfo"] {
      assert_true(m.compatibility.issues.any(i => i.field == field))
    }
    let apex = inspect_dng(
      container_fixture(be~, root_extra={
        33434: (10, [0, 0]),
        37378: (10, [-2, 1]),
      }),
    )
    assert_eq(apex.capture.exposure_time, None)
    assert_eq(apex.capture.f_number, Some(0.5))
    for field in ["ExposureTime", "ApertureValue"] {
      assert_true(apex.compatibility.issues.any(i => i.field == field))
    }
    let broken = inspect_dng(
        container_fixture(be~, root_extra={
          33434: (10, [1, -1]),
          33437: (10, [1, 0]),
          37386: (5, [-1, 1]),
        }),
      ).capture
    assert_eq(broken.exposure_time, None)
    assert_eq(broken.f_number, None)
    assert_eq(broken.focal_length, Some(4294967295.0))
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
  let c = root.gps_info([]).unwrap()
  assert_eq(c.latitude, Some(-35.5))
  assert_eq(c.longitude, None)
  let (dir, _, _) = raw_ifds(
    container_fixture(root_extra={
      2: (5, [45, 1, 0, 1, 0, 1]),
      5: (1, [1]),
      6: (5, [17, 2]),
    }),
  )
  assert_eq(dir.gps_info([]).unwrap().latitude, None)
  assert_eq(dir.gps_info([]).unwrap().altitude, Some(-8.5))
}

///|
test "GPS counts seconds in base 60 and accepts the antimeridian" {
  let (dir, _, _) = raw_ifds(
    container_fixture(root_extra={
      1: (2, [83, 0]),
      2: (5, [12, 1, 7, 1, 30, 1]),
      3: (2, [69, 0]),
      4: (5, [180, 1, 0, 1, 0, 1]),
    }),
  )
  let gps = dir.gps_info([]).unwrap()
  assert_eq(gps.latitude, Some(-12.125))
  assert_eq(gps.longitude, Some(180.0))
}

///|
test "a drone with two out-of-range coordinates has no GPS fix, including altitude" {
  for be in [true, false] {
    for lon in [120, 500, -500] {
      let (dir, _, _) = raw_ifds(
        container_fixture(be~, root_extra={
          1: (2, [78, 0]),
          2: (5, [500, 1, 0, 1, 0, 1]),
          3: (2, [69, 0]),
          4: (10, [lon, 1, 0, 1, 0, 1]),
          6: (10, [500, 1]),
        }),
      )
      let issues = []
      let gps = dir.gps_info(issues)
      if lon != 120 {
        assert_true(gps is None)
        assert_eq(issues.map(i => i.field), ["GPSLatitude", "GPSLongitude"])
      } else {
        assert_eq(gps.unwrap().longitude, Some(120.0))
        assert_eq(gps.unwrap().altitude, Some(500.0))
        assert_eq(issues.map(i => i.field), [
          "GPSLatitude", "GPSLongitude", "GPSAltitude",
        ])
        assert_true(issues[1].message.contains("SRATIONAL"))
        assert_true(issues[2].message.contains("SRATIONAL"))
      }
    }
  }
}

///|
test "broken GPS altitude and date do not erase usable coordinates" {
  let gps = container_fixture(root_omit=[50931, 50932], root_extra={
    1: (2, [78, 0]),
    2: (5, [35, 1, 30, 1, 0, 1]),
    3: (2, [69, 0]),
    4: (5, [45, 1, 0, 1, 0, 1]),
    6: (5, [15, 0]),
    29: (2, [0xff, 0]),
  })
  let (root, _, _) = raw_ifds(gps)
  let issues = []
  let c = root.gps_info(issues).unwrap()
  assert_true(issues.any(i => i.field == "GPSAltitude"))
  assert_true(issues.any(i => i.field == "GPSDateStamp"))
  assert_eq(c.latitude, Some(35.5))
  assert_eq(c.longitude, Some(45.0))
  assert_eq(c.altitude, None)
  assert_eq(c.date, None)
}

///|
test "IPTC IIM repetition, UTF-8, binary values, extended sizes and LONG padding" {
  let packet = b"\x1c\x01\x5a\x00\x03\x1b%G\x1c\x02\x19\x00\x02AB\x1c\x02\x19\x80\x04\x00\x00\x00\x05caf\xc3\xa9\x1c\x02\x00\x00\x02\x00\x02\x00\x00"
  let padded = parse_iptc(b"\x1c\x02\x19\x00\x04ABCD\x00\x00\x00")
  assert_eq(padded.length(), 1)
  assert_eq(padded[0].text, Some("ABCD"))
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
      b"\x1c\x02\x19\x00\x04ABCD\x00\x00\x00\x00", b"bad", b"\x1c\x02\x19\x00\x02A",
      b"\x1c\x02\x19\x80\x00", b"\x1c\x02\x19\x80\x04\xff\xff\xff\xff", b"\x1c\x02\x19\x80\x02\x00",
      b"\x1c\x02\x19\x00\x01A\x01",
    ] {
    let err = Ok(parse_iptc(damaged)) catch { e => Err(e) }
    assert_true(err is Err(DngError::Invalid(_)))
  }
}

///|
test "ISO overflow follows the designated long value, and APEX fills missing exposure fields" {
  for be in [false, true] {
    let c = inspect_dng(
        container_fixture(be~, root_extra={
          34855: (3, [65535]),
          34864: (3, [3]),
          34867: (4, [102400]),
          37377: (10, [-2, 1]),
          37378: (5, [4, 1]),
        }),
      ).capture
    assert_eq(c.iso, Some(102400U))
    assert_eq(c.iso_tag, Some(34867))
    assert_eq(c.exposure_time, Some(4.0))
    assert_eq(c.f_number, Some(4.0))
    for (kind, tag) in [(1, 34865), (2, 34866), (5, 34867), (7, 34866)] {
      let tags = { 34855: (3, [65535]), 34864: (3, [kind]) }
      tags[tag] = (4, [204800])
      let capture = inspect_dng(container_fixture(be~, root_extra=tags)).capture
      assert_eq(capture.iso, Some(204800U))
      assert_eq(capture.iso_tag, Some(tag))
    }
    let info = inspect_dng(
      container_fixture(be~, root_extra={
        34855: (3, [65535]),
        34864: (3, [1]),
        34867: (4, [123456]),
        41989: (3, [0]),
        50736: (5, [24, 1, 70, 1, 0, 0, 0, 0]),
      }),
    )
    assert_eq(info.capture.iso, Some(65535U))
    assert_eq(info.capture.iso_tag, None)
    assert_eq(info.capture.focal_length_35mm, None)
    guard info.info_json() is Object(fields) &&
      fields.get("capture") is Some(Object(capture)) else {
      fail("no capture")
    }
    assert_eq(capture["lens_info"].stringify(), "[24,70,null,null]")
  }
}

///|
test "interrupted GPS fixes are marked and raw fields remain readable" {
  let data = container_fixture(root_extra={
    1: (2, [78, 0]),
    2: (5, [35, 1, 30, 1, 0, 1]),
    6: (5, [100, 1]),
    9: (2, [86, 0]),
  })
  let (root, _, _) = raw_ifds(data)
  let gps = root.gps_info([]).unwrap()
  assert_eq(gps.status, Some("V"))
  assert_eq(gps.latitude, None)
  assert_eq(gps.altitude, None)
  assert_eq(tag_bytes(data, "ifd0", 6).length(), 8)
}

///|
test "preserve both Exif notices and distinguish the editor-only space" {
  for
    (value, photographer, editor) in [
      (b"Alice\x00Bob\x00", Some("Alice"), Some("Bob")),
      (b" \x00Editor\x00", None, Some("Editor")),
      (b"Carol\x00", Some("Carol"), None),
      (b" \x00", None, None),
    ] {
    let data = container_fixture(root_extra={
      33432: (2, value.to_array().map(v => v.to_int())),
    })
    let c = inspect_dng(data).capture
    assert_eq((c.copyright, c.editor_copyright), (photographer, editor))
    assert_eq(tag_bytes(data, "ifd0", 33432), value)
  }
}

///|
test "an archive outside IFD0 is not offered as the validated original" {
  let data = container_fixture(extra={ 50828: (7, [1, 2]) })
  assert_eq(inspect_dng(data).capture.packets.length(), 0)
  assert_eq(tag_bytes(data, "raw", 50828), b"\x01\x02")
}
