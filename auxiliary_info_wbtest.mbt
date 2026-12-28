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
test "damaged auxiliary fields warn without replacing or blocking the sensor" {
  for be in [true, false] {
    let expected = decode(container_fixture(be~)).to_le_bytes()
    for (role, photo) in [(1, 1), (4, 4), (8, 51177), (65540, 52527)] {
      let tags = {
        254: (4, [role]),
        256: (4, [2]),
        257: (4, [2]),
        258: (3, [8]),
        262: (3, [photo]),
        273: (4, [700]),
        279: (4, [4]),
      }
      fn image() -> Bytes {
        container_fixture(be~, root_extra=tags) + b"\x01\x02\x03\x04"
      }
      for
        (tag, bad) in [
          (256, (2, [65, 0])),
          (258, (2, [65, 0])),
          (262, (2, [65, 0])),
          (273, (2, [65, 0])),
          (273, (4, [704])),
          (279, (4, [3])),
        ] {
        let saved = tags[tag]
        tags[tag] = bad
        let data = image()
        let raw = decode(data)
        assert_eq(raw.to_le_bytes(), expected)
        assert_eq(raw.meta.auxiliary[0].subfile_type, role)
        assert_true(
          raw.meta.compatibility.issues.any(i => i.field == "image 0"),
        )
        assert_true(
          (Ok(decode_auxiliary(data, index=0)) catch { e => Err(e) }) is Err(_),
        )
        tags[tag] = saved
      }
      assert_false(
        decode(image()).meta.compatibility.issues.any(i => i.field == "image 0"),
      )
      tags[254] = (2, [65, 0])
      let unknown = decode(image())
      assert_eq(unknown.to_le_bytes(), expected)
      assert_true(unknown.meta.auxiliary.is_empty())
      assert_true(
        unknown.meta.compatibility.issues.any(i => i.field == "NewSubfileType"),
      )
      tags[254] = (4, [role])
      tags[273] = (4, [640])
      assert_true(container_error(image()) is Invalid(_))
    }
  }
}

///|
test "only a recognized auxiliary IFD can end early at a zero next link" {
  for be in [true, false] {
    let original = container_fixture(be~)
    for count in [10, 256] {
      let bytes = original.to_array()
      store_tiff_uint(bytes, 8, count, 2, !be)
      let raw = decode(Bytes::from_array(bytes))
      assert_eq(raw.to_le_bytes(), decode(original).to_le_bytes())
      assert_true(raw.meta.compatibility.issues.any(i => i.field == "image 0"))
    }
    let bad = original.to_array()
    store_tiff_uint(bad, 192, 256, 2, !be)
    assert_true(container_error(Bytes::from_array(bad)) is Invalid(_))
  }
}

///|
test "the short last strip of a preview may end exactly at the last row" {
  for be in [true, false] {
    let tags = {
      256: (4, [2]),
      257: (4, [3]),
      258: (3, [8]),
      262: (3, [1]),
      273: (4, [700, 704]),
      278: (3, [2]),
      279: (3, [4, 2]),
    }
    for n in [2, 1] {
      tags[279] = (3, [4, n])
      let data = container_fixture(be~, root_extra=tags, root_omit=[
          50931, 50932,
        ]) +
        b"123456"
      let meta = decode(data).meta
      assert_eq(
        meta.compatibility.issues.any(i => i.field == "image 0"),
        n == 1,
      )
    }
  }
}

///|
test "an enhanced layer inherits the main crop in pixels until it specifies its own size" {
  let parent = inspect_dng(
    container_fixture(omit=[50829], extra={
      257: (4, [6]),
      273: (4, [640, 676]),
      279: (3, [36, 36]),
      50720: (3, [5, 5]),
    }) +
    Bytes::make(12, 0),
  )
  for side in [7, 8, 5, 4] {
    for extra in [{}, { 50719: (3, [2, 2]) }, { 50720: (5, [0, 0, 1, 0]) }] {
      let (layer, _, _) = raw_ifds(container_fixture(root_extra=extra))
      let (active, crop, origin, size) = layer.geometry(
        side,
        side,
        enhanced=parent,
      )
      assert_eq(origin, [1.0, 1.0])
      assert_eq(size, [5.0, 5.0])
      let edge = if side >= 6 { 1 } else { 0 }
      assert_eq(crop, Rect::{
        x: edge,
        y: edge,
        width: side.min(5),
        height: side.min(5),
      })
      let image = {
        ..parent,
        active,
        crop,
        default_crop_origin: origin,
        default_crop_size: size,
      }
      let window = image.render_geometry(false).unwrap()
      assert_eq(window.x, edge.to_double())
      assert_eq(window.width, side.min(5).to_double())
      assert_eq(window.bounds.width, 5)
    }
  }
  for x in [0, 2] {
    let extra = { 50720: (3, [4, 4]) }
    if x > 0 {
      extra[50719] = (3, [x, x])
    }
    let (layer, _, _) = raw_ifds(container_fixture(root_extra=extra))
    let (_, crop, _, _) = layer.geometry(8, 8, enhanced=parent)
    assert_eq(crop, Rect::{ x, y: x, width: 4, height: 4, })
  }
}

///|
test "a secondary orientation cannot block or rotate the main image" {
  for be in [true, false] {
    for
      (tag, expected) in [
        ((2, [65, 0]), 0),
        ((3, [11]), 0),
        ((3, [0]), 1),
        ((3, [9]), 1),
        ((1, [6]), 6),
        ((1, [255]), 0),
        ((3, [2]), 2),
      ] {
      let (file, big) = tiff_header(
        container_fixture(be~, extra={ 254: (4, [1]), 274: tag }),
      )
      let versions = file.directory(8, big).version(1, 1, false, 1, 1)
      let layer = auxiliary_info([file.directory(192, big)], 6, versions~)[0]
      assert_eq(layer.orientation, expected)
      assert_eq(
        versions.issues.any(i => i.field == "Orientation"),
        expected != 2,
      )
    }
  }
}

///|
test "a malformed mask rectangle does not block the main image" {
  let data = container_fixture(root_extra={
    254: (4, [65540]),
    262: (3, [52527]),
    52526: (2, [65, 0]),
    52536: (3, [1]),
  })
  let raw = decode(data)
  assert_eq(raw.to_le_bytes(), decode(container_fixture()).to_le_bytes())
  assert_true(raw.meta.compatibility.issues.any(i => i.field == "MaskSubArea"))
}

///|
test "incomplete strip and color fields make a preview unusable, not the sensor" {
  let expected = decode(container_fixture()).to_le_bytes()
  for tag in [256, 257, 258, 262, 273, 279, 50970, 51112] {
    let tags = {
      256: (4, [2]),
      257: (4, [2]),
      258: (3, [8]),
      262: (3, [1]),
      273: (4, [700]),
      279: (4, [4]),
    }
    if tag > 50000 {
      tags[tag] = (2, [65, 0])
    } else {
      tags.remove(tag)
    }
    let data = container_fixture(root_extra=tags, root_omit=[262, 50931]) +
      b"1234"
    let raw = decode(data)
    assert_eq(raw.to_le_bytes(), expected)
    assert_true(raw.meta.compatibility.issues.any(i => i.field == "image 0"))
    assert_true(
      (Ok(decode_auxiliary(data, index=0)) catch { e => Err(e) }) is Err(_),
    )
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
    }) +
    b"\x00\x00\x00\x55\xaa\xff"
  let map = decode_auxiliary(data, index=0)
  assert_eq(map.distance_at(0, 1), Some(2.0))
  assert_eq(map.distance_at(2, 1), Some(4.0))
  assert_eq(map.distance_at(3, 0), None)
}
