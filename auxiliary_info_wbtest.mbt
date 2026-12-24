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
    assert_true(
      container_error(container_fixture(be~, root_extra=tags))
      is Invalid("invalid JXLEffort"),
    )
    tags[259] = (3, [7])
    let jpeg = inspect_dng(container_fixture(be~, root_extra=tags))
    assert_eq(jpeg.auxiliary[0].jxl_effort, None)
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
      let result = Ok(inspect_dng(container_fixture(be~, root_extra=tags))) catch {
        e => Err(e)
      }
      assert_true(result is Err(Invalid(_)))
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
    assert_true(
      (Ok(inspect_dng(container_fixture(be~, root_extra=fields))) catch {
        e => Err(e)
      })
      is Err(Invalid(_)),
    )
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
