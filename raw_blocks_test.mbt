// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Two one-pixel LinearRaw RGB strips in reverse file order. Only the
// public API is in scope, as in a worker importing molang163/moondng.
fn rgb_strips(
  bits : Int32,
  format : Int32,
  first : Bytes,
  last : Bytes,
  compression~ : Int32 = 1,
) -> Bytes {
  let header = Array::make(192, b'\x00')
  fn set(at : Int32, value : Int32) -> Unit {
    header[at] = value.to_byte()
    header[at + 1] = (value >> 8).to_byte()
  }
  set(0, 0x4949)
  set(2, 42)
  set(4, 8)
  // Tag, type, count, inline value or offset.
  let tags = [
    (256, 3, 1, 1),
    (257, 3, 1, 2),
    (258, 3, 3, 160),
    (259, 3, 1, compression),
    (262, 3, 1, 34892),
    (273, 4, 2, 172),
    (277, 3, 1, 3),
    (278, 3, 1, 1),
    (279, 4, 2, 180),
    (339, 3, 3, 166),
    (50706, 1, 4, 0x0401),
  ]
  set(8, tags.length())
  for i, tag in tags {
    let p = 10 + 12 * i
    set(p, tag.0)
    set(p + 2, tag.1)
    set(p + 4, tag.2)
    set(p + 8, tag.3)
  }
  for c in 0..<3 {
    set(160 + 2 * c, bits)
    set(166 + 2 * c, format)
  }
  set(172, 192 + last.length())
  set(176, 192)
  set(180, first.length())
  set(184, last.length())
  Bytes::from_array(header) + last + first
}

///|
#cfg(target="js")
fn copy_u16(
  data : @moondng.Samples,
) -> @moondng.Samples raise @moondng.DngError {
  @moondng.Samples::from_le_bytes(data.as_le_bytes().copy())
}

///|
#cfg(not(target="js"))
fn copy_u16(data : @moondng.Samples) -> @moondng.Samples {
  data.copy()
}

///|
test "worker transfer preserves integer, floating and SOF3 blocks in any order" {
  // DC codes 0 and 1 denote categories 8 and 0. +128 at precision
  // eight gives 256 in red, then two zero differences give 128.
  let jpeg = b"\xff\xd8\xff\xc3\x00\x11\x08\x00\x01\x00\x01\x03\x00\x11\x00\x01\x11\x00\x02\x11\x00" +
    b"\xff\xc4\x00\x15\x00\x02" +
    Bytes::make(15, 0) +
    b"\x08\x00" +
    b"\xff\xda\x00\x0c\x03\x00\x00\x01\x00\x02\x00\x01\x00\x00"
  let bright = jpeg + b"\x40\x7f\xff\xd9"
  let flat = jpeg + b"\xff\x00\xff\xd9"
  for
    (file, overrange) in [
      (rgb_strips(16, 1, b"\xff\xff\x00\x80\x01\x02", Bytes::make(6, 0)), 0),
      (
        rgb_strips(
          32,
          1,
          b"\xff\xff\xff\xff\x00\x00\x00\x80\x01\x02\x03\x04",
          Bytes::make(12, 0),
        ),
        0,
      ),
      (rgb_strips(16, 3, b"\x01\x00\x00\x80\x00\xbc", Bytes::make(6, 0)), 0),
      (rgb_strips(8, 1, bright, flat, compression=7), 1),
      (rgb_strips(8, 1, bright, bright, compression=7), 2),
    ] {
    let image = @moondng.decode_header(file)
    let worker = @moondng.decode_header(file)
    let blocks = image.blocks()
    assert_eq(blocks.length(), 2)
    assert_eq(blocks[1].offset, 192L)
    assert_eq(blocks[0].offset, 192L + blocks[1].length.to_int64())
    for i in [1, 0] {
      let { index, offset, length, } = blocks[i]
      assert_eq(index, i)
      let start = offset.to_int()
      let part = worker.decode_block(
        index,
        file[start:start + length].to_owned(),
      )
      // Re-create the tagged array and counter in the receiving package.
      let data : @moondng.SampleData = match part.data {
        U16(a) => U16(copy_u16(a))
        U32(a) => U32(a.copy())
        F32(a) => F32(a.copy())
      }
      assert_eq(image.data.length(), 0)
      assert_true(image.value_at(0, 0) is None)
      image.put_block(index, { data, sof3_overrange: part.sof3_overrange, })
    }
    let serial = @moondng.decode(file)
    assert_eq(image.sof3_overrange, overrange)
    assert_eq(image.sof3_overrange, serial.sof3_overrange)
    assert_eq(image.to_le_bytes(), serial.to_le_bytes())
    assert_eq(image.data.length(), 6)
    assert_eq(worker.data.length(), 0)
    if overrange > 0 {
      assert_eq(image.sample_at(0, 0), Some(256))
    }
  }
}

///|
#cfg(target="js")
test "JS transfer rejects a partial UInt16" {
  let invalid = Ok(@moondng.Samples::from_le_bytes([0, 1, 2])) catch {
    e => Err(e)
  }
  assert_true(invalid is Err(_))
}
