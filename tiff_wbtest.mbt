// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// The first directory is a preview. A 6x5 sensor at IFD 192 has two
// strips of unequal length, stored in reverse physical order.
fn container_fixture(
  be~ : Bool = false,
  via_next~ : Bool = false,
  omit~ : Array[Int32] = [],
  root_omit~ : Array[Int32] = [],
  profile~ : Int32 = 65,
  root_extra~ : Map[Int32, (Int32, Array[Int32])] = Map([]),
  extra~ : Map[Int32, (Int32, Array[Int32])] = Map([]),
) -> Bytes {
  let data = Array::make(700, b'\x00')
  fn put(pos : Int32, v : Int32, size : Int32) -> Unit {
    for i in 0..<size {
      let j = if be { size - 1 - i } else { i }
      data[pos + j] = (v >> (8 * i)).to_byte()
    }
  }
  put(0, if be { 0x4d4d } else { 0x4949 }, 2)
  put(2, 42, 2)
  put(4, 8, 4)
  let mut payload = 480
  fn directory(
    offset : Int32,
    tags : Map[Int32, (Int32, Array[Int32])],
    next : Int32,
  ) -> Unit {
    put(offset, tags.length(), 2)
    let mut pos = offset + 2
    for tag, field in tags {
      let (kind, values) = field
      let size = match kind {
        1 | 2 | 7 => 1
        3 => 2
        _ => 4
      }
      let length = values.length() * size
      put(pos, tag, 2)
      put(pos + 2, kind, 2)
      put(
        pos + 4,
        if kind == 5 || kind == 10 || kind == 12 {
          values.length() / 2
        } else {
          values.length()
        },
        4,
      )
      let start = if length > 4 {
        // Put long opcode records after the fixed strip locations.
        if payload + length > 640 {
          payload = payload.max(700)
          for _ in data.length()..<(payload + length) {
            data.push(0)
          }
        }
        put(pos + 8, payload, 4)
        payload += length
        payload - length
      } else {
        pos + 8
      }
      for i, v in values {
        put(start + size * i, v, size)
      }
      pos += 12
    }
    put(pos, next, 4)
  }
  let root = {
    254: (4, [1]),
    262: (3, [2]),
    274: (3, [6]),
    330: (13, [0, if via_next { 0 } else { 192 }]),
    50706: (1, [1, 4, 0, 0]),
    50723: (10, [2, 1, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 1, 1, 1]),
    50730: (10, [-1, 2]),
    50931: (2, [65, 0]),
    50932: (2, [profile, 0]),
  }
  for tag in root_omit {
    root.remove(tag)
  }
  for tag, field in root_extra {
    root[tag] = field
  }
  directory(8, root, if via_next { 192 } else { 0 })
  let raw = {
    256: (4, [6]),
    257: (3, [5]),
    258: (3, [16]),
    262: (3, [32803]),
    273: (4, [664, 640]),
    278: (4, [3]),
    279: (3, [36, 24]),
    33421: (3, [2, 2]),
    33422: (1, [1, 2, 0, 1]),
    50713: (3, [1, 2]),
    50714: (3, [31, 32]),
    50719: (3, [1, 1]),
    50720: (3, [3, 3]),
    50829: (3, [1, 1, 5, 6]),
  }
  for tag in omit {
    raw.remove(tag)
  }
  for tag, field in extra {
    raw[tag] = field
  }
  directory(192, raw, 0)
  Bytes::from_array(data)
}

///|
test "read inline and indirect fields in both byte orders over SubIFD and next IFD links" {
  for be in [false, true] {
    for via_next in [false, true] {
      let p = parse_dng(container_fixture(be~, via_next~))
      let m = p.meta
      assert_eq(m.little_endian, !be)
      assert_eq(m.ifd_offset, 192)
      assert_eq(m.version, "1.4.0.0")
      assert_eq(m.orientation, 6)
      assert_eq(m.bayer, GBRG)
      assert_eq(m.black, [31.0, 32.0, 31.0, 32.0])
      assert_eq(m.white, 65535.0)
      assert_eq(m.rows_per_strip, 3)
      assert_eq(m.strip_count, 2)
      assert_eq(m.tile_width, 0)
      assert_eq(m.tile_height, 0)
      assert_eq(m.tile_count, 0)
      assert_eq(m.active, Rect::{ x: 1, y: 1, width: 5, height: 4, })
      assert_eq(m.crop, Rect::{ x: 2, y: 2, width: 3, height: 3, })
      assert_eq(m.camera.profile1.calibration[0], 2.0)
      assert_eq(m.camera.analog, [1.0, 1.0, 1.0])
      assert_eq(m.camera.baseline_ev, -0.5)
      assert_eq(p.layout.offsets, [664, 640])
      assert_eq(p.layout.counts, [36, 24])
    }
  }
}

///|
test "different calibration signatures select identity" {
  let camera = inspect_dng(container_fixture(profile=66)).camera
  assert_eq(camera.profile1.calibration, [
    1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0,
  ])
}

///|
fn container_error(data : Bytes) -> DngError raise {
  let _ = inspect_dng(data) catch { e => return e }
  fail("expected DNG error")
}

///|
test "a nonnegative signed NewSubfileType can identify an HDRMerge raw IFD" {
  for be in [true, false] {
    let data = container_fixture(be~, extra={ 254: (9, [0]) })
    assert_eq(inspect_dng(data).ifd_offset, 192)
    let invalid = container_fixture(be~, extra={ 254: (9, [-1]) })
    assert_true(container_error(invalid) is Invalid(_))
    let wrong = container_fixture(be~, extra={ 256: (9, [6]) })
    assert_true(container_error(wrong) is Invalid(_))
  }
}

///|
test "compression error names the main CFA image before reading tiles or malformed crop" {
  let data = container_fixture(extra={
    259: (3, [32773]),
    322: (4, [2]),
    50719: (5, [0, 0, 1, 1]),
  })
  guard container_error(data) is Unsupported(msg) else {
    fail("expected unsupported compression")
  }
  assert_true(msg.contains("compression 32773"))
  assert_true(msg.contains("6x5"))
}

///|
test "reject malformed directories, strips, levels and geometry" {
  let data = container_fixture()
  for len in [0, 7, 10, 192, 240, 510, 699] {
    assert_true(container_error(data[:len].to_owned()) is Invalid(_))
  }
  for
    extra in [
      { 330: (4, [8]) },
      { 273: (4, [664]) },
      { 273: (4, [-1, 640]) },
      { 273: (4, [663, 640]) },
      { 279: (3, [36, 23]) },
      { 258: (3, [17]) }, // packed rows do not fit the old byte counts
      { 339: (3, [3]) }, // default floating white is below these black levels
      { 278: (4, [0]) },
      { 322: (4, [2]) },
      { 259: (3, [7]), 279: (4, [0, 24]) },
      { 259: (3, [7]), 279: (4, [0x7fff_ffff, 24]) },
      { 50717: (3, [32]) },
      { 50720: (4, [5, 3]) },
      { 50719: (5, [1, 1]) },
      { 50829: (3, [0, 0, 6, 6]) },
    ] {
    assert_true(container_error(container_fixture(extra~)) is Invalid(_))
  }
}

///|
test "reject unsupported image layouts and excessive dimensions" {
  for
    extra in [
      { 256: (4, [100_001]) },
      { 256: (4, [100_000]), 257: (4, [100_000]) },
      { 258: (3, [7]) },
      { 258: (3, [33]) },
      { 266: (3, [2]) },
      { 339: (3, [2]) },
      { 33421: (3, [100, 100]) },
      { 254: (4, [1]) },
    ] {
    assert_true(container_error(container_fixture(extra~)) is Unsupported(_))
  }
}

///|
test "only optional opcodes can be skipped, even in little-endian files" {
  let list = [0, 0, 0, 1, 0, 0, 0, 99, 1, 3, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0]
  fn fixture() -> Bytes {
    container_fixture(extra={ 51009: (7, list) })
  }
  assert_eq(inspect_dng(fixture()).width, 6)
  list[15] = 0
  assert_true(container_error(fixture()) is Unsupported(_))
  list[15] = 1
  list[19] = 1
  assert_true(container_error(fixture()) is Invalid(_))
}

///|
test "an in-file strip must not cover the preview or sensor directory" {
  for pos in [8, 100, 176, 192, 224] {
    let data = container_fixture(extra={ 273: (4, [pos, 640]) })
    assert_true(container_error(data) is Invalid(_))
  }
}

///|
test "sub-tile dimensions, planar tags and non-square pixel spacing" {
  for
    extra in [
      { 50974: (3, [0, 1]) },
      { 50974: (4, [3, 7]) },
      { 50974: (3, [4, 2]) },
      { 284: (3, [3]) },
    ] {
    assert_true(container_error(container_fixture(extra~)) is Invalid(_))
  }
  let grouped = container_fixture(extra={ 50974: (4, [2, 2]) })
  assert_eq(inspect_dng(grouped).sub_tile_cols, 2)
  let old = container_fixture(root_extra={ 50707: (1, [1, 1, 0, 0]) }, extra={
    50974: (4, [2, 2]),
  })
  assert_true(container_error(old) is Invalid(_))
  let scaled = inspect_dng(
    container_fixture(extra={ 50718: (5, [2, 1, 1, 1]) }),
  )
  assert_eq(scaled.display_size(), Some((3, 6)))
  assert_true(
    container_error(container_fixture(extra={ 50718: (5, [0, 1, 1, 1]) }))
    is Invalid(_),
  )
  assert_true(
    container_error(container_fixture(extra={ 50780: (5, [100000, 1]) }))
    is Unsupported(_),
  )
  let standard = container_fixture(extra={
    50974: (3, [1, 1]),
    50975: (4, [1]),
    52547: (3, [1]),
    50718: (5, [1, 1, 2, 2]),
  })
  assert_eq(inspect_dng(standard).width, 6)
}

///|
test "interleave counts must fit the axis and the DNG backward version" {
  for
    extra in [
      { 50975: (3, [0]) },
      { 50975: (4, [6]) },
      { 52547: (3, [0]) },
      { 52547: (4, [7]) },
      { 50975: (4, [1, 2]) },
      { 52547: (1, [2]) },
    ] {
    assert_true(container_error(container_fixture(extra~)) is Invalid(_))
  }
  for (tag, minor) in [(50975, 1), (52547, 6)] {
    let data = container_fixture(
      root_extra={ 50706: (1, [1, 7, 1, 0]), 50707: (1, [1, minor, 0, 0]) },
      extra=Map([(tag, (3, [2]))]),
    )
    assert_true(container_error(data) is Invalid(_))
  }
}

///|
test "profile BaselineExposureOffset adds to the camera exposure in stops" {
  // The fixture has BaselineExposure = -0.5 EV. Support both rational types
  // since negative offsets need a signed numerator.
  for (kind, v) in [(5, 1), (10, -1)] {
    let data = container_fixture(root_extra={ 51109: (kind, [v, 4]) })
    assert_eq(inspect_dng(data).camera.baseline_ev, -0.5 + v.to_double() / 4.0)
  }
}

///|
test "a numeric count that extends over a real NextIFD must not hide the sensor" {
  for be in [false, true] {
    let data = container_fixture(be~, via_next=true, root_extra={
      65000: (4, [0, 0]),
    })
    let (root, _, _) = raw_ifds(data)
    let at = root.entries[65000]
    let bytes = data.to_array()
    store_tiff_uint(bytes, at + 8, 184, 4, !be)
    assert_eq(decode(Bytes::from_array(bytes)).meta.ifd_offset, 192)
    store_tiff_uint(bytes, at + 4, 3, 4, !be)
    assert_true(
      container_error(Bytes::from_array(bytes))
      is Invalid("ambiguous NextIFD inside numeric tag value"),
    )
  }
}

///|
test "a large directory count is not proof of a bad link unless the entries cannot fit" {
  for be in [false, true] {
    for strip in [false, true] {
      let extra = { 65000: (4, [0, 0]) }
      if strip {
        extra[273] = (4, [620])
        extra[279] = (4, [8])
      }
      let original = container_fixture(be~, root_extra=extra)
      let (root, _, _) = raw_ifds(original)
      let (_, _, start) = root.field(65000, [4])
      let data = original.to_array()
      store_tiff_uint(data, root.end - 4, start, 4, !be)
      store_tiff_uint(data, start, 4097, 2, !be)
      let full = Bytes::from_array(data) + Bytes::make(50000, 0)
      if strip {
        assert_eq(decode(full).to_le_bytes(), decode(original).to_le_bytes())
      } else {
        assert_true(
          container_error(full)
          is Invalid("ambiguous NextIFD inside numeric tag value"),
        )
      }
      store_tiff_uint(data, start, 0, 2, !be)
      store_tiff_uint(data, start + 2, 192, 4, !be)
      assert_true(
        container_error(Bytes::from_array(data))
        is Invalid("ambiguous NextIFD inside numeric tag value"),
      )
    }
  }
}

///|
test "a root NextIFD inside a matrix is not an image, and SubIFDs still count" {
  for be in [false, true] {
    let original = container_fixture(be~)
    let (root, _, _) = raw_ifds(original)
    let (_, _, matrix) = root.field(50723, [10])
    let data = original.to_array()
    // Point into an identity-matrix zero, leaving every sample and tag intact.
    store_tiff_uint(data, root.end - 4, matrix + 8, 4, !be)
    let recovered = decode(Bytes::from_array(data))
    assert_eq(recovered.to_le_bytes(), decode(original).to_le_bytes())
    assert_eq(recovered.meta.ifd_offset, 192)
    // Editors may append a replacement IFD0 after the original values.
    store_tiff_uint(data, 4, data.length(), 4, !be)
    let moved = Bytes::from_array(data)
    let edited = moved + moved[8:root.end].to_owned()
    assert_eq(decode(edited).to_le_bytes(), recovered.to_le_bytes())
    assert_eq(
      recovered.meta.compatibility.issues
      .filter(i => i.field == "ifd0.next")
      .length(),
      1,
    )
    // A broken NextIFD cannot justify using a preview as the main image.
    let preview = container_fixture(be~, via_next=true).to_array()
    store_tiff_uint(preview, root.end - 4, matrix + 8, 4, !be)
    assert_true(container_error(Bytes::from_array(preview)) is Unsupported(_))
  }
}

///|
test "undefined exposure components default to zero independently" {
  for be in [false, true] {
    for kind in [5, 10] {
      for num in [0, 1] {
        for tag in [50730, 51109] {
          let fields = { 50730: (10, [-1, 2]), 51109: (10, [-1, 4]) }
          fields[tag] = (kind, [num, 0])
          let m = inspect_dng(container_fixture(be~, root_extra=fields))
          assert_eq(
            m.camera.baseline_ev,
            if tag == 50730 {
              -0.25
            } else {
              -0.5
            },
          )
          let name = if tag == 50730 {
            "BaselineExposure"
          } else {
            "BaselineExposureOffset"
          }
          assert_eq(
            m.compatibility.issues.filter(i => i.field == name).length(),
            1,
          )
        }
      }
      let zero = inspect_dng(
        container_fixture(be~, root_extra={ 50730: (kind, [0, 1]) }),
      )
      assert_false(
        zero.compatibility.issues.any(i => i.field == "BaselineExposure"),
      )
    }
  }
}

///|
test "undefined crop origins default to zero per axis" {
  for num in [0, 1] {
    for origin in [[num, 0, 1, 1], [1, 1, num, 0]] {
      let m = inspect_dng(container_fixture(extra={ 50719: (5, origin) }))
      assert_eq(m.crop.x, if origin[1] == 0 { 1 } else { 2 })
      assert_eq(m.crop.y, if origin[3] == 0 { 1 } else { 2 })
      assert_true(
        m.compatibility.issues.any(i => i.field == "DefaultCropOrigin"),
      )
    }
  }
  let m = inspect_dng(container_fixture(extra={ 50719: (5, [0, 0, 0, 0]) }))
  assert_eq(m.crop, Rect::{ x: 1, y: 1, width: 3, height: 3, })
  assert_false(m.compatibility.issues.any(i => i.field == "DefaultCropOrigin"))
  // A full-size crop no longer fits at a nonzero origin.
  assert_true(
    container_error(container_fixture(extra={ 50720: (5, [0, 0, 0, 0]) }))
    is Invalid(_),
  )
}

///|
test "only DNG versions before 1.1 use the legacy lossless JPEG convention" {
  for minor in [0, 1, 4] {
    let p = parse_dng(
      container_fixture(omit=[50829], root_extra={
        50706: (1, [1, minor, 0, 0]),
        50707: (1, [1, 0, 0, 0]),
      }),
    )
    assert_eq(p.legacy, minor == 0)
  }
}

///|
// Four noncontiguous 3x3 tiles covering a 5x5 raster. Each row stores
// three 10-bit samples and two padding bits.
fn tile_fixture(
  be~ : Bool = false,
  extra~ : Map[Int32, (Int32, Array[Int32])] = Map([]),
) -> Bytes {
  let fields = {
    256: (4, [5]),
    258: (3, [10]),
    322: (4, [3]),
    323: (3, [3]),
    324: (4, [672, 640, 688, 656]),
    325: (3, [12, 12, 12, 12]),
    50829: (3, [1, 1, 5, 5]),
  }
  for tag, field in extra {
    fields[tag] = field
  }
  container_fixture(be~, omit=[273, 278, 279], extra=fields)
}

///|
test "reject incomplete, conflicting, overlapping or unbounded tile layouts" {
  for
    extra in [
      { 273: (4, [640]) },
      { 278: (4, [3]) },
      { 279: (4, [12]) },
      { 322: (4, [0]) },
      { 323: (4, [0]) },
      { 324: (4, [672, 640, 688]) },
      { 324: (4, [672, 640, 689, 656]) },
      { 324: (4, [672, 640, 688, 650]) },
      { 324: (4, [672, 192, 688, 656]) },
      { 324: (4, [672, 640, 0x7fff_ffff, 656]) },
      { 325: (4, [12, 12, 12]) },
      { 325: (4, [12, 12, 12, 8]) },
      { 325: (4, [17, 12, 12, 12]) }, // trailer overlaps the next tile
    ] {
    assert_true(container_error(tile_fixture(extra~)) is Invalid(_))
  }
  for
    extra in [
      { 322: (4, [0x7fff_ffff]) },
      { 322: (4, [65536]), 323: (4, [65536]) },
      { 256: (4, [10000]), 257: (4, [10000]) },
    ] {
    assert_true(container_error(tile_fixture(extra~)) is Unsupported(_))
  }
  let partial = container_fixture(omit=[273, 278, 279], extra={ 322: (4, [3]) })
  assert_true(container_error(partial) is Invalid(_))
}

///|
test "check compressed headers before allocating a large sensor" {
  let data = container_fixture(extra={
    256: (4, [10000]),
    257: (4, [10000]),
    259: (3, [7]),
    273: (4, [664]),
    278: (4, [10000]),
    279: (4, [4]),
  })
  let result = Ok(parse_dng(data)) catch { e => Err(e) }
  assert_true(result is Err(Invalid("missing JPEG SOI or EOI")))
}

///|
test "image area, stored samples and padded tile limits are independent" {
  for (w, h) in [(11648, 8736), (14204, 10652), (16000, 16000)] {
    let file = container_fixture(omit=[50713, 50714], extra={
      256: (4, [w]),
      257: (4, [h]),
      258: (3, [32, 32]),
      273: (4, [664]),
      277: (3, [2]),
      278: (4, [h]),
      279: (4, [36]),
    })
    // A two-channel 16000-square frame fits exactly. The 36-byte strip
    // cannot contain it and must fail before any sensor buffer exists.
    assert_true(
      container_error(file) is Invalid("invalid byte count for strip 0"),
    )
  }
  assert_true(
    container_error(
      container_fixture(extra={ 256: (4, [16001]), 257: (4, [16000]) }),
    )
    is Unsupported("raw image too large: 16001x16000"),
  )
  for planar in [1, 2] {
    let file = linear_fixture(extra={
      256: (4, [16000]),
      257: (4, [10667]),
      284: (3, [planar]),
    })
    assert_true(container_error(file) is Unsupported("too many stored samples"))
  }
  let tile = container_fixture(omit=[273, 278, 279, 50713, 50714], extra={
    258: (3, [16, 16, 16]),
    277: (3, [3]),
    322: (4, [16000]),
    323: (4, [16000]),
    324: (4, [664]),
    325: (4, [36]),
  })
  assert_true(
    container_error(tile) is Unsupported("too many samples in padded tile"),
  )
}

///|
test "undefined crop dimensions default independently to the active extent" {
  for be in [false, true] {
    for num in [0, 1] {
      let full = inspect_dng(
        container_fixture(be~, omit=[50829], extra={
          50719: (5, [0, 1, 0, 1]),
          50720: (5, [num, 0, num, 0]),
        }),
      )
      assert_eq(full.crop, full.active)
      assert_eq(
        full.compatibility.issues
        .filter(i => i.field == "DefaultCropSize")
        .length(),
        1,
      )
      let width = inspect_dng(
        container_fixture(be~, extra={
          50719: (3, [0, 1]),
          50720: (5, [num, 0, 2, 1]),
        }),
      )
      assert_eq(width.crop, Rect::{ x: 1, y: 2, width: 5, height: 2, })
      let height = inspect_dng(
        container_fixture(be~, extra={
          50719: (3, [1, 0]),
          50720: (5, [3, 1, num, 0]),
        }),
      )
      assert_eq(height.crop, Rect::{ x: 2, y: 1, width: 3, height: 4, })
    }
    for size in [[0, 1, 0, 1], [0, 0, 0, 1], [1, 1, 5, 1]] {
      assert_true(
        container_error(
          container_fixture(be~, extra={ 50719: (3, [0, 0]), 50720: (5, size) }),
        )
        is Invalid(_),
      )
    }
  }
}

///|
test "only a completely zero ActiveArea stands for the full raster" {
  for be in [false, true] {
    let m = inspect_dng(
      container_fixture(be~, extra={
        50829: (4, [0, 0, 0, 0]),
        50719: (5, [0, 0, 0, 0]),
        50720: (5, [0, 0, 0, 0]),
      }),
    )
    assert_eq(m.active, Rect::{ x: 0, y: 0, width: 6, height: 5, })
    assert_eq(m.crop, m.active)
    assert_true(m.compatibility.issues.any(i => i.field == "ActiveArea"))
    for
      area in [
        [0, 0, 0, 6],
        [0, 0, 5, 0],
        [2, 2, 2, 2],
        [0, 2, 5, 1],
        [0, 0, 6, 6],
      ] {
      assert_true(
        container_error(container_fixture(be~, extra={ 50829: (4, area) }))
        is Invalid(_),
      )
    }
  }
}

///|
test "undefined black corrections, user crop edges and matrix elements take numeric zero" {
  for num in [0, 1] {
    let m = inspect_dng(
      container_fixture(extra={
        50714: (5, [num, 0, 32, 1]),
        50716: (10, [0, 0, -1, 2, num, 0, 1, 2]),
      }),
    )
    assert_eq(m.black, [0.0, 32.0, 0.0, 32.0])
    assert_eq(m.black_delta_v, [0.0, -0.5, 0.0, 0.5])
    assert_eq(
      m.compatibility.issues.filter(i => i.field == "BlackLevelDeltaV").length(),
      1,
    )
    let crop = inspect_dng(
      container_fixture(extra={ 51125: (5, [num, 0, 1, 4, 1, 1, 1, 1]) }),
    )
    assert_eq(crop.default_user_crop, [0.0, 0.25, 1.0, 1.0])
    assert_true(
      crop.compatibility.issues.any(i => i.field == "DefaultUserCrop"),
    )
    let c = inspect_dng(
      container_fixture(root_extra={
        50723: (10, [2, 1, num, 0, 0, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 1, 1, 1]),
      }),
    )
    assert_eq(c.camera.profile1.calibration[0], 2.0)
    assert_eq(c.camera.profile1.calibration[1], 0.0)
    assert_true(
      c.compatibility.issues.any(i => i.field == "CameraCalibration1"),
    )
  }
}

///|
test "unknown white point and empty neutral use the no-tag white balance" {
  for num in [0, 1] {
    let xy = inspect_dng(
      container_fixture(root_extra={ 50729: (5, [num, 0, 1, 3]) }),
    )
    assert_true(xy.camera.white_xy.is_empty())
    assert_true(xy.compatibility.issues.any(i => i.field == "AsShotWhiteXY"))
    let n = inspect_dng(
      container_fixture(root_extra={ 50728: (5, [0, 1, 0, 1, num, 0]) }),
    )
    assert_true(n.camera.neutral.is_empty())
    assert_true(n.compatibility.issues.any(i => i.field == "AsShotNeutral"))
    let partial = inspect_dng(
      container_fixture(root_extra={ 50728: (5, [num, 0, 1, 1, 1, 2]) }),
    )
    assert_eq(partial.camera.neutral, [0.0, 1.0, 0.5])
  }
  for
    extra in [
      { 50718: (5, [0, 0, 1, 1]) },
      { 50780: (5, [1, 0]) },
      { 51125: (5, [0, 1, 0, 1, 1, 0, 1, 1]) },
    ] {
    assert_true(container_error(container_fixture(extra~)) is Invalid(_))
  }
  let bad = decode(
    container_fixture(root_extra={ 50727: (5, [1, 1, 0, 0, 1, 1]) }),
  )
  assert_eq(bad.to_le_bytes(), decode(container_fixture()).to_le_bytes())
  assert_true(bad.meta.compatibility.issues.any(i => i.field == "Camera"))
  assert_true((Ok(bad.develop()) catch { e => Err(e) }) is Err(Invalid(_)))
}

///|
test "an entire undefined matrix cannot stand in for a camera calibration" {
  for tag in [50721, 50723, 50964] {
    let entry : Map[Int32, (Int32, Array[Int32])] = Map([])
    entry[tag] = (10, Array::make(18, 0))
    let bad = decode(container_fixture(root_extra=entry))
    assert_eq(bad.to_le_bytes(), decode(container_fixture()).to_le_bytes())
    assert_true(
      bad.meta.compatibility.issues.any(i => i.field == "CameraProfile"),
    )
    assert_true((Ok(bad.develop()) catch { e => Err(e) }) is Err(Invalid(_)))
  }
}
