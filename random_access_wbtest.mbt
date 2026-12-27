// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
async test "random access follows the original 64-bit addresses in both byte orders" {
  let high = 4294967296L
  for be in [true, false] {
    for tiled in [true, false] {
      let input = big_tiff_fixture(be~, tiled~)
      let bytes = input.to_array()
      let hi = if be { 3 } else { 4 }
      // Main IFD and arrays at +4 GiB, sensor at +8 GiB. Keep IFD 0,
      // preview, SubIFD list and private data in their original positions.
      bytes[408 + hi] = 1
      bytes[(if tiled { 316 } else { 276 }) + hi] = 1
      bytes[(if tiled { 336 } else { 316 }) + hi] = 1
      bytes[416 + hi] = 2
      bytes[424 + hi] = 2
      let sparse = Bytes::from_array(bytes)
      async fn read(pos : Int64, n : Int32) -> Bytes {
        @async.pause()
        let i = (pos % high).to_int()
        let bank = if i < 176 || i == 400 {
          0L
        } else if i == 488 || i == 496 {
          2L
        } else {
          1L
        }
        assert_eq(pos / high, bank)
        assert_true(i + n <= sparse.length())
        sparse[i:i + n].to_owned()
      }
      let raw = decode_at(2L * high + 500L, read)
      assert_eq(raw.blocks().map(b => b.offset), [
        2L * high + 496L,
        2L * high + 488L,
      ])
      assert_eq(raw.decode_block(0, read(2L * high + 496L, 4)).data[0], 4660.0)
      assert_eq(raw.meta.ifd_offset, -1)
      assert_eq(raw.meta.ifd_offset64, Some(high + 176L))
      assert_eq(raw.to_le_bytes(), decode(input).to_le_bytes())
    }
  }
}

///|
async test "random access recognizes a misplaced root NextIFD before relocating values" {
  for be in [false, true] {
    let overlap = big_tiff_ambiguous_tail(be)
    let conflict = Ok(
      inspect_dng_at(500L, (pos, n) => {
        let i = pos.to_int()
        overlap[i:i + n].to_owned()
      }),
    ) catch {
      e => Err(e)
    }
    assert_true(
      conflict
      is Err(DngError::Invalid("ambiguous NextIFD inside numeric tag value")),
    )
    let input = big_tiff_tail(be, 452)
    let raw = decode_at(500L, (pos, n) => {
      let i = pos.to_int()
      if i == 452 {
        assert_eq(n, 16)
      }
      input[i:i + n].to_owned()
    })
    assert_eq(raw.to_le_bytes(), decode(big_tiff_fixture(be~)).to_le_bytes())
    assert_eq(
      raw.meta.compatibility.issues.filter(i => i.field == "ifd0.next").length(),
      1,
    )
    let outside = big_tiff_tail(be, 464)
    for short in [true, false] {
      let result = Ok(
        inspect_dng_at(500L, (pos, n) => {
          let i = pos.to_int()
          if short && i == 452 {
            b""
          } else if short {
            input[i:i + n].to_owned()
          } else {
            outside[i:i + n].to_owned()
          }
        }),
      ) catch {
        e => Err(e)
      }
      if short {
        assert_true(result is Err(DngError::Invalid("short BigTIFF read")))
      } else {
        assert_true(result is Err(DngError::Unsupported("too many TIFF tags")))
      }
    }
  }
}

///|
async test "random access checks original ranges before requesting any image block" {
  for first in [8, 168, 368, 400, 416, 432, 448, 480, 488, 497] {
    let file = big_tiff_fixture(first~)
    let result = Ok(
      inspect_dng_at(500L, (pos, n) => {
        let i = pos.to_int()
        assert_true(i < 480)
        file[i:i + n].to_owned()
      }),
    ) catch {
      e => Err(e)
    }
    assert_true(result is Err(DngError::Invalid(_)))
  }
  let short = Ok(inspect_dng_at(500L, (_, _) => b"II")) catch { e => Err(e) }
  assert_true(short is Err(DngError::Invalid("short BigTIFF read")))
}

///|
async test "random access retains small IFD positions and compact LONG or SHORT fields" {
  for (link, kind) in [(0, 16), (13, 4), (4, 3), (16, 16)] {
    let data = big_tiff_fixture(link~, kind~)
    let raw = decode_at(500L, (pos, n) => {
      let i = pos.to_int()
      data[i:i + n].to_owned()
    })
    assert_eq(raw.meta.ifd_offset, 176)
    assert_true(raw.meta.ifd_offset64 is None)
    assert_eq(raw.to_le_bytes(), decode(data).to_le_bytes())
  }
}

///|
async test "a missing BigTIFF preview raises the same warning at either entry point" {
  for be in [true, false] {
    let original = big_tiff_fixture(be~)
    let data = original.to_array()
    store_tiff_uint(data, 56, 500, 8, !be)
    let bytes = Bytes::from_array(data)
    let read = decode_at(500L, (pos, n) => {
      let i = pos.to_int()
      bytes[i:i + n].to_owned()
    })
    let expected = decode(original).to_le_bytes()
    for raw in [read, decode(bytes)] {
      assert_eq(raw.to_le_bytes(), expected)
      assert_true(raw.meta.compatibility.issues.any(i => i.field == "image 0"))
    }
  }
}
