// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "copy a standalone preview verbatim and leave multi-strip JPEG to decoding" {
  let stream = dct_header(8, 8, channels=b"\x01\x11\x00") +
    dct_scan(b"\x3f", selectors=b"\x01\x00") +
    b"\xff\xd9"
  for be in [true, false] {
    let tags = {
      256: (4, [8]),
      257: (4, [8]),
      258: (3, [8]),
      259: (3, [7]),
      262: (3, [1]),
      273: (4, [700]),
      278: (4, [8]),
      279: (4, [stream.length()]),
    }
    fn header() -> Bytes {
      container_fixture(be~, root_omit=[50931, 50932], root_extra=tags)
    }
    let data = header() + stream
    assert_eq(jpeg_preview(data), Some(stream))
    assert_eq(jpeg_preview(data, index=0), Some(stream))
    assert_true(
      (Ok(jpeg_preview(data, index=1)) catch { e => Err(e) })
      is Err(InvalidOption(_)),
    )
    let broken = data[:data.length() - 2].to_owned() + b"\x00\x00"
    assert_true(
      (Ok(jpeg_preview(broken)) catch { e => Err(e) }) is Err(Invalid(_)),
    )
    tags[257] = (4, [16])
    tags[273] = (4, [700, 700 + stream.length()])
    tags[279] = (4, [stream.length(), stream.length()])
    let both = header() + stream + stream
    assert_eq(jpeg_preview(both), None)
    assert_eq(decode_auxiliary(both).data.length(), 128)
  }
}

///|
fn phone_preview_fixture(
  jpeg : Bytes,
  rows~ : Int32 = 8,
  samples~ : Int32 = 3,
  width~ : Int32 = 8,
  range~ : Array[Int32] = [],
  be~ : Bool = false,
) -> Bytes {
  let tags = {
    256: (4, [width]),
    257: (4, [8]),
    258: (3, [8, 8, 8]),
    259: (3, [7]),
    262: (3, [6]),
    273: (4, [700]),
    277: (3, [samples]),
    278: (4, [rows]),
    279: (4, [jpeg.length()]),
  }
  if !range.is_empty() {
    tags[532] = (4, range)
  }
  container_fixture(
    be~,
    root_omit=[50723, 50730, 50931, 50932],
    root_extra=tags,
  ) +
  jpeg
}

///|
test "one full JPEG preview overrides inconsistent phone strip and plane tags" {
  let jpeg = dct_header(8, 8) + dct_scan(b"\x03") + b"\xff\xd9"
  let good = phone_preview_fixture(jpeg)
  let expected = decode_auxiliary(good)
  assert_eq(expected.data.length(), 192)
  for be in [false, true] {
    for
      (data, fields) in [
        (phone_preview_fixture(jpeg, rows=1, be~), ["RowsPerStrip"]),
        (phone_preview_fixture(jpeg, samples=1, be~), ["SamplesPerPixel"]),
        (
          phone_preview_fixture(jpeg, samples=1, range=[1], be~),
          ["SamplesPerPixel", "ReferenceBlackWhite"],
        ),
      ] {
      let meta = inspect_dng(data)
      for field in fields {
        assert_true(meta.compatibility.issues.any(i => i.field == field))
      }
      assert_eq(meta.auxiliary[0].samples_per_pixel, 3)
      assert_eq(jpeg_preview(data), Some(jpeg))
      let layer = decode_auxiliary(data)
      assert_eq(layer.info.samples_per_pixel, 3)
      assert_eq(layer.data.to_le_bytes(), expected.data.to_le_bytes())
      assert_eq(layer.develop().pixels, expected.develop().pixels)
    }
  }
}

///|
test "a lone strip cannot disguise an incomplete or mismatched JPEG preview" {
  let jpeg = dct_header(8, 8) + dct_scan(b"\x03") + b"\xff\xd9"
  let gray = dct_header(8, 8, channels=b"\x01\x11\x00") +
    dct_scan(b"\x3f", selectors=b"\x01\x00") +
    b"\xff\xd9"
  for
    bad in [
      phone_preview_fixture(jpeg, rows=1, width=7),
      phone_preview_fixture(gray, samples=1),
      phone_preview_fixture(jpeg[:jpeg.length() - 2].to_owned(), rows=1),
      phone_preview_fixture(jpeg, range=[1, 1]),
    ] {
    assert_true((Ok(decode_auxiliary(bad)) catch { e => Err(e) }) is Err(_))
    assert_true((Ok(jpeg_preview(bad)) catch { e => Err(e) }) is Err(_))
  }
}

///|
test "only baseline previews may leave the sequential scan end at zero" {
  let head = dct_header(8, 8)
  fn stream(end : Byte) -> Bytes {
    head +
    jpeg_part(
      0xda,
      b"\x03\x01\x00\x02\x00\x03\x00\x00" + Bytes::make(1, end) + b"\x00",
    ) +
    b"\x03\xff\xd9"
  }
  let jpeg = stream(0)
  let image = decode_auxiliary(phone_preview_fixture(jpeg))
  let reference = decode_auxiliary(phone_preview_fixture(stream(63)))
  assert_eq(image.data.to_le_bytes(), reference.data.to_le_bytes())
  assert_true(
    (Ok(decode_dct(jpeg, 0, jpeg.length(), 8, 8)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
  assert_true(
    (Ok(decode_auxiliary(phone_preview_fixture(stream(62)))) catch {
      e => Err(e)
    })
    is Err(Invalid(_)),
  )
}

///|
test "NV21 previews require the packed layout and an exact byte count" {
  let payload = b"\x80\x80\x00\xff\x80\x80\x10\xeb\xc0\x40\x80\x80"
  for be in [false, true] {
    fn header(bits : Array[Int32], count : Int32, kind : Int32) -> Bytes {
      container_fixture(be~, root_omit=[50723, 50730, 50931, 50932], root_extra={
        256: (4, [4]),
        257: (4, [2]),
        258: (3, bits),
        259: (3, [1]),
        262: (3, [6]),
        273: (kind, [700]),
        277: (3, [3]),
        278: (4, [2]),
        279: (kind, [count]),
      })
    }
    for bits in [[4, 2, 0], [12]] {
      let src = header(bits, 24, 4) + payload
      for
        data in [
          src,
          header(bits, 12, 4) + payload + b"x",
          header(bits, 12, 3) + payload,
        ] {
        let image = decode_auxiliary(data)
        assert_eq(image.info.bits, 8)
        assert_eq(image.info.samples_per_pixel, 3)
        // The first 2x2 cell has Cr=192 and Cb=64. The second is neutral.
        assert_eq(
          image.develop(orientation=1).pixels,
          b"\xda\x68\x0f\xda\x68\x0f\x00\x00\x00\xff\xff\xff" +
          b"\xda\x68\x0f\xda\x68\x0f\x10\x10\x10\xeb\xeb\xeb",
        )
      }
      for bad in [src[:src.length() - 1].to_owned(), src + b"x"] {
        assert_true((Ok(decode_auxiliary(bad)) catch { e => Err(e) }) is Err(_))
      }
    }
    let ordinary = header([8, 8, 8], 24, 4) + payload
    assert_true(
      (Ok(decode_auxiliary(ordinary)) catch { e => Err(e) }) is Err(_),
    )
  }
}
