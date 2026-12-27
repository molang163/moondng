// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "JPEG XL hints belong to each auxiliary IFD and never leak to the main RAW" {
  for be in [true, false] {
    let tags = {
      259: (3, [52546]),
      52553: (11, [0x40000000]),
      52554: (4, [7]),
      52555: (4, [2]),
    }
    let m = inspect_dng(container_fixture(be~, root_extra=tags))
    assert_eq(m.jxl_distance, None)
    let p = m.auxiliary[0]
    assert_eq(p.jxl_distance, Some(2.0))
    assert_eq(p.jxl_effort, Some(7))
    assert_eq(p.jxl_decode_speed, Some(2))
    tags[52554] = (4, [10])
    let main = decode(container_fixture(be~, root_extra=tags)).meta
    let preview = main.auxiliary[0]
    assert_eq(preview.jxl_effort, None)
    assert_eq(preview.jxl_decode_speed, Some(2))
    assert_eq(preview.jxl_distance, Some(2.0))
    assert_true(
      main.compatibility.issues.any(i => {
        i.field == "JXLEffort" && i.message == "invalid JXLEffort"
      }),
    )
    tags[259] = (3, [7])
    let jpeg = inspect_dng(container_fixture(be~, root_extra=tags))
    assert_eq(jpeg.auxiliary[0].jxl_effort, None)
  }
}

///|
test "preview descriptions do not block the main RAW or hide adjacent fields" {
  for be in [true, false] {
    let data = container_fixture(be~, root_extra={
      50966: (2, [0xff, 0]),
      50967: (2, [65, 0]),
      50969: (1, [8]),
    })
    let m = decode(data).meta
    let p = m.auxiliary[0].preview.unwrap()
    assert_eq(p.application, "")
    assert_eq(p.version, "A")
    assert_eq(p.digest, [])
    for field in ["PreviewApplicationName", "PreviewSettingsDigest"] {
      assert_true(m.compatibility.issues.any(i => i.field == field))
    }
    let digest = Array::makei(16, i => 255 - i)
    let tagged = inspect_dng(
      container_fixture(be~, root_extra={ 50969: (7, digest) }),
    )
    assert_eq(tagged.auxiliary[0].preview.unwrap().digest, digest)
    assert_true(
      tagged.compatibility.issues.any(i => i.field == "PreviewSettingsDigest"),
    )
  }
}

///|
test "bad layer names leave the main image readable but cannot identify a mask" {
  for be in [true, false] {
    let bad_name = (2, [0xff, 0])
    let data = container_fixture(be~, root_extra={
      254: (4, [65540]),
      256: (4, [6]),
      257: (4, [5]),
      262: (3, [52527]),
      52526: bad_name,
      52528: bad_name,
    })
    let m = decode(data).meta
    let layer = m.auxiliary[0]
    assert_eq(layer.semantic_name, "")
    assert_eq(layer.semantic_instance_id, "")
    for name in ["SemanticName", "SemanticInstanceID"] {
      assert_eq(m.compatibility.issues.filter(i => i.field == name).length(), 1)
    }
    assert_true(
      (Ok(decode_auxiliary(data, index=0)) catch { e => Err(e) })
      is Err(Invalid("missing SemanticName")),
    )
    let enhanced = decode(
        container_fixture(be~, root_extra={
          254: (4, [16]),
          262: (3, [34892]),
          51182: bad_name,
        }),
      ).meta
    assert_eq(enhanced.auxiliary[0].enhance_params, "")
    assert_true(
      enhanced.compatibility.issues.any(i => i.field == "EnhanceParams"),
    )
  }
}

///|
test "only primary previews are eligible, rendered before reduced camera data" {
  let m = inspect_dng(
    container_fixture(root_extra={
      256: (3, [12]),
      257: (3, [8]),
      50970: (4, [3]),
      50966: (2, [65, 0]),
    }),
  )
  assert_eq(m.auxiliary.length(), 1)
  let first = m.auxiliary[0]
  assert_eq(first.ifd_offset, 8L)
  assert_eq(first.preview.unwrap().application, "A")
  assert_eq(first.preview.unwrap().color_space, 3)
  let big = { ..first, width: 48, height: 36, index: 1, }
  let alternate = { ..big, role: Alternative, index: 2, }
  let reduced = { ..big, photometric: 34892, }
  let m = { ..m, auxiliary: [alternate], }
  assert_eq(m.preferred_preview(), None)
  m.auxiliary.push(reduced)
  assert_eq(m.preferred_preview(), Some(1))
  m.auxiliary.push(first)
  assert_eq(m.preferred_preview(), Some(0))
  m.auxiliary[1] = big
  assert_eq(m.preferred_preview(), Some(1))
}

///|
test "empty proxy placeholders, including 0/0 crop pairs, are not dimensions" {
  for be in [true, false] {
    for pair in [(4, [0, 0]), (5, [0, 0, 0, 0])] {
      let tags = { 51089: (4, [0, 0]), 51090: (4, [0, 0]), 51091: pair }
      assert_true(
        inspect_dng(container_fixture(be~, root_extra=tags)).proxy is None,
      )
      tags[51089] = (3, [100, 150])
      let sizes = inspect_dng(container_fixture(be~, root_extra=tags)).proxy.unwrap()
      assert_eq(sizes.default_final_size, [100.0, 150.0])
      assert_eq(sizes.best_quality_final_size, sizes.default_final_size)
      assert_eq(sizes.default_crop_size, sizes.default_final_size)
      tags[51091] = (5, [100, 1, 145, 0])
      let broken = container_fixture(be~, root_extra=tags)
      let (root, _, _) = raw_ifds(broken)
      assert_true(
        (Ok(root.proxy_pair(51091)) catch { e => Err(e) }) is Err(Invalid(_)),
      )
      let m = decode(broken).meta
      assert_true(
        m.compatibility.issues.any(i => i.field == "OriginalDefaultCropSize"),
      )
      assert_eq(m.proxy.unwrap().default_crop_size, sizes.default_final_size)
    }
  }
}

///|
test "inverse distance, zero over zero and an infinite far endpoint stay distinct" {
  for be in [true, false] {
    let fields = {
      51177: (3, [2]),
      51178: (5, [1, 2]),
      51179: (5, [1, 0]),
      51180: (3, [1]),
      51181: (3, [2]),
    }
    let d = inspect_dng(container_fixture(be~, root_extra=fields)).depth.unwrap()
    assert_eq(d.distance(0.0), Some(0.5))
    assert_eq(d.distance(0.75), Some(2.0))
    assert_eq(d.distance(1.0), Some(@double.infinity))
    assert_eq(d.distance(-0.01), None)
    let unspecified = { ..d, format: 0, }
    assert_eq(unspecified.distance(0.0), Some(0.5))
    assert_eq(unspecified.distance(0.5), None)
    assert_eq(unspecified.distance(1.0), Some(@double.infinity))
    fields[51177] = (3, [1])
    let broken = container_fixture(be~, root_extra=fields)
    let (root, _, _) = raw_ifds(broken)
    assert_true(
      (Ok(root.depth_info([])) catch { e => Err(e) }) is Err(Invalid(_)),
    )
    let m = decode(broken).meta
    assert_true(m.depth is None)
    assert_true(m.compatibility.issues.any(i => i.field == "DepthInfo"))
    fields[51179] = (5, [3, 2])
    let linear = inspect_dng(container_fixture(be~, root_extra=fields)).depth.unwrap()
    assert_eq(linear.distance(0.25), Some(0.75))
    assert_eq({ ..linear, format: 2, }.distance(0.5), Some(0.75))
    fields[51179] = (5, [0, 0])
    let unknown = inspect_dng(container_fixture(be~, root_extra=fields)).depth.unwrap()
    assert_eq(unknown.distance(0.0), Some(0.5))
    assert_eq(unknown.distance(0.5), None)
    assert_eq(unknown.distance(1.0), None)
  }
}

///|
test "8/0/8 thumbnail requires exactly one complete RGB8 strip" {
  let tags = {
    256: (3, [2]),
    257: (3, [1]),
    258: (3, [8, 0, 8]),
    273: (4, [700]),
    277: (3, [3]),
    279: (4, [6]),
  }
  let strip = b"\x01\x02\x03\x04\x05\x06"
  let data = container_fixture(root_extra=tags, root_omit=[50931, 50932]) +
    strip
  assert_eq(decode_auxiliary(data).develop(orientation=1).pixels, strip)
  for (bits, count) in [([8, 0, 8], 5), ([8, 0, 8], 7), ([8, 4, 8], 6)] {
    tags[258] = (3, bits)
    tags[279] = (4, [count])
    let bad = container_fixture(root_extra=tags, root_omit=[50931, 50932]) +
      strip +
      b"\x07"
    assert_true((Ok(decode_auxiliary(bad)) catch { e => Err(e) }) is Err(_))
  }
}

///|
test "stored depth coordinates use the row width before calibration" {
  let data = container_fixture(root_omit=[50730, 50931, 50932], root_extra={
    254: (4, [8]),
    256: (3, [3]),
    257: (3, [2]),
    258: (3, [8]),
    262: (3, [51177]),
    273: (4, [700]),
    279: (4, [6]),
    51177: (3, [1]),
    51178: (5, [1, 1]),
    51179: (5, [4, 1]),
  }) + b"\x00\x00\x00\x55\xaa\xff"
  let map = decode_auxiliary(data, index=0)
  assert_eq(map.distance_at(0, 1), Some(2.0))
  assert_eq(map.distance_at(2, 1), Some(4.0))
  assert_eq(map.distance_at(3, 0), None)
}
