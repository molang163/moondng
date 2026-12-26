// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Exif IFD at 700, interoperability IFD at 742, user IFD at 760.
// The latter contains a byte field and no image tags.
fn exif_fixture(
  note~ : Int32 = 778,
  interop~ : Int32 = 742,
  private_ifd~ : Int32 = 760,
) -> Bytes {
  let buf = @buffer.Buffer()
  buf.write_bytesview(
    container_fixture(be=true, root_extra={
      34665: (4, [700]),
      65000: (13, [private_ifd]),
      34855: (3, [50]),
      50741: (3, [0]),
    }),
  )
  fn field(tag : Int32, ty : Int32, n : Int32, slot : Int32) -> Unit {
    buf.write_uint16_be(tag.to_uint16())
    buf.write_uint16_be(ty.to_uint16())
    buf.write_int_be(n)
    buf.write_int_be(slot)
  }
  buf.write_uint16_be(3)
  field(34855, 3, 1, 800 << 16)
  field(37500, 7, 6, note)
  field(40965, 4, 1, interop)
  buf.write_int_be(0)
  buf.write_uint16_be(1)
  field(1, 2, 4, 0x52393800)
  buf.write_int_be(0)
  buf.write_uint16_be(1)
  field(65001, 1, 3, 0x12345600)
  buf.write_int_be(0)
  buf.write_bytesview(b"maker!")
  buf.to_bytes()
}

///|
test "list and extract Exif, interoperability and explicitly typed private IFD tags" {
  let data = exif_fixture()
  let fields = list_tags(data)
  assert_eq(fields.filter(v => v.directory == "exif").length(), 3)
  assert_eq(tag_bytes(data, "exif", 37500), b"maker!")
  assert_eq(tag_bytes(data, "interop", 1), b"R98\x00")
  assert_eq(tag_bytes(data, "ifd0.65000.0", 65001), b"\x12\x34\x56")
  assert_eq(tag_bytes(data, "ifd0", 34855), b"\x00\x32")
  assert_eq(tag_bytes(data, "raw", 258), b"\x00\x10")
  let missing = Ok(tag_bytes(data, "ifd0", 37500)) catch { e => Err(e) }
  assert_true(missing is Err(DngError::InvalidOption(_)))
  assert_eq(inspect_dng(data).ifd_offset, 192)
}

///|
test "repeated ExifVersion uses the last entry as on ASUS #2915" {
  let a = exif_fixture().to_array()
  for i, at in [702, 714] {
    store_tiff_uint(a, at, 36864, 2, false)
    store_tiff_uint(a, at + 2, 7, 2, false)
    store_tiff_uint(a, at + 4, 4, 4, false)
    store_tiff_uint(a, at + 8, 0x30323330 + i, 4, false)
  }
  let data = Bytes::from_array(a)
  assert_eq(tag_bytes(data, "exif", 36864), b"0231")
  assert_eq(list_tags(data).filter(t => t.tag == 36864).length(), 1)
  let m = decode(data).meta
  assert_true(m.compatibility.issues.any(i => i.field == "exif.36864"))
}

///|
test "Exif does not follow a nonzero trailer but private NextIFD links are checked" {
  let a = exif_fixture().to_array()
  // #2915 puts the Make string immediately after the final Exif entry.
  store_tiff_uint(a, 738, 0x61737573, 4, false)
  let data = Bytes::from_array(a)
  let m = inspect_dng(data)
  assert_true(m.compatibility.issues.any(i => i.field == "exif.next"))
  assert_eq(m.capture.iso, Some(800))
  assert_eq(tag_bytes(data, "interop", 1), b"R98\x00")
  store_tiff_uint(a, 774, 760, 4, false)
  assert_true(container_error(Bytes::from_array(a)) is Invalid(_))
}

///|
test "IFD0 and RAW use the last entry and still validate its value" {
  for be in [false, true] {
    let data = container_fixture(be~, root_extra={ 65001: (3, [3]) }, extra={
      65002: (3, [16]),
    })
    let (root, raw, _) = raw_ifds(data)
    let a = data.to_array()
    store_tiff_uint(a, root.entries[65001], 274, 2, !be)
    store_tiff_uint(a, raw.entries[258] + 8, 8, 2, !be)
    store_tiff_uint(a, raw.entries[65002], 258, 2, !be)
    let m = inspect_dng(Bytes::from_array(a))
    assert_eq((m.orientation, m.bits), (3, 16))
    assert_true(m.compatibility.issues.any(i => i.field == "ifd0.274"))
    assert_true(m.compatibility.issues.any(i => i.field == "raw.258"))
    store_tiff_uint(a, raw.entries[65002] + 2, 7, 2, !be)
    assert_true(container_error(Bytes::from_array(a)) is Invalid(_))
  }
}

///|
test "optional text and shadowed tag values must stay inside the file" {
  for be in [false, true] {
    let data = container_fixture(
      be~,
      root_extra={ 305: (2, [65, 66, 67, 68, 0]), 65001: (2, [65, 0]) },
      extra={ 65002: (7, [1, 2, 3, 4, 5]) },
    )
    let (root, raw, _) = raw_ifds(data)
    for at in [root.entries[305], raw.entries[65002]] {
      let a = data.to_array()
      store_tiff_uint(a, at + 8, data.length() - 2, 4, !be)
      assert_true(container_error(Bytes::from_array(a)) is Invalid(_))
      store_tiff_uint(a, root.entries[65001], 305, 2, !be)
      assert_true(container_error(Bytes::from_array(a)) is Invalid(_))
    }
  }
}

///|
async test "an empty final BigTIFF field wins over a nonempty duplicate in both readers" {
  for be in [false, true] {
    let a = big_tiff_fixture(be~).to_array()
    // Inline five-byte version and two copies of a tag with different counts.
    store_tiff_uint(a, 108, 5, 8, !be)
    store_tiff_uint(a, 124, 65000, 2, !be)
    store_tiff_uint(a, 126, 7, 2, !be)
    store_tiff_uint(a, 128, 12, 8, !be)
    store_tiff_uint(a, 136, 464, 8, !be)
    store_tiff_uint(a, 148, 0, 8, !be)
    let data = Bytes::from_array(a)
    async fn read(pos : Int64, n : Int32) -> Bytes {
      @async.pause()
      data[pos.to_int():pos.to_int() + n].to_owned()
    }
    let meta = inspect_dng_at(500L, read)
    assert_eq(meta.version, "1.4.0.0")
    assert_eq(
      meta.compatibility.issues.filter(i => i.field == "ifd0.65000").length(),
      2,
    )
    assert_eq(
      ToJson::to_json(meta.compatibility),
      ToJson::to_json(inspect_dng(data).compatibility),
    )
    assert_eq(tag_bytes_at(500L, read, "ifd0", 65000), b"")
  }
}

///|
async test "superseded tag payloads cannot double as BigTIFF pixels" {
  for be in [false, true] {
    let a = big_tiff_fixture(be~).to_array()
    store_tiff_uint(a, 124, 65000, 2, !be)
    store_tiff_uint(a, 126, 7, 2, !be)
    store_tiff_uint(a, 128, 12, 8, !be)
    for offset in [464, 488] {
      store_tiff_uint(a, 136, offset, 8, !be)
      let data = Bytes::from_array(a)
      async fn read(pos : Int64, n : Int32) -> Bytes {
        @async.pause()
        data[pos.to_int():pos.to_int() + n].to_owned()
      }
      if offset == 464 {
        let m = inspect_dng_at(500L, read)
        assert_true(m.compatibility.issues.any(i => i.field == "ifd0.65000"))
        assert_eq(inspect_dng(data).width, 2)
      } else {
        let result = Ok(inspect_dng_at(500L, read)) catch { e => Err(e) }
        assert_true(result is Err(DngError::Invalid(_)))
        assert_true(container_error(data) is Invalid(_))
      }
    }
  }
}

///|
test "nested metadata cannot form cycles, escape the input or alias the sensor" {
  for
    data in [
      exif_fixture(note=779),
      exif_fixture(note=640),
      exif_fixture(interop=700),
      exif_fixture(interop=8),
      exif_fixture(private_ifd=192),
      exif_fixture(private_ifd=789),
      exif_fixture(private_ifd=742),
    ] {
    assert_true(container_error(data) is Invalid(_))
  }
}

///|
async test "BigTIFF lists tags without loading the high MakerNote or sensor" {
  let high = 4294967296L
  for be in [true, false] {
    let bytes = big_tiff_fixture(be~).to_array()
    for _ in 500..<565 {
      bytes.push(0)
    }
    fn put(pos : Int32, n : Int32, value : Int32) -> Unit {
      store_tiff_uint(bytes, pos, value, n, !be)
    }
    put(144, 2, 34665)
    put(146, 2, 18)
    put(148, 8, 1)
    put(156, 8, 504)
    bytes[156 + (if be { 3 } else { 4 })] = 1
    put(504, 8, 1)
    put(512, 2, 37500)
    put(514, 2, 7)
    put(516, 8, 13)
    put(524, 8, 552)
    bytes[524 + (if be { 3 } else { 4 })] = 1
    let expected = b"Hello camera!"
    for i in 0..<13 {
      bytes[552 + i] = expected[i]
    }
    let data = Bytes::from_array(bytes)
    let mut payload = 0
    async fn read(pos : Int64, n : Int32) -> Bytes {
      @async.pause()
      let i = (pos % high).to_int()
      assert_true(pos < 480L || pos >= high + 504L)
      if i >= 552 {
        payload += n
      }
      data[i:i + n].to_owned()
    }
    let fields = list_tags_at(high + 565L, read)
    assert_true(
      fields.any(f => f.directory == "exif" && f.tag == 37500 && f.count == 13),
    )
    assert_eq(payload, 0)
    assert_eq(tag_bytes_at(high + 565L, read, "exif", 37500), expected)
    assert_eq(payload, 13)
  }
}

///|
test "inventory a private SubIFD without making it selectable as a preview" {
  let buf = @buffer.Buffer()
  buf.write_bytesview(
    container_fixture(be=true, root_extra={ 330: (13, [700, 192]) }),
  )
  // One private BYTE[3] field, no image and no next directory.
  buf.write_bytesview(
    b"\x00\x01\xfd\xe9\x00\x01\x00\x00\x00\x03abc\x00\x00\x00\x00\x00",
  )
  let data = buf.to_bytes()
  assert_eq(tag_bytes(data, "ifd-0", 65001), b"abc")
  assert_eq(list_tags(data).filter(t => t.directory == "ifd-0").length(), 1)
  assert_eq(inspect_dng(data).auxiliary.length(), 1)
}

///|
test "Exif reachable through the image chain is listed only once, as in Blackmagic 4354" {
  let buf = @buffer.Buffer()
  buf.write_bytesview(
    container_fixture(be=true, root_extra={
      330: (13, [700, 192]),
      34665: (4, [700]),
    }),
  )
  buf.write_bytesview(
    b"\x00\x01\x88\x27\x00\x03\x00\x00\x00\x01\x03\x20\x00\x00\x00\x00\x00\x00",
  )
  let data = buf.to_bytes()
  let iso = list_tags(data).filter(t => t.tag == 34855)
  assert_eq(iso.length(), 1)
  assert_eq(iso[0].directory, "exif")
  assert_eq(inspect_dng(data).capture.iso, Some(800))
}
