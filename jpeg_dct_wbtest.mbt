// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DC codes 0 and 10 denote categories 0 and 4. AC 0 ends a block,
// AC 10 is a single nonzero coefficient. The bit strings are hand packed.
fn dct_header(
  w : Int32,
  h : Int32,
  marker~ : Int32 = 0xc0,
  bits~ : Int32 = 8,
  channels~ : Bytes = b"\x01\x11\x00\x02\x11\x00\x03\x11\x00",
  dc~ : Int32 = 4,
  ac~ : Int32 = 1,
  q~ : Bytes = b"\x00" + Bytes::make(64, 1),
) -> Bytes {
  b"\xff\xd8" +
  jpeg_frame(w, h, marker~, bits~, channels~) +
  jpeg_part(0xdb, q) +
  jpeg_part(
    0xc4,
    jpeg_table(Bytes::from_array([0, dc.to_byte()]), counts=b"\x01\x01") +
    jpeg_table(Bytes::from_array([0, ac.to_byte()]), counts=b"\x01\x01", id=16),
  )
}

///|
fn dct_scan(
  data : Bytes,
  selectors~ : Bytes = b"\x01\x00\x02\x00\x03\x00",
) -> Bytes {
  jpeg_part(
    0xda,
    Bytes::make(1, (selectors.length() / 2).to_byte()) +
    selectors +
    b"\x00\x3f\x00",
  ) +
  data
}

///|
fn dct_read(
  data : Bytes,
  w~ : Int32 = 8,
  h~ : Int32 = 8,
) -> Samples raise DngError {
  let jpeg = data + b"\xff\xd9"
  decode_dct(jpeg, 0, jpeg.length(), w, h)
}

///|
test "12-bit CFA SOF1 tiles pack consecutive row pairs and assemble out of order" {
  // A 16-bit DQT with a DC step of 256. DC differences of 8, -8
  // in the first tile and 0, -8 in the second.
  let q = b"\x10\x01\x00" + Bytes::makei(126, i => (i % 2).to_byte())
  let head = dct_header(
    16,
    8,
    marker=0xc1,
    bits=12,
    channels=b"\x01\x11\x00",
    q~,
  )
  let left = head + dct_scan(b"\xa1\x3b", selectors=b"\x01\x00") + b"\xff\xd9"
  let right = head + dct_scan(b"\x27\x7f", selectors=b"\x01\x00") + b"\xff\xd9"
  let tiff = container_fixture(omit=[273, 278, 279, 50829], extra={
    256: (4, [13]),
    257: (4, [11]),
    258: (3, [12]),
    259: (3, [7]),
    322: (4, [8]),
    323: (4, [16]),
    324: (4, [1024 + right.length(), 1024]),
    325: (4, [left.length(), right.length()]),
  })
  let data = tiff + Bytes::make(1024 - tiff.length(), 0) + right + left
  let image = decode_header(data)
  let worker = decode_header(data)
  assert_true(image.meta.first_sof3 is None)
  assert_true(
    image.meta.compatibility.issues.any(i => i.field == "Compression"),
  )
  image.put_block(1, worker.decode_block(1, right))
  image.put_block(0, worker.decode_block(0, left))
  assert_eq(image.to_le_bytes(), decode(data).to_le_bytes())
  for y in 0..<11 {
    for x in 0..<13 {
      let expected = (if x < 8 { 2304 } else { 2048 }) - y % 2 * 256
      assert_eq(image.samples[y * 13 + x].to_int(), expected)
    }
  }
}

///|
test "12-bit SOF1 AC precision and rejection of mismatched CFA geometry and frames" {
  let channels = b"\x01\x11\x00"
  let head = dct_header(16, 8, marker=0xc1, bits=12, channels~, ac=14)
  let scan = dct_scan(b"\x50\x00\x0f", selectors=b"\x01\x00") + b"\xff\xd9"
  let stream = head + scan
  let pixels = decode_dct(
    stream,
    0,
    stream.length(),
    8,
    16,
    planes=1,
    cfa_dct=true,
  )
  // Horizontal AC +8192 in the first 8x8 unit. libjpeg-turbo integer IDCT.
  let even = [3468, 3252, 2853, 2331, 1766, 1243, 844, 628]
  for i in 0..<pixels.length() {
    assert_eq(pixels[i].to_int(), if i % 16 < 8 { even[i % 8] } else { 2048 })
  }
  for
    bad in [
      dct_header(8, 16, marker=0xc1, bits=12, channels~) + scan,
      dct_header(16, 8, marker=0xc2, bits=12, channels~) + scan,
      dct_header(16, 8, marker=0xc1, channels~) + scan,
      dct_header(16, 8, marker=0xc1, bits=12, channels~, ac=15) + scan,
      dct_header(
        16,
        8,
        marker=0xc1,
        bits=12,
        channels~,
        q=b"\x10" + Bytes::make(127, 1),
      ) +
      scan,
      head + dct_scan(b"\x50", selectors=b"\x01\x00") + b"\xff\xd9",
    ] {
    assert_true(
      (Ok(decode_dct(bad, 0, bad.length(), 8, 16, planes=1, cfa_dct=true)) catch {
        e => Err(e)
      })
      is Err(_),
    )
  }
  assert_true(
    (Ok(decode_dct(stream, 0, stream.length(), 16, 8, planes=1)) catch {
      e => Err(e)
    })
    is Err(_),
  )
}

///|
test "sequential JPEG DC prediction, signed differences, RGB and full-range YCbCr" {
  let head = dct_header(8, 8)
  let adobe = jpeg_part(0xee, b"Adobe\x00\x64\x00\x00\x00\x00\x00")
  // Cr = 129, Y and Cb = 128. With transform 0 only the last plane changes.
  let a = dct_read(head + dct_scan(b"\x0a\x1f"))
  let b = dct_read(head + adobe + dct_scan(b"\x0a\x1f"))
  let c = dct_read(head + dct_scan(b"\x9c\x1f"))
  for i in 0..<64 {
    assert_eq([a[i * 3], a[i * 3 + 1], a[i * 3 + 2]], [129, 127, 128])
    assert_eq([b[i * 3], b[i * 3 + 1], b[i * 3 + 2]], [128, 128, 129])
    assert_eq(c[i * 3], 127)
  }
  // Carry +8 to the next block, then repeat with a restart mid-row.
  let wide = dct_header(11, 8)
  let carried = dct_read(wide + dct_scan(b"\xa0\x00\x7f"), w=11)
  let restarted = dct_read(
    wide + jpeg_part(0xdd, b"\x00\x01") + dct_scan(b"\xa0\x1f\xff\xd0\x03"),
    w=11,
  )
  assert_eq(carried[3 * 11 * 8 - 1], 129)
  assert_eq(restarted[3 * 11 * 8 - 1], 128)
  assert_eq(restarted[7 * 3], 129)
}

///|
test "thumbnail uses block means, TIFF color and a partial last block" {
  let head = dct_header(11, 7) + jpeg_part(0xdd, b"\x00\x01")
  // Cr = 129 in the first MCU. A restart resets the predictor before
  // the three unpadded columns of the second MCU.
  let data = head + dct_scan(b"\x0a\x1f\xff\xd0\x03") + b"\xff\xd9"
  let small = jpeg_thumbnail(
    b"abc" + data,
    offset=3,
    length=data.length(),
    width=11,
    height=7,
  )
  assert_eq((small.width, small.height), (2, 1))
  assert_eq(small.pixels, b"\x81\x7f\x80\x80\x80\x80")
  let rgb = jpeg_thumbnail(
    data,
    offset=0,
    length=data.length(),
    width=11,
    height=7,
    ycbcr=false,
  )
  assert_eq(rgb.pixels, b"\x80\x80\x81\x80\x80\x80")
  // A nonzero AC term changes full-size pixels but has no effect on the mean.
  let q = b"\x00\x01\x08" + Bytes::make(62, 1)
  let ac = dct_header(8, 8, q~) + dct_scan(b"\x50\x7f") + b"\xff\xd9"
  let gray = jpeg_thumbnail(ac, offset=0, length=ac.length(), width=8, height=8)
  assert_eq(gray.pixels, b"\x80\x80\x80")
  assert_true(
    (Ok(
      jpeg_thumbnail(
        data,
        offset=0,
        length=data.length() - 2,
        width=11,
        height=7,
      ),
    ) catch {
      e => Err(e)
    })
    is Err(_),
  )
}

///|
test "AC zigzag and quantization, SOF1 Huffman selectors, separate component scans" {
  // Y[0,1] = 8, all other coefficients zero. Round sqrt(2)*cos((2x+1)pi/16).
  let q = b"\x00\x01\x08" + Bytes::make(62, 1)
  let a = dct_read(dct_header(8, 8, q~) + dct_scan(b"\x50\x7f"))
  let extra = jpeg_part(
    0xc4,
    jpeg_table(b"\x00", id=2) +
    jpeg_table(b"\x00\x01", counts=b"\x01\x01", id=0x13),
  )
  let b = dct_read(
    dct_header(8, 8, marker=0xc1, q~) +
    extra +
    dct_scan(b"\x3f", selectors=b"\x03\x00") +
    dct_scan(b"\x57", selectors=b"\x01\x23") +
    dct_scan(b"\x3f", selectors=b"\x02\x00"),
  )
  let expected : Array[UInt16] = [129, 129, 129, 128, 128, 127, 127, 127]
  for i in 0..<(64 * 3) {
    assert_eq(a[i], expected[i / 3 % 8])
    assert_eq(b[i], a[i])
  }
}

///|
test "8-bit SOF1 must use 8-bit quantization tables (T.81 B.2.4.1)" {
  let q = b"\x10" + Bytes::make(128, 1)
  let stream = dct_header(8, 8, marker=0xc1, q~) + dct_scan(b"\x03")
  assert_true((Ok(dct_read(stream)) catch { e => Err(e) }) is Err(Invalid(_)))
}

///|
test "lossy JPEG rejects malformed tables, overflow, illegal scans, padding and markers" {
  let head = dct_header(8, 8)
  let gray = dct_scan(b"\x03")
  let one = dct_scan(b"\x3f", selectors=b"\x01\x00")
  for
    bad in [
      dct_header(8, 8, bits=12) + gray,
      dct_header(8, 8, marker=0xc2) + gray,
      dct_header(8, 8, marker=0xc3) + gray,
      dct_header(7, 8) + gray,
      dct_header(8, 8, channels=b"\x01\x11\x00\x01\x11\x00\x03\x11\x00") + gray,
      dct_header(8, 8, channels=b"\x01\x11\x00\x02\x01\x00\x03\x11\x00") + gray,
      dct_header(8, 8, channels=b"\x01\x44\x00\x02\x11\x00\x03\x11\x00") + gray,
      dct_header(8, 8, q=b"\x00" + Bytes::make(63, 1)) + gray,
      dct_header(8, 8, q=Bytes::make(65, 0)) + gray,
      dct_header(8, 8, q=b"\x10" + Bytes::make(128, 1)) + gray,
      dct_header(8, 8, dc=12) + gray,
      dct_header(8, 8, ac=0x10) + gray,
      dct_header(8, 8, ac=0x0b) + gray,
      dct_header(8, 8, dc=11) + dct_scan(b"\xa0\x00\x3f"), // +1024
      dct_header(8, 8, ac=0xf0) + dct_scan(b"\x55\x7f"), // four ZRL
      head + jpeg_part(0xc4, jpeg_table(b"\x00\x01", counts=b"\x02")) + gray,
      head + one,
      head + one + one,
      head + dct_scan(b"\x03", selectors=b"\x01\x00\x03\x00\x02\x00"),
      head + dct_scan(b"\x03", selectors=b"\x01\x01\x02\x00\x03\x00"),
      head + jpeg_scan() + b"\x03",
      head + dct_scan(b"\x00"),
      head + dct_scan(b"\x03\x00"),
      head + dct_scan(b"\xa0"),
      head + dct_scan(b"\xff\xd0"),
    ] {
    assert_true((Ok(dct_read(bad)) catch { e => Err(e) }) is Err(_))
  }
  let wrong = dct_header(11, 8) +
    jpeg_part(0xdd, b"\x00\x01") +
    dct_scan(b"\xa0\x1f\xff\xd1\x03")
  assert_true(
    (Ok(dct_read(wrong, w=11)) catch { e => Err(e) }) is Err(Invalid(_)),
  )
  // A tiny segment cannot cause an allocation for a 100 Mpixel image.
  let tiny = dct_header(10000, 10000) + gray + b"\xff\xd9"
  assert_true(
    (Ok(DctFrame::open(tiny, 0, tiny.length(), 10000, 10000)) catch {
      e => Err(e)
    })
    is Err(Invalid(_)),
  )
}

///|
// Store the second segment first. A tiled image has a partial right
// and bottom edge. A stripped image has a shorter final strip.
fn dct_fixture(
  tiled~ : Bool = false,
  bits~ : Int32 = 8,
  compression~ : Int32 = 34892,
) -> Bytes {
  let (w, h) = if tiled { (11, 5) } else { (6, 5) }
  let (cols, rows) = if tiled { (8, 8) } else { (w, 3) }
  let first = dct_header(cols, rows) + dct_scan(b"\xa0\x1f") + b"\xff\xd9"
  let second = dct_header(cols, if tiled { rows } else { h - rows }) +
    dct_scan(b"\x9c\x1f") +
    b"\xff\xd9"
  let tags = {
    256: (4, [w]),
    257: (4, [h]),
    258: (3, [bits, bits, bits]),
    259: (3, [compression]),
    262: (3, [34892]),
    277: (3, [3]),
    50713: (3, [1, 1]),
    50714: (3, [0, 0, 0]),
    50719: (3, [0, 0]),
    50720: (3, [w, h]),
  }
  let offsets = (4, [1024 + second.length(), 1024])
  let counts = (4, [first.length(), second.length()])
  if tiled {
    tags[322] = (4, [cols])
    tags[323] = (4, [rows])
    tags[324] = offsets
    tags[325] = counts
  } else {
    tags[273] = offsets
    tags[278] = (4, [rows])
    tags[279] = counts
  }
  let tiff = container_fixture(
    omit=[273, 278, 279, 33421, 33422, 50829],
    extra=tags,
  )
  tiff + Bytes::make(1024 - tiff.length(), 0) + second + first
}

///|
test "Compression 34892 selects LinearRaw over preview, respects TIFF order and tile padding" {
  for tiled in [false, true] {
    let data = dct_fixture(tiled~)
    let m = inspect_dng(data)
    assert_eq(m.compression, 34892)
    assert_eq(m.samples_per_pixel, 3)
    assert_eq(m.tile_count, if tiled { 2 } else { 0 })
    assert_true(m.first_sof3 is None)
    let image = decode(data)
    assert_eq(image.samples.length(), m.width * m.height * 3)
    for y in 0..<m.height {
      for x in 0..<m.width {
        let second = if tiled { x >= 8 } else { y >= 3 }
        for plane in 0..<3 {
          assert_eq(
            image.sample_at(x, y, plane~),
            Some(if second { 127 } else { 129 }),
          )
        }
      }
    }
    let end = data.length() - 1
    assert_true(container_error(data[:end].to_owned()) is Invalid(_))
    let broken = data.to_array()
    broken[1024] = 0
    assert_true(container_error(Bytes::from_array(broken)) is Invalid(_))
  }
  assert_true(container_error(dct_fixture(bits=16)) is Unsupported(_))
  assert_true(container_error(dct_fixture(compression=7)) is Unsupported(_))
  assert_true(
    container_error(container_fixture(extra={ 259: (3, [34892]) }))
    is Unsupported(_),
  )
}

///|
test "camera preview fill and terminal restart do not relax DNG image scans" {
  let interval = jpeg_part(0xdd, b"\x00\x01")
  let head = dct_header(8, 8) + interval
  let wide = dct_header(11, 8) + interval
  let end = b"\xff\xd9"
  // Zero pad bits (#6261, #6728, #6734), a final restart (#7023)
  // and stuffed FF fill before a restart (#7104 and Galaxy 24).
  for
    (width, jpeg) in [
      (8, head + dct_scan(b"\x00") + end),
      (8, head + dct_scan(b"\x03\xff\xd0") + end),
      (11, wide + dct_scan(b"\xa0\x1f\xff\x00\xff\xd0\x03") + end),
    ] {
    let decoded = decode_dct(jpeg, 0, jpeg.length(), width, 8, preview=true)
    assert_eq(decoded[width * 8 * 3 - 1], 128)
    assert_true(
      (Ok(decode_dct(jpeg, 0, jpeg.length(), width, 8)) catch { e => Err(e) })
      is Err(_),
    )
  }
  for
    jpeg in [
      head + dct_scan(b"\x03\xff\xd1") + end,
      head + dct_scan(b"\x03\xff\x00\xff\xd1") + end,
      head + dct_scan(b"\x03\xff\xd0"),
      head + dct_scan(b"\x03\x00") + end,
      head + dct_scan(b"\x01") + end,
    ] {
    assert_true(
      (Ok(decode_dct(jpeg, 0, jpeg.length(), 8, 8, preview=true)) catch {
        e => Err(e)
      })
      is Err(_),
    )
  }
}

///|
test "LinearRaw preserves component order across SOSes and fractional sampling" {
  // Four samples in the first MCU and a fifth camera channel in its own scan.
  let data = dct_header(
      8,
      8,
      marker=0xc1,
      channels=b"\x01\x11\x00\x02\x11\x00\x03\x11\x00\x04\x11\x00\x05\x11\x00",
    ) +
    dct_scan(b"\x02\x87", selectors=b"\x01\x00\x02\x00\x03\x00\x04\x00") +
    dct_scan(b"\x3f", selectors=b"\x05\x00") +
    b"\xff\xd9"
  let five = decode_dct(data, 0, data.length(), 8, 8, planes=5)
  assert_eq(five.length(), 320)
  for i in 0..<320 {
    assert_eq(five[i], if i % 5 == 3 { 129 } else { 128 })
  }
  // Three blocks at full resolution, then two with a step of 8 at x=8.
  let pair = dct_header(
      24,
      8,
      marker=0xc1,
      channels=b"\x01\x31\x00\x02\x21\x00",
      q=b"\x00" + Bytes::make(64, 8),
    ) +
    dct_scan(b"\x00\xa1", selectors=b"\x01\x00\x02\x00") +
    b"\xff\xd9"
  let two = decode_dct(pair, 0, pair.length(), 24, 8, planes=2)
  assert_eq([two[21], two[23], two[25], two[27]], [128, 129, 135, 136])
  assert_eq(two[382], 128)
  assert_eq(two[383], 136)
  let aligned = decode_dct(
    pair,
    0,
    pair.length(),
    24,
    8,
    planes=2,
    cosited=true,
  )
  assert_eq([aligned[21], aligned[23], aligned[25]], [128, 131, 136])
}

///|
test "DNL defines or revises LinearRaw height only at the end of scan one" {
  let lines = jpeg_part(0xdc, b"\x00\x08")
  let gray = dct_scan(b"\x03")
  for h in [0, 7, 8] {
    let body = dct_header(8, h) + gray + lines
    assert_eq(dct_read(body)[191], 128)
    let stream = body + b"\xff\xd9"
    assert_true(
      (Ok(decode_dct(stream, 0, stream.length(), 8, 8, preview=true)) catch {
        e => Err(e)
      })
      is Err(_),
    )
  }
  let one = dct_scan(b"\x3f", selectors=b"\x01\x00")
  let two = dct_scan(b"\x0f", selectors=b"\x02\x00\x03\x00")
  assert_eq(dct_read(dct_header(8, 0) + one + lines + two)[191], 128)
  for
    bad in [
      dct_header(8, 0) + gray,
      dct_header(8, 8) + one + two + lines,
      dct_header(8, 8) + gray + lines + lines,
      dct_header(8, 0) + gray + jpeg_part(0xdc, b"\x08"),
      dct_header(8, 8) + gray + jpeg_part(0xdc, b"\x00\x09"),
      dct_header(8, 0) + gray + jpeg_part(0xdc, b"\x00\x00"),
    ] {
    assert_true((Ok(dct_read(bad)) catch { e => Err(e) }) is Err(Invalid(_)))
  }
}

///|
test "both IDCT passes round exactly as the expanded fixed point matrix" {
  for scale in [2048.0, 4096.0, 131072.0, 262144.0] {
    for k in [-249000000, -16385, -2, -1, 0, 1, 2, 16384, 249000000] {
      for delta in [-1.0, 0.0, 1.0] {
        let x = (k.to_double() + 0.5) * scale + delta
        assert_eq(
          idct_descale(x + 0.25, 1.0 / scale),
          (x / scale + 0.5).floor(),
        )
      }
    }
  }
  // Top four rows of the 13-bit transform. Rows 7..4 are their
  // reflections with odd frequencies negated.
  let matrix = [
    [8192, 11363, 10703, 9633, 8192, 6437, 4433, 2260],
    [8192, 9633, 4433, -2259, -8192, -11362, -10704, -6436],
    [8192, 6437, -4433, -11362, -8192, 2261, 10704, 9633],
    [8192, 2260, -10703, -6436, 8192, 9633, -4433, -11363],
  ]
  let block = FixedArray::make(64, 0.0)
  let tmp = FixedArray::make(64, 0.0)
  for wide in [false, true] {
    let (limit, q, first_scale, final_scale) = if wide {
      (16384, 65535, 4096.0, 131072.0)
    } else {
      (32768, 255, 2048.0, 262144.0)
    }
    for variant in 0..<14 {
      for i in 0..<64 {
        let k = i / 8
        let sign = if matrix[i % 4][k] < 0 { -1 } else { 1 }
        let v = match variant {
          0 => if k == 0 { i * 8 - 28 } else { 0 }
          1 => sign * (limit - 1) * q
          2 => -sign * (limit - 1) * q
          3 => -limit * q
          4 => (i * 17749 + 19) % 32768 - 16384
          5 => (i * 16791 + 7) % 2048 - 1024
          _ => if k == variant - 6 { (i % 8 - 4) * 1021 } else { 0 }
        }
        block[i] = v.to_double()
      }
      for last in [false, true] {
        let (input, output) = if last { (tmp, block) } else { (block, tmp) }
        let scale = if last { final_scale } else { first_scale }
        idct_pass(input, output, last, wide~)
        for x in 0..<8 {
          for y in 0..<8 {
            let row = matrix[y.min(7 - y)]
            let mut sum = 0.0
            for k in 0..<8 {
              let c = if y >= 4 && k % 2 == 1 { -row[k] } else { row[k] }
              sum += input[k * 8 + x] * c.to_double()
            }
            assert_eq(output[x * 8 + y], (sum / scale + 0.5).floor())
          }
        }
      }
    }
  }
}

///|
test "low-frequency JPEG blocks match both full IDCT passes with reused scratch" {
  let block = FixedArray::make(64, 0.0)
  let scratch = FixedArray::make(64, 123456.0)
  let tmp = FixedArray::make(64, 0.0)
  let full = FixedArray::make(64, 0.0)
  let low = FixedArray::make(64, 0.0)
  for end in 2..<=6 {
    for seed in 0..<64 {
      block.fill(0.0)
      for k in 0..<end {
        // Include both signs, large quantizers, and exact rounding ties.
        block[jpeg_zigzag[k]] = if seed < 2 {
          (seed * 8 - 4).to_double()
        } else {
          (((seed * 977 + k * 1303) % 2048 - 1024) * 255).to_double()
        }
      }
      idct_pass(block, tmp, false)
      idct_pass(tmp, full, true)
      idct_low_pass(block, scratch, false)
      idct_low_pass(scratch, low, true)
      assert_eq(low, full)
    }
  }
}
