// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// A preview followed by a 2x2 CFA via SubIFDs or the next-IFD link.
// The two sensor blocks are physically reversed. Their offsets and
// lengths fit inline as LONG/SHORT, but need separate arrays as LONG8.
fn big_tiff_fixture(
  be~ : Bool = false,
  tiled~ : Bool = false,
  kind~ : Int32 = 16,
  link~ : Int32 = 18,
  first~ : Int32 = 496,
) -> Bytes {
  let data = Array::make(500, b'\x00')
  fn put(at : Int32, v : Int32, size : Int32) -> Unit {
    for i in 0..<size {
      let j = if be { size - 1 - i } else { i }
      data[at + j] = (v.to_uint64() >> (8 * i)).to_byte()
    }
  }
  fn entry(
    at : Int32,
    tag : Int32,
    ty : Int32,
    count : Int32,
    v : Int32,
  ) -> Unit {
    put(at, tag, 2)
    put(at + 2, ty, 2)
    put(at + 4, count, 8)
    let size = match ty {
      1 => 1
      3 => 2
      4 | 13 => 4
      _ => 8
    }
    put(at + 12, v, if size * count > 8 { 8 } else { size })
  }
  put(0, if be { 0x4d4d } else { 0x4949 }, 2)
  put(2, 43, 2)
  put(4, 8, 2)
  put(8, 16, 8)
  put(16, 7, 8)
  entry(24, 254, 4, 1, 1)
  entry(44, 273, 16, 1, 480)
  entry(64, 279, 16, 1, 8)
  if link == 0 {
    entry(84, 330, 18, 1, 0)
    put(164, 176, 8)
  } else if link == 18 || link == 16 {
    entry(84, 330, link, 2, 400)
    put(408, 176, 8)
  } else {
    entry(84, 330, link, 2, 0)
    put(100, 176, 4)
  }
  entry(104, 50706, 1, 4, 1)
  put(117, 4, 1)
  entry(124, 50730, 10, 1, 0)
  put(136, -1, 4)
  put(140, 2, 4)
  entry(144, 65000, 17, 2, 448)
  put(176, if tiled { 10 } else { 9 }, 8)
  entry(184, 256, 4, 1, 2)
  entry(204, 257, 3, 1, 2)
  entry(224, 258, 3, 1, 16)
  entry(244, 262, 3, 1, 32803)
  fn pair(at : Int32, tag : Int32, dest : Int32, a : Int32, b : Int32) -> Unit {
    if kind == 16 {
      entry(at, tag, kind, 2, dest)
      put(dest, a, 8)
      put(dest + 8, b, 8)
    } else {
      entry(at, tag, kind, 2, a)
      let size = if kind == 3 { 2 } else { 4 }
      put(at + 12 + size, b, size)
    }
  }
  if tiled {
    entry(264, 322, 4, 1, 1)
    entry(284, 323, 4, 1, 2)
    pair(304, 324, 416, first, 488)
    pair(324, 325, 432, 4, 4)
  } else {
    pair(264, 273, 416, first, 488)
    entry(284, 278, 4, 1, 1)
    pair(304, 279, 432, 4, 4)
  }
  let cfa = if tiled { 344 } else { 324 }
  entry(cfa, 33421, 3, 2, 2)
  put(cfa + 14, 2, 2)
  entry(cfa + 20, 33422, 1, 4, 0)
  put(cfa + 33, 1, 1)
  put(cfa + 34, 1, 1)
  put(cfa + 35, 2, 1)
  put(496, 0x1234, 2)
  put(498, 0xffff, 2)
  put(488, 0x5678, 2)
  put(490, 0x9abc, 2)
  Bytes::from_array(data)
}

///|
test "BigTIFF follows IFD8 and classic links and decodes both storage orders" {
  for be in [false, true] {
    for tiled in [false, true] {
      for (link, kind) in [(18, 16), (16, 16), (0, 16), (13, 4), (4, 3)] {
        let raw = reassemble(big_tiff_fixture(be~, tiled~, kind~, link~))
        assert_eq(raw.meta.little_endian, !be)
        assert_true(raw.meta.big_tiff)
        assert_eq(raw.meta.ifd_offset, 176)
        assert_eq(raw.meta.version, "1.4.0.0")
        assert_eq(raw.meta.camera.baseline_ev, -0.5)
        assert_eq(raw.meta.tile_count, if tiled { 2 } else { 0 })
        assert_eq(
          raw.to_le_bytes(),
          if tiled {
            b"\x34\x12\x78\x56\xff\xff\xbc\x9a"
          } else {
            b"\x34\x12\xff\xff\x78\x56\xbc\x9a"
          },
        )
      }
    }
  }
}

///|
fn big_tiff_tail(be : Bool, next : Int32) -> Bytes {
  let data = big_tiff_fixture(be~).to_array()
  // Tag 65000 occupies [448,464). Its value is absent in the compact reader.
  store_tiff_uint(data, 164, next, 8, !be)
  store_tiff_uint(data, next, 65535, 8, !be)
  Bytes::from_array(data)
}

///|
fn big_tiff_ambiguous_tail(be : Bool) -> Bytes {
  let data = big_tiff_fixture(be~, link=0).to_array()
  // The second LONG8 of tag 65000 now overlaps the sensor IFD count.
  store_tiff_uint(data, 156, 168, 8, !be)
  Bytes::from_array(data)
}

///|
test "only skip a root NextIFD inside its numeric payload, not after it" {
  for be in [false, true] {
    let input = big_tiff_tail(be, 452)
    assert_true(
      container_error(big_tiff_ambiguous_tail(be))
      is Invalid("ambiguous NextIFD inside numeric tag value"),
    )
    let raw = decode(input)
    assert_eq(raw.to_le_bytes(), decode(big_tiff_fixture(be~)).to_le_bytes())
    assert_eq(
      raw.meta.compatibility.issues.filter(i => i.field == "ifd0.next").length(),
      1,
    )
    assert_true(
      container_error(big_tiff_tail(be, 464))
      is Unsupported("too many TIFF tags"),
    )
  }
}

///|
test "BigTIFF rejects truncation, invalid header constants and high words before narrowing" {
  let data = big_tiff_fixture()
  for len in [8, 15, 24, 171, 184, 371, 499] {
    assert_true(container_error(data[:len].to_owned()) is Invalid(_))
  }
  for i in [4, 6] {
    let bad = data.to_array()
    bad[i] = 1
    assert_true(container_error(Bytes::from_array(bad)) is Invalid(_))
  }
  for be in [false, true] {
    let original = big_tiff_fixture(be~)
    // Keep low words valid for every pointer, count and inline LONG8.
    for pos in [8, 16, 56, 76, 88, 96, 108, 164, 176, 276, 316, 408, 416, 440] {
      let bad = original.to_array()
      bad[pos + (if be { 0 } else { 7 })] = 128
      let error = container_error(Bytes::from_array(bad))
      if pos == 16 || pos == 176 || pos == 88 {
        assert_true(error is Unsupported(_))
      } else {
        assert_true(error is Invalid(_))
      }
    }
  }
}

///|
test "BigTIFF protects header, IFD tails, IFD8, LONG8, SLONG8 and preview data" {
  for first in [8, 168, 368, 400, 416, 432, 448, 480] {
    assert_true(container_error(big_tiff_fixture(first~)) is Invalid(_))
  }
}
