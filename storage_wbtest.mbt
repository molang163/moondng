// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// A 6 x 5 LinearRaw image. The caller supplies entire coded TIFF blocks.
fn linear_blocks(
  blocks : Array[Bytes],
  bits : Int32,
  compression : Int32,
  extra~ : Map[Int32, (Int32, Array[Int32])] = Map([]),
) -> Bytes {
  let offsets = []
  let output = @buffer.Buffer()
  for block in blocks {
    offsets.push(1024 + output.length())
    output.write_bytesview(block)
  }
  let tags = {
    258: (3, [bits, bits, bits]),
    259: (3, [compression]),
    262: (3, [34892]),
    277: (3, [3]),
    284: (3, [2]),
    273: (4, offsets),
    278: (4, [5]),
    279: (4, blocks.map(b => b.length())),
  }
  for k, v in extra {
    tags[k] = v
  }
  let tiff = container_fixture(
    omit=[33421, 33422, 50713, 50714, 50829],
    root_extra={ 50706: (1, [1, 7, 1, 0]), 50707: (1, [1, 7, 1, 0]) },
    extra=tags,
  )
  tiff + Bytes::make(1024 - tiff.length(), 0) + output.to_bytes()
}

///|
test "planar strips reassemble RGB after grouping and global row and column interleaving" {
  // Two strips per channel, height 3 then 2. Storage order within a
  // 2 x 4 group encounters incomplete rectangles on both axes.
  let blocks = []
  for c in 0..<3 {
    for
      sites in [
        [0, 2, 4, 1, 12, 14, 16, 13, 3, 5, 15, 17, 24, 26, 28, 25, 27, 29],
        [6, 8, 10, 7, 18, 20, 22, 19, 9, 11, 21, 23],
      ] {
      blocks.push(Bytes::from_array(sites.map(i => (i + 70 * c).to_byte())))
    }
  }
  let dng = linear_blocks(blocks, 8, 1, extra={
    278: (4, [3]),
    50974: (3, [2, 4]),
    50975: (3, [2]),
    52547: (4, [2]),
  })
  let raw = reassemble(dng)
  assert_eq(raw.meta.strip_count, 6)
  assert_eq(raw.meta.planar_configuration, 2)
  for i in 0..<30 {
    for c in 0..<3 {
      assert_eq(raw.data[3 * i + c], (i + 70 * c).to_double())
    }
  }
}

///|
test "planar DCT strips do not undergo an RGB conversion" {
  let head = dct_header(6, 5, channels=b"\x01\x11\x00")
  let blocks = [b"\x3f", b"\xa1", b"\x9d"].map(entropy => {
    head + dct_scan(entropy, selectors=b"\x01\x00") + b"\xff\xd9"
  })
  let raw = reassemble(linear_blocks(blocks, 8, 34892))
  for i in 0..<30 {
    assert_eq(raw.data[3 * i], 128.0)
    assert_eq(raw.data[3 * i + 1], 129.0)
    assert_eq(raw.data[3 * i + 2], 127.0)
  }
  assert_true(
    container_error(linear_blocks(blocks, 8, 34892, extra={ 284: (3, [1]) }))
    is Invalid(_),
  )
}

///|
test "integer Deflate preserves the per-channel stride for chunky and planar RGB" {
  let chunky = @buffer.Buffer()
  let separate = Array::makei(3, _ => @buffer.Buffer())
  for y in 0..<5 {
    for x in 0..<6 {
      for c in 0..<3 {
        let delta = if x == 0 { y * 6 + 70 * c } else { 1 }
        separate[c].write_int_le(delta)
        chunky.write_int_le(delta)
      }
    }
  }
  for planar in [true, false] {
    let blocks = if planar {
      separate.map(buf => @zlib.compress(buf.to_bytes()))
    } else {
      [@zlib.compress(chunky.to_bytes())]
    }
    let raw = reassemble(
      linear_blocks(blocks, 32, 8, extra={
        284: (3, [if planar { 2 } else { 1 }]),
        317: (3, [2]),
      }),
    )
    for i in 0..<90 {
      assert_eq(raw.data[i], (i / 3 + 70 * (i % 3)).to_double())
    }
  }
}

///|
test "sub-tiles include full edge padding before clipped rows and columns are discarded" {
  let f = tile_fixture(extra={
    258: (3, [8]),
    325: (3, [9, 9, 9, 9]),
    50974: (4, [2, 2]),
  }).to_array()
  for tile, pos in [672, 640, 688, 656] {
    for index, site in [0, 1, 3, 4, 2, 5, 6, 7, 8] {
      let x = tile % 2 * 3 + site % 3
      let y = tile / 2 * 3 + site / 3
      f[pos + index] = if x >= 5 || y >= 5 {
        255
      } else {
        (y * 5 + x).to_byte()
      }
    }
  }
  let raw = reassemble(Bytes::from_array(f))
  for i in 0..<25 {
    assert_eq(raw.data[i], i.to_double())
  }
}

///|
// The 6x5 raster sits in one 8x6 half-float tile. In storage order
// a 4x5 sub-tile is followed by 4x3, 2x5 and 2x3 edge groups.
fn float_tile(grouped : Bool, predictor : Int32, bad : Bool) -> Bytes {
  let positions = if grouped {
    [
      0, 1, 2, 3, 4, 20, 5, 6, 7, 8, 9, 23, 10, 11, 12, 13, 14, 26, 15, 16, 17, 18,
      19, 29, 32, 33, 34, 35, 36, 42,
    ]
  } else {
    Array::makei(30, i => i / 6 * 8 + i % 6)
  }
  let samples = Array::make(48, 0xffff)
  for i, pos in positions {
    samples[pos] = if bad && i == 29 { 0x7c00 } else { 0x3c00 + i }
  }
  let bytes = @buffer.Buffer()
  if predictor == 3 {
    for y in 0..<6 {
      let mut prev = 0
      for shift in [8, 0] {
        for x in 0..<8 {
          let v = samples[y * 8 + x] >> shift
          bytes.write_byte((v - prev).to_byte())
          prev = v
        }
      }
    }
  } else {
    for v in samples {
      bytes.write_uint16_le(v.to_uint16())
    }
  }
  let payload = if predictor == 0 {
    bytes.to_bytes()
  } else {
    @zlib.compress(bytes.to_bytes())
  }
  let tags = {
    258: (3, [16]),
    259: (3, [if predictor == 0 { 1 } else { 8 }]),
    339: (3, [3]),
    322: (4, [8]),
    323: (4, [6]),
    324: (4, [700]),
    325: (4, [payload.length()]),
  }
  if grouped {
    tags[50974] = (4, [4, 5])
  }
  if predictor != 0 {
    tags[317] = (3, [predictor])
  }
  container_fixture(
    omit=[273, 278, 279, 50713, 50714],
    root_extra={ 50706: (1, [1, 4, 0, 0]) },
    extra=tags,
  ) +
  payload
}

///|
fn check_float_tile(grouped : Bool, predictor : Int32) -> Unit raise {
  let raw = reassemble(float_tile(grouped, predictor, false))
  for i in 0..<30 {
    assert_eq(raw.data[i], 1.0 + i.to_double() / 1024.0)
  }
  let invalid = Ok(decode(float_tile(grouped, predictor, true))) catch {
    e => Err(e)
  }
  assert_true(invalid is Err(Invalid("non-finite floating sample")))
}

///|
test "uncompressed tile padding can contain non-finite floats even in sub-tiles" {
  for grouped in [false, true] {
    check_float_tile(grouped, 0)
  }
}

///|
test "Deflate tile padding can contain non-finite floats" {
  for grouped in [false, true] {
    check_float_tile(grouped, 1)
  }
}

///|
test "byte prediction spans padding before validating floating samples" {
  for grouped in [false, true] {
    check_float_tile(grouped, 3)
  }
}
