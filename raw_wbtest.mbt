// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "strip order, unsigned samples above 32767, partial last strip and raw export" {
  let expected : Array[UInt16] = [
    0, 1, 255, 256, 1023, 1024, 4095, 4096, 16383, 16384, 32767, 32768, 60000, 65534,
    65535, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
  ]
  for be in [true, false] {
    let data = container_fixture(be~).to_array()
    for i, v in expected {
      let addr = if i < 18 { 664 + i * 2 } else { 640 + (i - 18) * 2 }
      let lo = if be { addr + 1 } else { addr }
      let hi = if be { addr } else { addr + 1 }
      data[lo] = v.to_byte()
      data[hi] = (v.to_int() >> 8).to_byte()
    }
    let raw = reassemble(Bytes::from_array(data))
    let exported = raw.to_le_bytes()
    assert_eq(raw.samples.length(), 30)
    assert_eq(raw.sample_at(2, 2), Some(65535))
    assert_true(raw.sample_at(6, 0) is None)
    assert_true(raw.sample_at(0, 5) is None)
    assert_true(raw.sample_at(-1, 0) is None)
    assert_true(raw.sample_at(0, 0, plane=1) is None)
    assert_eq(exported.length(), 60)
    for i, v in expected {
      assert_eq(raw.samples[i], v)
      let actual = exported[2 * i].to_int() + 256 * exported[2 * i + 1].to_int()
      assert_eq(actual, v.to_int())
    }
    raw.samples[0] = 0xabcd
    assert_eq(exported[0], 0)
    assert_eq(exported[1], 0)
    assert_eq(raw.to_le_bytes(linearized=true)[0], 0xcd)
    assert_eq(raw.to_le_bytes(linearized=true)[1], 0xab)
  }
}

///|
test "8 to 15 bit rows start at byte boundaries in either TIFF byte order" {
  // Interpret the same bit string as five samples at each precision.
  let row = b"\xab\xcd\xef\x01\x23\x45\x67\x89\xab\xff"
  let expected = [
    [171, 205, 239, 1, 35],
    [343, 311, 376, 18, 104],
    [687, 222, 960, 291, 277],
    [1374, 891, 1538, 564, 691],
    [2748, 3567, 18, 837, 1656],
    [5497, 6076, 145, 5206, 3859],
    [10995, 7920, 1165, 1383, 8810],
    [21990, 31680, 9320, 22136, 19807],
  ]
  for be in [false, true] {
    for bits in 8..<=15 {
      let stride = (bits * 5 + 7) / 8
      let data = container_fixture(be~, extra={
        256: (4, [5]),
        258: (3, [bits]),
        279: (3, [3 * stride, 2 * stride]),
        50829: (3, [1, 1, 5, 5]),
      }).to_array()
      for y in 0..<5 {
        let start = if y < 3 {
          664 + y * stride
        } else {
          640 + (y - 3) * stride
        }
        for i in 0..<stride {
          data[start + i] = row[i]
        }
      }
      let raw = reassemble(Bytes::from_array(data))
      assert_eq(raw.meta.white, ((1 << bits) - 1).to_double())
      for i in 0..<25 {
        assert_eq(raw.samples[i].to_int(), expected[bits - 8][i % 5])
      }
    }
  }
}

///|
test "out-of-order packed tiles discard padding on both axes" {
  for be in [false, true] {
    let data = tile_fixture(be~).to_array()
    for i, offset in [672, 640, 688, 656] {
      for row in 0..<3 {
        let first = 100 * (i / 2 * 3 + row) + i % 2 * 3
        let v = (first << 22) | ((first + 1) << 12) | ((first + 2) << 2) | 3
        for b in 0..<4 {
          data[offset + 4 * row + b] = (v >> (24 - 8 * b)).to_byte()
        }
      }
    }
    let raw = reassemble(Bytes::from_array(data))
    assert_eq(raw.meta.strip_count, 0)
    assert_eq(raw.meta.rows_per_strip, 0)
    assert_eq(raw.meta.tile_width, 3)
    assert_eq(raw.meta.tile_height, 3)
    assert_eq(raw.meta.tile_count, 4)
    assert_eq(raw.samples.length(), 25)
    for i in 0..<25 {
      assert_eq(raw.samples[i].to_int(), i / 5 * 100 + i % 5)
    }
  }
}

///|
test "strip trailers never change the packed row stride" {
  fn fixture(count : Int32) -> Bytes {
    container_fixture(omit=[278], extra={
      258: (3, [12]),
      273: (4, [640]),
      279: (4, [count]),
    })
  }
  let data = fixture(48).to_array()
  data[684] = 0xff
  data[685] = 0xaa
  let raw = reassemble(Bytes::from_array(data))
  assert_eq(raw.samples.length(), 30)
  assert_eq(raw.samples[29].to_int(), 255)
  assert_true(container_error(fixture(44)) is Invalid(_))
  for n in [50, 54] {
    let padded = reassemble(fixture(n))
    assert_eq(padded.to_le_bytes(), decode(fixture(45)).to_le_bytes())
    assert_true(
      padded.meta.compatibility.issues.any(i => i.field == "StripByteCounts"),
    )
  }
}

///|
test "ignore only the unused suffix of each tile and planar strip" {
  let tiles = tile_fixture(extra={ 325: (3, [13, 15, 12, 14]) })
  let raw = reassemble(tiles)
  assert_eq(raw.to_le_bytes(), decode(tile_fixture()).to_le_bytes())
  assert_eq(
    raw.meta.compatibility.issues
    .filter(i => i.field == "TileByteCounts")
    .length(),
    1,
  )
  let strips = Array::makei(6, i => {
    Bytes::make(if i % 2 == 0 { 18 } else { 12 }, i.to_byte())
  })
  let expected = decode(linear_blocks(strips, 8, 1, extra={ 278: (4, [3]) }))
  let padded = strips.map(strip => strip + b"\x00\xff")
  let actual = reassemble(linear_blocks(padded, 8, 1, extra={ 278: (4, [3]) }))
  assert_eq(actual.to_le_bytes(), expected.to_le_bytes())
  assert_eq(
    actual.meta.compatibility.issues
    .filter(i => i.field == "StripByteCounts")
    .length(),
    1,
  )
}

///|
test "uncompressed fields span strips and keep odd edges in uncropped coordinates" {
  for be in [true, false] {
    let data = container_fixture(
      be~,
      root_extra={ 50706: (1, [1, 7, 1, 0]), 50707: (1, [1, 7, 1, 0]) },
      extra={ 50975: (4, [2]), 52547: (3, [4]) },
    ).to_array()
    for y, row in [0, 2, 4, 1, 3] {
      let pos = if y < 3 { 664 + y * 12 } else { 640 + (y - 3) * 12 }
      for x, col in [0, 4, 1, 5, 2, 3] {
        data[pos + x * 2 + (if be { 1 } else { 0 })] = (row * 6 + col).to_byte()
      }
    }
    let raw = reassemble(Bytes::from_array(data))
    assert_eq(raw.meta.row_interleave_factor, 2)
    assert_eq(raw.meta.column_interleave_factor, 4)
    for i in 0..<30 {
      assert_eq(raw.samples[i].to_int(), i)
    }
  }
}

///|
test "lossless JPEG decodes a short last strip and a padded last tile" {
  // One Huffman code (0) for category 1 followed by a positive delta bit.
  // Predictor 1 gives a diagonal ramp starting at 513 in every block.
  let prefix = b"\xff\xd8\xff\xc4\x00\x14\x00\x01" +
    Bytes::make(15, 0) +
    b"\x01\xff\xc3\x00\x0b\x0a\x00"
  let scan = b"\x00\x06\x01\x01\x11\x00\xff\xda\x00\x08\x01\x01\x00\x01\x00\x00"
  let full = prefix + b"\x03" + scan + b"\x55\x55\x55\x55\x5f\xff\xd9"
  let short = prefix + b"\x02" + scan + b"\x55\x55\x55\xff\xd9"
  for tiled in [false, true] {
    let last = if tiled { full } else { short }
    let offsets = [700, 700 + full.length()]
    let counts = [full.length(), last.length()]
    let extra = { 258: (3, [10]), 259: (3, [7]) }
    if tiled {
      extra[322] = (4, [6])
      extra[323] = (4, [3])
      extra[324] = (4, offsets)
      extra[325] = (4, counts)
    } else {
      extra[273] = (4, offsets)
      extra[278] = (4, [3])
      extra[279] = (4, counts)
    }
    let header = container_fixture(omit=[273, 278, 279], extra~)
    let raw = decode(header + full + last)
    assert_eq(raw.samples.length(), 30)
    for i in 0..<30 {
      assert_eq(raw.samples[i].to_int(), 513 + i % 6 + i / 6 % 3)
    }
    extra[50975] = (3, [3])
    extra[52547] = (4, [2])
    let interleaved = container_fixture(
      omit=[273, 278, 279],
      root_extra={ 50706: (1, [1, 7, 1, 0]), 50707: (1, [1, 7, 1, 0]) },
      extra~,
    )
    let restored = reassemble(interleaved + full + last)
    for y, row in [0, 3, 1, 4, 2] {
      for x, col in [0, 2, 4, 1, 3, 5] {
        assert_eq(restored.samples[row * 6 + col].to_int(), 513 + x + y % 3)
      }
    }
  }
}

///|
test "active-width strip count needs a complete single sensor ending at EOF" {
  let fields = {
    50829: (3, [0, 0, 5, 5]),
    273: (4, [640]),
    278: (4, [5]),
    279: (4, [50]),
  }
  let data = container_fixture(extra=fields)
  let raw = reassemble(data)
  assert_eq(raw.blocks()[0].length, 60)
  assert_eq(raw.samples.length(), 30)
  assert_true(raw.meta.recovered_strip_size)
  let preview = { 273: (4, [692]), 279: (4, [8]) }
  assert_true(
    container_error(container_fixture(extra=fields, root_extra=preview))
    is Invalid(_),
  )
  assert_true(container_error(data[:699].to_owned()) is Invalid(_))
  assert_true(container_error(data + b"\x00") is Invalid(_))
  fields[279] = (4, [52])
  assert_true(container_error(container_fixture(extra=fields)) is Invalid(_))
  fields[279] = (4, [50])
  fields[50829] = (3, [0, 1, 5, 6])
  assert_true(container_error(container_fixture(extra=fields)) is Invalid(_))
}

///|
test "strip or tile bytes of a reduced preview cannot be used as raw samples" {
  for
    root_extra in [
      { 273: (4, [656]), 279: (4, [5]) },
      { 324: (4, [600, 666]), 325: (3, [16, 16]) },
      { 513: (4, [664]), 514: (4, [31]) },
    ] {
    assert_true(container_error(container_fixture(root_extra~)) is Invalid(_))
  }
}

///|
fn reassemble(data : Bytes) -> RawImage raise {
  let worker = decode_header(data)
  let raw = decode_header(data)
  let blocks = raw.blocks()
  for j in 0..<blocks.length() {
    let { index, offset, length, } = blocks[blocks.length() - 1 - j]
    let start = offset.to_int()
    let part = worker.decode_block(index, data[start:start + length].to_owned())
    raw.put_block(index, part)
  }
  let whole = decode(data)
  assert_eq(raw.to_le_bytes(), whole.to_le_bytes())
  assert_eq(raw.sof3_overrange, whole.sof3_overrange)
  raw
}

///|
test "block errors leave the partial raster private and allow a retry" {
  let file = container_fixture()
  let header = decode_header(file)
  let part = header.decode_block(0, Bytes::make(36, 0x11))
  assert_eq(part.data.length(), 18)
  assert_true(header.sample_at(0, 0) is None)
  let invalid = Ok(header.develop()) catch { e => Err(e) }
  assert_true(invalid is Err(InvalidOption(_)))
  for i in [-1, 2] {
    let bad = Ok(header.decode_block(i, b"")) catch { e => Err(e) }
    assert_true(bad is Err(InvalidOption(_)))
    let bad = Ok(header.put_block(i, part)) catch { e => Err(e) }
    assert_true(bad is Err(InvalidOption(_)))
  }
  for n in [35, 37] {
    let bad = Ok(header.decode_block(0, Bytes::make(n, 0))) catch {
      e => Err(e)
    }
    assert_true(bad is Err(Invalid(_)))
  }
  for
    wrong in [
      { ..part, data: U16(make_samples(17)), },
      { ..part, data: U32(FixedArray::make(18, 0)), },
      { ..part, sof3_overrange: 1, },
    ] {
    let bad = Ok(header.put_block(0, wrong)) catch { e => Err(e) }
    assert_true(bad is Err(InvalidOption(_)))
  }
  header.put_block(0, part)
  let other = header.with_profile(0)
  other.put_block(0, part)
  let duplicate = Ok(header.put_block(0, part)) catch { e => Err(e) }
  assert_true(duplicate is Err(InvalidOption(_)))
  assert_eq(header.to_le_bytes(), b"")
  let invalid = Ok(header.sensor_plane()) catch { e => Err(e) }
  assert_true(invalid is Err(InvalidOption(_)))
  header.put_block(1, header.decode_block(1, Bytes::make(24, 0x22)))
  assert_eq(header.to_le_bytes(), Bytes::make(36, 0x11) + Bytes::make(24, 0x22))
  assert_eq(other.data.length(), 0)
  let done = Ok(header.put_block(0, part)) catch { e => Err(e) }
  assert_true(done is Err(InvalidOption(_)))
}

///|
test "sliced JPEG keeps shared tables and the original sector alignment" {
  let tables = b"\xff\xd8" + jpeg_part(0xc4, jpeg_table(b"\x00")) + b"\xff\xd9"
  let jpeg = b"\xff\xd8" +
    jpeg_frame(6, 5) +
    jpeg_scan() +
    b"\x00\x00\x00\x03\xff\xd9"
  // The *file* ends on a sector boundary. The detached slice does not.
  let count = 1024 - 700
  let bytes = jpeg + Bytes::make(count - jpeg.length(), 0xa5)
  let header = container_fixture(omit=[278], extra={
    258: (3, [8]),
    259: (3, [7]),
    273: (4, [700]),
    279: (4, [count]),
    347: (7, tables.to_array().map(b => b.to_int())),
  })
  let raw = reassemble(header + bytes)
  assert_eq(raw.samples[29], 128)
}

///|
test "JPEG XL slice is validated independently and keeps its lookup table" {
  let file = jxl_fixture(jxl_mono, bits=13, extra={
    50712: (3, [0, 65528]),
    50717: (4, [65528]),
  })
  let header = decode_header(file)
  let bad = Ok(header.decode_block(0, Bytes::make(jxl_mono.length(), 0))) catch {
    e => Err(e)
  }
  assert_true(bad is Err(Invalid(_)))
  let raw = reassemble(file)
  assert_eq(raw.to_le_bytes(linearized=true)[:2].to_owned(), b"\xf8\xff")
}
