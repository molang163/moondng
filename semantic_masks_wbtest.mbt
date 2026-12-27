// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn semantic_fixture(
  pixels : Bytes,
  bits~ : Int32 = 8,
  format~ : Int32 = 1,
  be~ : Bool = false,
  extra~ : Map[Int32, (Int32, Array[Int32])] = Map([]),
) -> Ifd raise DngError {
  let tags = {
    254: (4, [65540]),
    262: (3, [52527]),
    52526: (2, [83, 107, 121, 0]),
  }
  for k, value in extra {
    tags[k] = value
  }
  let (f, big) = tiff_header(
    numeric_fixture(bits, format, pixels, be~, extra=tags),
  )
  f.directory(192, big)
}

///|
test "MaskSubArea maps centers relative to ActiveArea with zero outside the stored rectangle" {
  let raw = parse_dng(container_fixture())
  let active = Rect::{ x: 11, y: 23, width: 16, height: 12, }
  let raw = { ..raw, meta: { ..raw.meta, active, }, }
  fn crop(area : Array[Int32]) -> Ifd raise DngError {
    semantic_fixture(b"\xff\x00\xff\x00\xff\x00", extra={
      256: (4, [3]),
      257: (4, [2]),
      52536: (4, area),
    })
  }
  let dir = crop([1, 2, 8, 6])
  let masks = semantic_masks([dir], ["Sky"], raw)
  assert_eq(masks.length(), 1)
  let m = masks[0]
  assert_eq(m.name, "Sky")
  assert_eq(m.weight(16.0, 26.0), 1.0)
  assert_eq(m.weight(16.0, 27.0), 0.5)
  assert_eq(m.weight(18.0, 26.0), 0.0)
  assert_eq(m.weight(18.0, 28.0), 1.0)
  assert_eq(m.weight(15.5, 25.5), 0.5625)
  assert_eq(m.weight(14.0, 26.0), 0.0)
  assert_eq(m.weight(24.5, 27.5), 0.0)
  // Invalid MaskSubArea rectangles are ignored per DNG 1.7.1 p. 74.
  for area in [[1, 7, 8, 6], [5, 2, 8, 6], [0, 0, 0, 0]] {
    let m = semantic_masks([crop(area)], ["Sky"], raw)[0]
    assert_eq(m.weight(11.5, 23.5), 1.0)
    assert_eq(m.weight(26.5, 23.5), 1.0)
    assert_eq(m.weight(26.5, 34.5), 0.0)
  }
}

///|
test "8- and 16-bit mask Deflate predictors wrap at sample precision in either byte order" {
  let raw = parse_dng(container_fixture())
  for be in [false, true] {
    for bits in [8, 16] {
      let high = (1 << bits) - 1
      let plain = @buffer.Buffer()
      for _ in 0..<5 {
        for delta in [high, 1, 1, high, high - 1, 4] {
          if bits == 8 {
            plain.write_byte(delta.to_byte())
          } else if be {
            plain.write_uint16_be(delta.to_uint16())
          } else {
            plain.write_uint16_le(delta.to_uint16())
          }
        }
      }
      let dir = semantic_fixture(@zlib.compress(plain.to_bytes()), bits~, be~, extra={
        259: (3, [8]),
        317: (3, [2]),
      })
      let m = semantic_masks([dir], ["Sky"], raw)[0]
      let row = [high, 0, 1, 0, high - 1, 2]
      for i in 0..<30 {
        assert_eq(m.data[i], row[i % 6].to_double())
      }
      assert_eq(m.weight(1.5, 1.5), 0.9)
      let full = { ..m, active: { x: 0, y: 0, width: 6, height: 5, }, }
      assert_eq(full.weight(0.5, 0.5), 1.0)
    }
  }
}

///|
test "Deflate masks predict from two or four samples back" {
  let raw = parse_dng(container_fixture())
  // Each row decodes to 250, 10, 2, 8, 6, 12, wrapping at 256.
  for
    (predictor, deltas) in [
      (34892, b"\xfa\x0a\x08\xfe\x04\x04"),
      (34893, b"\xfa\x0a\x02\x08\x0c\x02"),
    ] {
    let plain = @buffer.Buffer()
    for _ in 0..<5 {
      plain.write_bytesview(deltas[:])
    }
    let dir = semantic_fixture(@zlib.compress(plain.to_bytes()), extra={
      259: (3, [8]),
      317: (3, [predictor]),
    })
    let mask = semantic_masks([dir], ["Sky"], raw)[0]
    let expected = [250.0, 10.0, 2.0, 8.0, 6.0, 12.0]
    for i in 0..<30 {
      assert_eq(mask.data[i], expected[i % 6])
    }
  }
}

///|
test "semantic masks share the one-channel JPEG and JPEG XL decoders" {
  let raw = parse_dng(
    container_fixture(root_extra={ 50706: (1, [1, 7, 0, 0]) }),
  )
  let jpeg = b"\xff\xd8" +
    jpeg_frame(6, 5) +
    jpeg_part(0xc4, jpeg_table(b"\x00")) +
    jpeg_scan() +
    b"\x00\x00\x00\x03\xff\xd9"
  let dct = dct_header(6, 5, channels=b"\x01\x11\x00") +
    dct_scan(b"\x3f", selectors=b"\x01\x00") +
    b"\xff\xd9"
  for (code, stream) in [(7, jpeg), (34892, dct)] {
    let dir = semantic_fixture(stream, extra={ 259: (3, [code]) })
    let m = semantic_masks([dir], ["Sky"], raw)[0]
    for i in 0..<30 {
      assert_eq(m.data[i], 128.0)
    }
  }
  // 8-bit SOF1 is valid in a LinearRaw strip, but DNG p. 18 explicitly
  // restricts semantic masks using Compression 34892 to baseline DCT.
  let extended = dct_header(6, 5, marker=0xc1, channels=b"\x01\x11\x00") +
    dct_scan(b"\x3f", selectors=b"\x01\x00") +
    b"\xff\xd9"
  let mask = semantic_fixture(extended, extra={ 259: (3, [34892]) })
  assert_true(
    (Ok(semantic_masks([mask], ["Sky"], raw)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
  let dir = semantic_fixture(jxl_mono, bits=16, extra={ 259: (3, [52546]) })
  let m = semantic_masks([dir], ["Sky"], raw)[0]
  for i in 0..<30 {
    assert_eq(m.data[i], (17 + 251 * i).to_double())
  }
  let old = parse_dng(container_fixture())
  assert_true(
    (Ok(semantic_masks([dir], ["Sky"], old)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
}

///|
test "invalid matching masks fail decode, and case-mismatched or unused masks stay unread" {
  let raw = parse_dng(container_fixture())
  let bad = semantic_fixture(b"broken", extra={ 259: (3, [7]) })
  let valid = semantic_fixture(Bytes::make(30, 255))
  assert_true(semantic_masks([bad], ["", "sky"], raw).is_empty())
  assert_eq(semantic_masks([valid, valid], ["Sky"], raw).length(), 2)
  for
    dir in [
      bad,
      semantic_fixture(Bytes::make(29, 0)),
      semantic_fixture(Bytes::make(30, 0), extra={ 256: (4, [0]) }),
      semantic_fixture(Bytes::make(30, 0), extra={ 277: (3, [2]) }),
      semantic_fixture(Bytes::make(30, 0), extra={ 317: (3, [2]) }),
      semantic_fixture(Bytes::make(30, 0), extra={ 273: (4, [192]) }),
      semantic_fixture(
        b"\x00\x00\x00\x40" + Bytes::make(116, 0),
        bits=32,
        format=3,
      ),
    ] {
    assert_true(
      (Ok(semantic_masks([dir], ["Sky"], raw)) catch { e => Err(e) })
      is Err(Invalid(_)),
    )
  }
}
