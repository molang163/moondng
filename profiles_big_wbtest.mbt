// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Reuse the 2x2 CFA and relocate IFD 0. Give the extra profile the opposite
// byte order, a non-adjacent IFD and the only reference to the named mask.
fn big_profile_fixture(be~ : Bool = false, sparse~ : Bool = false) -> Bytes {
  let data = (big_tiff_fixture(be~) + Bytes::make(8192 - 500, 0)).to_array()
  fn put(at : Int32, value : Int32, width : Int32) -> Unit {
    store_tiff_uint(data, at, value, width, !be)
  }
  fn entry(
    at : Int32,
    tag : Int32,
    kind : Int32,
    count : Int32,
    value : Int32,
  ) -> Unit {
    put(at, tag, 2)
    put(at + 2, kind, 2)
    put(at + 4, count, 8)
    put(
      at + 12,
      value,
      if count * tiff_type_size(kind, true) > 8 {
        8
      } else {
        tiff_type_size(kind, true)
      },
    )
  }
  fn copy(at : Int32, bytes : Bytes) -> Unit {
    for i, b in bytes {
      data[at + i] = b
    }
  }
  put(8, 512, 8)
  put(512, 9, 8)
  entry(520, 330, 18, 3, 768)
  for i, dir in [176, 1800, 2100] {
    put(768 + 8 * i, dir, 8)
  }
  entry(540, 50706, 1, 4, 1)
  data[553] = 7
  let table = b"mAB " +
    opcode_words([0, 0x03030000, 32, 0, 0, 0, 0]) +
    (b"curv" + opcode_words([0, 0])).repeat(3)
  let icc = icc_fixture(b"RGB ", b"A2B0", table)
  for i, b in icc {
    data[1280 + i] = b.to_byte()
  }
  for i in 0..<2 {
    let matrix = 1520 + i * 80
    entry(560 + i * 40, 50831 + i * 2, 7, icc.length(), 1280)
    entry(580 + i * 40, 50832 + i * 2, 10, 9, matrix)
    for j in 0..<9 {
      put(matrix + 8 * j, if j % 4 == 0 { 1 } else { 0 }, 4)
      put(matrix + 8 * j + 4, i + 1, 4)
    }
  }
  entry(640, 50933, 16, 1, 1024)
  entry(660, 50934, 2, 6, 0)
  copy(672, b"Extra\x00")
  entry(680, 50936, 2, 5, 0)
  copy(692, b"Base\x00")

  fn cr(at : Int32, value : Int32, width : Int32) -> Unit {
    store_tiff_uint(data, 1024 + at, value, width, be)
  }
  cr(0, if be { 0x4949 } else { 0x4d4d }, 2)
  cr(2, 0x4352, 2)
  cr(4, 32, 4)
  cr(32, 2, 2)
  cr(34, 50936, 2)
  cr(36, 2, 2)
  cr(38, 6, 4)
  cr(42, 128, 4)
  copy(1152, b"Extra\x00")
  cr(46, 52543, 2)
  cr(48, 7, 2)
  cr(50, 49, 4)
  cr(54, 160, 4)
  cr(160, 1, 4)
  cr(168, 10, 2)
  copy(1194, b"Sky region\x02")
  copy(1209, b"\xff\x00\x00".repeat(8))

  for i, base in [1800, 2100] {
    put(base, 10, 8)
    entry(base + 8, 254, 4, 1, 65540)
    entry(base + 28, 256, 4, 1, 2)
    entry(base + 48, 257, 4, 1, 2)
    entry(base + 68, 258, 3, 1, 8)
    entry(base + 88, 259, 3, 1, if i == 0 { 7 } else { 1 })
    entry(base + 108, 262, 3, 1, 52527)
    entry(base + 128, 273, 16, 1, if i == 0 { 4096 } else { 3500 })
    entry(base + 148, 279, 16, 1, if i == 0 { 4096 } else { 4 })
    entry(base + 168, 52526, 2, 11, 2400 + 16 * i)
    entry(base + 188, 52536, 4, 4, 2440)
  }
  copy(2400, b"Sky region\x00")
  copy(2416, b"sky region\x00")
  put(2448, 4, 4)
  put(2452, 4, 4)
  // Nonzero padding is legal only at the original sector boundary.
  let jpeg = b"\xff\xd8" +
    jpeg_frame(2, 2) +
    jpeg_part(0xc4, jpeg_table(b"\x00")) +
    jpeg_scan() +
    b"\x0f\xff\xd9"
  copy(4096, jpeg + Bytes::make(4096 - jpeg.length(), 0xa5))
  if sparse {
    // Relative IFD and field offsets above INT32_MAX, CR base at +4 GiB,
    // mask pixels at +8 GiB.
    let high = if be { 3 } else { 4 }
    data[652 + high] = 1
    data[1940 + high] = 2
    for at in [4, 42, 54] {
      data[1024 + at + (if be { 3 } else { 0 })] = 128
    }
  }
  Bytes::from_array(data)
}

///|
test "embedded profile reports a duplicate and uses its last name" {
  for be in [true, false] {
    let a = big_profile_fixture(be~).to_array()
    // The profile directory has the opposite byte order to the BigTIFF.
    store_tiff_uint(a, 1056, 3, 2, be)
    for i in 0..<12 {
      a[1082 + i] = a[1058 + i]
    }
    store_tiff_uint(a, 1062, 2, 4, be)
    a[1066] = b'B'
    a[1067] = b'\x00'
    let info = inspect_dng(Bytes::from_array(a))
    assert_eq(info.selected_profile, 1)
    assert_true(
      info.compatibility.issues.any(i => i.field == "profile-1.50936"),
    )
  }
}

///|
async test "BigTIFF profiles and ICC match full decode and read only referenced masks" {
  for be in [true, false] {
    let original = decode(big_profile_fixture(be~))
    let sparse = big_profile_fixture(be~, sparse=true)
    let mut reads = 0
    async fn read(pos : Int64, len : Int32) -> Bytes {
      @async.pause()
      let at = (pos % 2147483648L).to_int()
      let bank = if at == 1024 {
        2L
      } else if at > 1024 && at < 1280 {
        3L
      } else if at == 4096 {
        reads += 1
        4L
      } else {
        0L
      }
      assert_eq(pos / 2147483648L, bank)
      assert_true(at + len <= 3500 || at >= 4096)
      sparse[at:at + len].to_owned()
    }
    let size = 8589934592L + 8192L
    let info = inspect_dng_at(size, read)
    assert_eq(reads, 0)
    assert_eq(info.info_json(), original.meta.info_json())
    assert_eq(info.selected_profile, 1)
    assert_eq(info.as_shot_icc.unwrap().pre_matrix[0], 1.0)
    assert_eq(info.current_icc.unwrap().pre_matrix[0], 0.5)
    let raw = decode_at(size, read)
    assert_eq(reads, 1)
    assert_eq(raw.to_le_bytes(), original.to_le_bytes())
    assert_eq(raw.masks.length(), 1)
    assert_eq(raw.masks[0].name, "Sky region")
    assert_eq(raw.masks[0].full_width, 4.0)
    assert_eq(raw.masks[0].weight(0.5, 0.5), 128.0 / 255.0)
    assert_eq(raw.masks[0].weight(1.5, 1.5), 0.0)
  }
}

///|
async test "BigTIFF validates profile and mask ranges before copying blocks" {
  let original = big_profile_fixture()
  async fn reject(data : Array[Byte], size : Int64) -> DngError {
    let bytes = Bytes::from_array(data)
    ignore(
      decode_at(size, (pos, n) => {
        assert_true(pos + n.to_int64() <= bytes.length().to_int64())
        let i = pos.to_int()
        bytes[i:i + n].to_owned()
      }),
    ) catch {
      DngError::Invalid(message) => return Invalid(message)
      DngError::Unsupported(message) => return Unsupported(message)
      e => raise e
    }
    fail("unexpected BigTIFF success")
  }
  // Sensor aliases of the CR header, IFD, fields, ICC and both masks.
  for at in [1024, 1056, 1082, 1152, 1184, 1280, 1520, 3500, 4096] {
    let data = original.to_array()
    store_tiff_uint(data, 416, at, 8, true)
    assert_true(
      reject(data, 8192L)
      is Invalid("BigTIFF block overlaps TIFF metadata or a preview"),
    )
  }
  // A named mask cannot use metadata or share the unused mask's block.
  for at in [1023, 1280, 3499, 3500, 3501] {
    let data = original.to_array()
    store_tiff_uint(data, 1940, at, 8, true)
    store_tiff_uint(data, 1960, 4, 8, true)
    let error = reject(data, 8192L)
    assert_true(error is Invalid(msg) && msg.contains("overlap"))
    let full = Ok(decode(Bytes::from_array(data))) catch { e => Err(e) }
    assert_true(full is Err(Invalid(msg)) && msg.contains("overlap"))
  }
  for (at, value) in [(644, 64), (1074, 134217729)] {
    let data = original.to_array()
    store_tiff_uint(data, at, value, 4, at == 644)
    assert_true(reject(data, 1073741824L) is Unsupported(_))
  }
  // IFD 0 has already spent part of the budget on ICC profiles. A 128 MiB
  // v1 gain map in the raw SubIFD must fail before reading its first byte.
  let data = original.to_array()
  store_tiff_uint(data, 176, 10, 8, true)
  store_tiff_uint(data, 364, 52525, 2, true)
  store_tiff_uint(data, 366, 7, 2, true)
  store_tiff_uint(data, 368, 134217728, 8, true)
  store_tiff_uint(data, 376, 8192, 8, true)
  assert_true(
    reject(data, 1073741824L)
    is Unsupported("camera profile tables exceed 128 MiB"),
  )
}

///|
async fn check_profiles_at(data : Array[Byte]) -> RawImage {
  let bytes = Bytes::from_array(data)
  let full = decode(bytes)
  let ranged = decode_at(bytes.length().to_int64(), (pos, n) => {
    let i = pos.to_int()
    bytes[i:i + n].to_owned()
  })
  assert_eq(full.meta.info_json(), ranged.meta.info_json())
  assert_eq(full.to_le_bytes(), ranged.to_le_bytes())
  full
}

///|
async test "a damaged extra profile does not hide the main image" {
  let original = big_profile_fixture()
  let sensor = decode(original).to_le_bytes()
  // Truncated CR header, IFD and field, pointers into the header, chained
  // IFD and out-of-range LONG8 offset.
  for
    (at, value) in [
      (652, 8188),
      (1028, 7167),
      (1078, 7160),
      (1028, 4),
      (1066, 4),
      (1082, 32),
      (656, 1),
    ] {
    let data = original.to_array()
    store_tiff_uint(data, at, value, 4, at == 652 || at == 656)
    let image = check_profiles_at(data)
    assert_eq(image.to_le_bytes(), sensor)
    assert_eq(image.meta.selected_profile, 0)
    assert_eq(image.meta.camera_profiles.length(), 1)
    assert_true(image.masks.is_empty())
    assert_true(
      image.meta.compatibility.issues.any(i => i.field == "ExtraCameraProfiles"),
    )
  }
}

///|
async test "a broken RGB table leaves the named extra profile selectable in both readers" {
  for be in [false, true] {
    let original = big_profile_fixture(be~)
    let data = original.to_array()
    store_tiff_uint(data, 1184, 0, 4, be)
    let image = check_profiles_at(data)
    assert_eq(image.to_le_bytes(), decode(original).to_le_bytes())
    assert_eq(image.meta.camera_profiles.map(p => p.name), ["Base", "Extra"])
    assert_eq(image.meta.selected_profile, 1)
    assert_true(image.chosen().rgb is None)
    assert_eq(
      image.meta.compatibility.issues
      .filter(i => i.field == "profile-1.RGBTables")
      .length(),
      1,
    )
    assert_true(image.masks.is_empty())
  }
}

///|
async test "keep later profiles and their masks after skipping invalid entries" {
  for be in [false, true] {
    let data = big_profile_fixture(be~).to_array()
    // A bad address and a corrupt copy of Extra precede the valid profile.
    store_tiff_uint(data, 644, 4, 8, !be)
    store_tiff_uint(data, 652, 816, 8, !be)
    for i, p in [0, 2650, 1024, 1024] {
      store_tiff_uint(data, 816 + 8 * i, p, 8, !be)
    }
    for i in 0..<220 {
      data[2650 + i] = data[1024 + i]
    }
    // Corrupt the CR header itself. A bad RGB table no longer discards the profile.
    store_tiff_uint(data, 2650 + 2, 0, 2, be)
    let image = check_profiles_at(data)
    assert_eq(image.meta.camera_profiles.map(p => p.name), ["Base", "Extra"])
    assert_eq(image.meta.selected_profile, 1)
    assert_eq(image.masks.length(), 1)
    assert_eq(
      image.meta.compatibility.issues
      .filter(i => i.field == "ExtraCameraProfiles")
      .length(),
      3,
    )
    // Remove both ProfileName tags, leaving other fields intact.
    store_tiff_uint(data, 680, 50942, 2, !be)
    store_tiff_uint(data, 1058, 50942, 2, be)
    let unnamed = check_profiles_at(data)
    assert_eq(unnamed.meta.camera_profiles.map(p => p.name), [
      "Embedded", "Embedded",
    ])
    assert_eq(unnamed.meta.selected_profile, 0)
    for name in ["ProfileName", "profile-1.ProfileName"] {
      assert_eq(
        unnamed.meta.compatibility.issues.filter(i => i.field == name).length(),
        1,
      )
    }
  }
}

///|
async test "profile I/O failures propagate even for an optional directory" {
  let bytes = big_profile_fixture()
  for short in [true, false] {
    let result = Ok(
      inspect_dng_at(8192L, (pos, n) => {
        if pos == 1024L {
          if short {
            return b""
          }
          raise DngError::Invalid("source failed")
        }
        let i = pos.to_int()
        bytes[i:i + n].to_owned()
      }),
    ) catch {
      e => Err(e)
    }
    assert_true(
      result is Err(DngError::Invalid(msg)) &&
      msg == (if short { "short BigTIFF read" } else { "source failed" }),
    )
  }
}

///|
test "the profile table budget counts a raw SubIFD gain map exactly once" {
  let gain = (7, Array::make(96, 0))
  let (file, big) = tiff_header(
    container_fixture(root_extra={ 52525: gain }, extra={ 52525: gain }),
  )
  let root = file.directory(8, big)
  let raw = file.directory(192, big)
  root.check_profile_budget(root, [], 96)
  root.check_profile_budget(raw, [], 192)
  // A compact BigTIFF copy can give both directories the same local offset.
  let compact = { ..raw, offset: root.offset, }
  let result = Ok(root.check_profile_budget(compact, [], 191)) catch {
    e => Err(e)
  }
  assert_true(result is Err(Unsupported(_)))
}
