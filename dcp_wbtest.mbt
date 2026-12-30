// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn dcp_fixture(
  be~ : Bool = false,
  policy~ : Int32 = 0,
  signature~ : Int32 = 65,
) -> Bytes {
  container_fixture(be~, profile=signature, root_omit=[274], root_extra={
    50708: (2, [67, 97, 109, 49, 0]),
    50721: (10, [1, 1, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 1, 1, 1]),
    50778: (3, [21]),
    50936: (2, [87, 97, 114, 109, 0]),
    50941: (4, [policy]),
    51109: (10, [1, 4]),
  })
}

///|
test "standalone profiles retain only profile fields and use the target calibration" {
  for be in [true, false] {
    let source = dcp_fixture(be~)
    let profile = export_dcp(source)
    let dir = extra_profile(profile, 0UL, [])
    assert_eq(dir.file.le, !be)
    assert_eq(dir.text(50708), "Cam1")
    assert_eq(dir.text(50936), "Warm")
    assert_eq(dir.ints(50778, 1, types=[3]), [21])
    for tag in [330, 50723, 50730, 50931] {
      assert_false(dir.entries.contains(tag))
    }
    let target = container_fixture(be=!be, profile=66, root_extra={
      50708: (2, [67, 97, 109, 49, 0]),
      50730: (10, [2, 1]),
      50724: (10, [1, 1, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 1, 1, 1]),
    })
    let result = decode_with_dcp(target, profile)
    assert_eq(result.to_le_bytes(), decode(target).to_le_bytes())
    assert_eq(result.meta.selected_profile, 1)
    assert_eq(result.meta.camera_profiles[1].name, "Warm")
    assert_eq(result.meta.camera.baseline_ev, 2.25)
    assert_eq(result.meta.camera.profile1.calibration[0], 2.0)
    // Both IFDs start at offset 8. Calibration2 in the target must not
    // turn a single-light external profile into a two-light profile.
    assert_true(result.meta.camera.profile2 is None)
    assert_eq(result.with_profile(0).meta.camera.baseline_ev, 2.0)
    let mismatch = export_dcp(dcp_fixture(be~, signature=66, policy=3))
    assert_eq(
      decode_with_dcp(target, mismatch).meta.camera.profile1.calibration[0],
      1.0,
    )
  }
}

///|
test "DCP errors cover copying policy, model, missing matrices and truncated profiles" {
  for policy in [1, 2, 6] {
    assert_true(
      (Ok(export_dcp(dcp_fixture(policy~))) catch { e => Err(e) })
      is Err(Unsupported(_)),
    )
  }
  let source = dcp_fixture()
  let profile = export_dcp(source)
  assert_true(
    (Ok(export_dcp(source, index=1)) catch { e => Err(e) })
    is Err(InvalidOption(_)),
  )
  assert_true(
    (Ok(export_dcp(container_fixture())) catch { e => Err(e) })
    is Err(Unsupported(_)),
  )
  let other = container_fixture(root_extra={ 50708: (2, [67, 97, 109, 50, 0]) })
  assert_true(
    (Ok(decode_with_dcp(other, profile)) catch { e => Err(e) })
    is Err(InvalidOption(_)),
  )
  for
    bad in [
      b"",
      b"II\x2a\x00\x08\x00\x00\x00",
      profile[:profile.length() - 1].to_owned(),
    ] {
    assert_true(
      (Ok(decode_with_dcp(source, bad)) catch { e => Err(e) })
      is Err(Invalid(_)),
    )
  }
}

///|
fn dcp_big(be : Bool) -> Bytes {
  let data = big_profile_fixture(be~).to_array()
  // Add a ColorMatrix1 to the extra CR profile using its own byte order.
  store_tiff_uint(data, 1056, 3, 2, be)
  store_tiff_uint(data, 1082, 50721, 2, be)
  store_tiff_uint(data, 1084, 10, 2, be)
  store_tiff_uint(data, 1086, 9, 4, be)
  store_tiff_uint(data, 1090, 1500, 4, be)
  for i in 0..<9 {
    store_tiff_uint(data, 2524 + 8 * i, if i % 4 == 0 { 1 } else { 0 }, 4, be)
    store_tiff_uint(data, 2528 + 8 * i, 1, 4, be)
  }
  // The first directory parses, but its RGBTables field is broken.
  store_tiff_uint(data, 644, 2, 8, !be)
  store_tiff_uint(data, 652, 816, 8, !be)
  store_tiff_uint(data, 816, 2650, 8, !be)
  store_tiff_uint(data, 824, 1024, 8, !be)
  for i in 0..<220 {
    data[2650 + i] = data[1024 + i]
  }
  store_tiff_uint(data, 2650 + 160, 0, 4, be)
  // Keep the rejected copy's matrix out of the mask strip at 4096.
  store_tiff_uint(data, 2650 + 66, 350, 4, be)
  Bytes::from_array(data)
}

///|
test "export by logical index skips broken profiles and supports opposite-endian BigTIFF" {
  for be in [false, true] {
    let file = dcp_big(be)
    let dcp = export_dcp(file)
    assert_eq(extra_profile(dcp, 0UL, []).file.le, be)
    let result = decode_with_dcp(file, dcp)
    assert_eq(result.meta.selected_profile, 2)
    assert_eq(result.chosen().info.rgb_tables, ["Sky region"])
    assert_eq(result.masks.length(), 1)
  }
}

///|
async test "DCP range reads agree with full-file profile export, masks and decoding" {
  for be in [false, true] {
    let file = dcp_big(be)
    let size = file.length().to_int64()
    async fn read(pos : Int64, n : Int32) -> Bytes {
      @async.pause()
      file[pos.to_int():pos.to_int() + n].to_owned()
    }
    let dcp = export_dcp(file)
    assert_eq(export_dcp_at(size, read, index=1), dcp)
    let result = decode_with_dcp(file, dcp)
    let other = decode_with_dcp_at(size, read, dcp)
    assert_eq(other.meta.info_json(), result.meta.info_json())
    assert_eq(other.to_le_bytes(), result.to_le_bytes())
    assert_eq(other.masks.length(), 1)
  }
}

///|
test "export refuses an ignored ProfileGainTableMap2 even with a valid fallback" {
  for be in [false, true] {
    fn make(gamma : Float) -> Bytes {
      container_fixture(be~, extra={ 52525: gain_curves(be~) }, root_extra={
        50721: (10, [1, 1, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 1, 1, 1]),
        50778: (3, [21]),
        52544: gain_map2(3, gamma, be~),
      })
    }
    let bad = make(0.0F)
    assert_eq(decode(bad).chosen().gain.unwrap().version, 1)
    assert_true(
      (Ok(export_dcp(bad)) catch { e => Err(e) })
      is Err(Invalid("invalid ProfileGainTableMap2")),
    )
    let good = make(1.0F)
    let dcp = export_dcp(good)
    assert_true(extra_profile(dcp, 0UL, []).entries.contains(52544))
    assert_eq(decode_with_dcp(good, dcp).chosen().gain.unwrap().version, 2)
  }
}
