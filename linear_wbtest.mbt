// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Two interleaved RGB rows in reverse strip order. Different per-plane
// white levels, a horizontal black pattern and a rotated default crop.
fn linear_fixture(
  be~ : Bool = false,
  extra~ : Map[Int32, (Int32, Array[Int32])] = Map([]),
) -> Bytes {
  let tags = {
    256: (4, [3]),
    257: (4, [2]),
    258: (3, [16, 16, 16]),
    262: (3, [34892]),
    277: (3, [3]),
    278: (4, [1]),
    279: (4, [18, 18]),
    339: (3, [1, 1, 1]),
    50714: (3, [0, 1, 2, 4, 5, 6]),
    50717: (3, [104, 205, 406]),
    50719: (3, [1, 0]),
    50720: (3, [2, 2]),
  }
  for k, v in extra {
    tags[k] = v
  }
  let data = container_fixture(be~, omit=[33421, 33422, 50829], extra=tags).to_array()
  for
    i, v in [
      0, 0, 0, 54, 55, 406, 100, 1, 202, 42, 43, 44, 4, 205, 106, 65535, 101, 0,
    ] {
    let pos = (if i < 9 { 664 } else { 640 }) + 2 * (i % 9)
    data[if be { pos + 1 } else { pos }] = v.to_byte()
    data[if be { pos } else { pos + 1 }] = (v >> 8).to_byte()
  }
  Bytes::from_array(data)
}

///|
test "LinearRaw channels, black repeats, white levels, crop and rotation" {
  for be in [false, true] {
    let raw = decode(linear_fixture(be~))
    assert_eq(raw.meta.bayer, NoCFA)
    assert_eq(raw.meta.samples_per_pixel, 3)
    assert_eq(raw.meta.bayer.channel(1, 0), -1)
    assert_eq(raw.meta.white_levels, [104.0, 205.0, 406.0])
    assert_eq(raw.samples.length(), 18)
    assert_eq(raw.samples[15], 65535)
    assert_eq(raw.sample_at(2, 1), Some(65535))
    assert_eq(raw.sample_at(2, 1, plane=1), Some(101))
    assert_eq(raw.sample_at(2, 1, plane=2), Some(0))
    assert_true(raw.sample_at(2, 1, plane=3) is None)
    assert_true(raw.sample_at(2, 1, plane=-1) is None)
    assert_true(raw.sample_at(0x7fff_ffff, 1) is None)
    let bytes = raw.to_le_bytes()
    assert_eq(bytes[30:36].to_owned(), b"\xff\xff\x65\x00\x00\x00")
    let im = raw.develop(stage=Sensor, tone=Linear, bits=16)
    assert_eq(
      im.pixels,
      b"\x00\x00\xff\xff\x40\x00\x80\x00\x40\x00\xff\xff\xff\xff\x80\x00\x00\x00\xff\xff\x00\x00\x80\x00",
    )
    assert_eq(
      raw.develop(stage=Demosaic, tone=Linear, bits=16).pixels,
      im.pixels,
    )
    assert_eq(raw.to_le_bytes(), bytes)
  }
}

///|
test "check reports an unreachable integer WhiteLevel only without linearization" {
  let planes = Array::make(3, Bytes::make(30, 255))
  for
    (white, table, warn) in [
      (255, false, false),
      (256, false, true),
      (65535, true, false),
    ] {
    let tags = { 50717: (4, [255, white, 255]) }
    if table {
      tags[50712] = (3, [0, 65535])
    }
    let file = linear_blocks(planes, 8, 1, extra=tags)
    let (report, _) = check_dng(file)
    assert_eq(report.issues.any(i => i.field == "WhiteLevel"), warn)
    let image = decode(file)
    assert_eq(image.meta.white_levels[1], white.to_double())
    assert_eq(image.samples[1], 255)
  }
}

///|
test "LinearRaw folds a short code table into repeated RGB black levels" {
  let raw = decode(linear_fixture(extra={ 50712: (3, [0, 25, 50]) }))
  let gains = [1.0, 2.0, 4.0]
  let fast = LinearSource::new(raw, gains, true)
  let scalar = LinearSource::new(
    { ..raw, meta: { ..raw.meta, black_delta_h: [0.0, 0.0, 0.0], }, },
    gains,
    true,
  )
  assert_true(fast.cell_levels)
  assert_false(scalar.cell_levels)
  assert_false(raw.cell_levels())
  for y in 0..<2 {
    for x in 0..<3 {
      assert_eq(fast.pixel(x, y).tuple(), scalar.pixel(x, y).tuple())
    }
  }
  let data = SampleData::U32(FixedArray::make(18, 0xffff_ffffU))
  let wide = LinearSource::new({ ..raw, data, }, gains, true)
  assert_false(wide.cell_levels)
  assert_eq(wide.pixel(1, 0).tuple(), scalar.pixel(1, 0).tuple())
  // Bayer preview bins use the same source but read one stored code at a time.
  let bayer = decode(container_fixture(extra={ 50712: (3, [0, 25, 50]) }))
  assert_false(LinearSource::new(bayer, gains, true).cell_levels)
}

///|
test "LinearRaw preserves the sensor codes when applying a short LUT and rejects CFA-only controls" {
  let raw = decode(linear_fixture(extra={ 50712: (3, [0, 25, 50]) }))
  assert_eq(raw.to_le_bytes(linearized=true)[30], 50)
  assert_eq(raw.samples[15], 65535)
  let src = LinearSource::new(raw, [1.0, 2.0, 4.0], true)
  let (r, g, b) = src.pixel(2, 0).tuple()
  assert_true((r - 0.5).abs() < 1.0e-10)
  assert_true((g - 0.24).abs() < 1.0e-10)
  assert_true((b - 0.48).abs() < 1.0e-10)
  assert_true(
    (Ok(raw.linearize()) catch { e => Err(e) }) is Err(InvalidOption(_)),
  )
  for algorithm in [AHD, Malvar] {
    assert_true(
      (Ok(raw.develop(stage=Demosaic, algorithm~)) catch { e => Err(e) })
      is Err(InvalidOption(_)),
    )
  }
  assert_true(
    (Ok(raw.develop(stage=Sensor, highlights=true)) catch { e => Err(e) })
    is Err(InvalidOption(_)),
  )
}

///|
test "LinearRaw rejects mixed depths, incomplete planar strips, short strips and inconsistent per-channel levels" {
  for
    extra in [
      { 258: (3, [16, 16, 12]) },
      { 258: (3, [16]) },
      { 277: (3, [1]) },
      { 284: (3, [2]) },
      { 339: (3, [1, 3, 1]) },
      { 279: (4, [18, 16]) },
      { 50717: (3, [104, 205, 6]) },
      { 50714: (3, [1, 2]) },
      { 50717: (3, [65535]) },
    ] {
    let _ = container_error(linear_fixture(extra~))
  }
}

///|
fn polynomial_payload(
  coeffs : Array[Double],
  region~ : Array[Int32] = [0, 0, 2, 3, 0, 3, 1, 1],
) -> Bytes {
  let buf = @buffer.Buffer()
  for v in region {
    buf.write_int_be(v)
  }
  buf.write_int_be(coeffs.length() - 1)
  for c in coeffs {
    buf.write_double_be(c)
  }
  buf.to_bytes()
}

///|
test "8-bit LinearRaw reuses only identical position-independent colors in sensor order" {
  for partial in [false, true] {
    let curve = polynomial_payload([0.2, 0.7], region=[
      0,
      0,
      2,
      4,
      0,
      3,
      1,
      if partial {
        2
      } else {
        1
      },
    ])
    let file = container_fixture(omit=[33421, 33422], extra={
      256: (4, [5]),
      257: (4, [3]),
      258: (3, [8, 8, 8]),
      262: (3, [34892]),
      273: (4, [640]),
      277: (3, [3]),
      279: (4, [45]),
      50713: (3, [1, 1]),
      50714: (3, [0, 0, 0]),
      50717: (3, [255, 255, 255]),
      50719: (3, [0, 0]),
      50720: (3, [4, 2]),
      50829: (3, [1, 1, 3, 5]),
      51009: (7, one_opcode(8, curve)),
    }).to_array()
    // 0x000000 and 0x006ff1 collide in the 15-bit index. The top row
    // and left column are outside ActiveArea and contain only zeros.
    for y in 0..<2 {
      for x, code in [0, 0, 0x006ff1, 0xff4020] {
        let i = 640 + 3 * ((1 + y) * 5 + 1 + x)
        file[i] = (code >> 16).to_byte()
        file[i + 1] = (code >> 8).to_byte()
        file[i + 2] = code.to_byte()
      }
    }
    let src = decode(Bytes::from_array(file))
    let raw = { ..src, meta: { ..src.meta, camera: color_fixture(), }, }
    let out = raw.scene_color().out
    let frame = raw.render_source(raw.lens.full, out, DevelopSettings::new())
    assert_eq(frame.repeated_colors(out, 4) is None, partial)
    // Widen only the storage declaration to force the ordinary path,
    // keeping white levels, corrections and camera samples unchanged.
    let wide = { ..raw, meta: { ..raw.meta, bits: 16, }, }
    for orientation in 1..<=8 {
      for tone in [Natural, Linear] {
        let image = raw.develop(orientation~, tone~)
        assert_eq(image.pixels, wide.develop(orientation~, tone~).pixels)
      }
    }
  }
}

///|
test "MapPolynomial uses active coordinates and normalized values before white balance" {
  let payload = polynomial_payload([0.125, 0.0, 0.5], region=[
    0, 1, 2, 3, 0, 2, 1, 2,
  ])
  for optional in [true, false] {
    let code = one_opcode(8, payload, optional~)
    let raw = decode(linear_fixture(be=optional, extra={ 51009: (7, code) }))
    let gains = [2.0, 1.0, 3.0]
    let src = LinearSource::new(raw, gains, true)
    assert_eq(src.pixel(1, 0).tuple(), (0.5, 0.15625, 3.0))
    assert_eq(src.pixel(2, 0).tuple(), (2.0, 0.0, 1.5))
    assert_eq(raw.meta.lens_required, !optional)
    assert_eq(raw.meta.lens_optional, optional)
    assert_eq(raw.meta.gain_map_count, 0)
    assert_eq(raw.meta.polynomial_count, 1)
    assert_eq(
      LinearSource::new(raw, gains, false).pixel(1, 0).tuple(),
      if optional {
        (1.0, 0.25, 3.0)
      } else {
        (0.5, 0.15625, 3.0)
      },
    )
    assert_eq(raw.samples[3], 54)
    assert_eq(raw.to_le_bytes(linearized=true), raw.to_le_bytes())
  }
}

///|
test "OpcodeList2 keeps the order of maps and curves and clips each result" {
  let curve = one_opcode(8, polynomial_payload([-0.25, 1.0]))
  let buf = @buffer.Buffer()
  for v in [0, 0, 2, 3, 0, 3, 1, 1, 1, 1] {
    buf.write_int_be(v)
  }
  for v in [1.0, 1.0, 0.0, 0.0] {
    buf.write_double_be(v)
  }
  buf.write_int_be(1)
  buf.write_float_be(2.0F)
  let gain = one_opcode(9, buf.to_bytes())
  for first in [true, false] {
    let (a, b) = if first { (curve, gain) } else { (gain, curve) }
    let list = a.copy()
    list[3] = 2
    for i in 4..<b.length() {
      list.push(b[i])
    }
    let raw = decode(linear_fixture(extra={ 51009: (7, list) }))
    let src = LinearSource::new(raw, [1.0, 1.0, 1.0], false)
    assert_eq(
      src.pixel(1, 0).tuple(),
      if first {
        (0.5, 0.0, 1.0)
      } else {
        (0.75, 0.25, 0.75)
      },
    )
  }
}

///|
test "MapPolynomial rejects invalid degree, size, planes, pitch and non-finite coefficients" {
  for
    payload in [
      b"",
      polynomial_payload(Array::make(10, 1.0)),
      polynomial_payload([1.0]) + b"\x00",
      polynomial_payload([1.0], region=[0, 0, 2, 3, 3, 1, 1, 1]),
      polynomial_payload([1.0], region=[0, 0, 2, 3, 1, 1, 0, 1]),
      polynomial_payload([0.0 / 0.0]),
    ] {
    assert_true(
      container_error(
        linear_fixture(extra={ 51009: (7, one_opcode(8, payload)) }),
      )
      is Invalid(_),
    )
  }
}

///|
test "monochrome LinearRaw keeps one stored plane and never applies an RGB profile" {
  let raw = decode(
    container_fixture(
      omit=[33421, 33422],
      root_extra={ 50723: (10, [1, 1]), 50730: (10, [-1, 1]) },
      extra={ 262: (3, [34892]), 50714: (3, [0, 0]), 50717: (3, [200]) },
    ),
  )
  assert_eq(raw.meta.color_planes, 1)
  assert_eq(raw.meta.camera.analog, [1.0])
  assert_eq(raw.sample_at(5, 4, plane=1), None)
  raw.samples.fill(100)
  for stage in [Sensor, Demosaic, Balanced, SRGB] {
    let image = raw.develop(stage~, tone=Linear, preview_edge=3)
    let expected = if stage == SRGB { b'\x40' } else { b'\x80' }
    assert_true(image.pixels.iter().all(v => v == expected))
    guard image.preview is Some(p) else { fail("missing preview") }
    assert_true(p.profile is None)
    assert_eq(p.adjust(tone=Linear), image.preview_rgb8())
  }
  assert_true(
    (Ok(raw.develop(temperature=4200.0)) catch { e => Err(e) })
    is Err(InvalidOption(_)),
  )
  assert_eq(raw.to_le_bytes().length(), 60)
}
