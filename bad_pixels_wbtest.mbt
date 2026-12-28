// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn bad_list(words : Array[Int32], optional~ : Bool = false) -> Array[Int32] {
  let buf = @buffer.Buffer()
  for word in words {
    buf.write_int_be(word)
  }
  one_opcode(5, buf.to_bytes(), optional~)
}

///|
test "a LONG marker is compared without narrowing and does not change exported codes" {
  for marker in [65536U, 0xffff_ffffU] {
    let record = @buffer.Buffer()
    record.write_uint_be(marker)
    record.write_uint_be(0)
    let payload = @buffer.Buffer()
    for i in 0..<30 {
      payload.write_uint_le(if i == 7 { marker } else { 0x8000_0000U })
    }
    let raw = decode(
      numeric_fixture(32, 1, payload.to_bytes(), extra={
        51008: (7, one_opcode(4, record.to_bytes())),
      }),
    )
    assert_eq(raw.meta.bad_pixel_marker, Some(marker))
    assert_eq(
      raw.meta.bad_pixel_constant,
      if marker == 65536U {
        Some(65536)
      } else {
        None
      },
    )
    let json = raw.meta.info_json().stringify()
    assert_true(json.contains("\"bad_pixel_constant\":\{marker}"))
    assert_false(json.contains("bad_pixel_marker"))
    assert_eq(raw.data[7], marker.to_double())
    assert_eq(raw.linearize().values[0], 2147483648.0 / 4294967295.0)
    assert_eq(raw.to_le_bytes(), payload.to_bytes())
  }
}

///|
test "listed defects exclude masked and adjacent defects before the lookup table" {
  for optional in [false, true] {
    let code = bad_list([1, 3, 0, 2, 4, 0, 0, 2, 2], optional~)
    let raw = decode(
      container_fixture(be=optional, extra={
        51008: (7, code),
        50712: (3, [0, 1, 4, 9, 16, 25, 36, 49, 64, 81, 100]),
        50714: (3, [0, 0]),
        50717: (3, [100]),
      }),
    )
    assert_eq(raw.meta.bad_pixel_constant, None)
    assert_eq(raw.meta.bad_point_count, 3)
    assert_eq(raw.meta.bad_rect_count, 0)
    assert_eq(raw.meta.lens_optional, optional)
    assert_eq(raw.meta.lens_required, !optional)
    raw.samples.fill(9)
    for i in [2, 4, 12] {
      raw.samples[i] = 2
    }
    for i in [24, 26, 28] {
      raw.samples[i] = 6
    }
    // Sensor (2,2) and (4,2) both have a mean of 4 in the stored domain.
    // The active image starts at (1,1), so both are green.
    raw.samples[14] = 65535
    let before = raw.to_le_bytes()
    let m = raw.linearize(gains=[1.0, 2.0, 3.0])
    assert_eq(m.values[6], 0.32)
    assert_eq(m.values[8], 0.32)
    assert_eq(
      raw.linearize(lens=false).values[6],
      if optional {
        1.0
      } else {
        0.16
      },
    )
    assert_eq(raw.to_le_bytes(), before)
    assert_eq(raw.to_le_bytes(linearized=true)[28], 100)
  }
}

///|
test "point and half-open rectangle overlap, edge search and high codes" {
  let code = bad_list([1, 2, 1, 1, 1, 1, 3, 1, 1, 4, 4])
  let raw = decode(
    container_fixture(extra={ 51008: (1, code), 50714: (3, [0, 0]) }),
  )
  assert_eq(raw.meta.bad_point_count, 2)
  assert_eq(raw.meta.bad_rect_count, 1)
  raw.samples.fill(50000)
  for y in 1..<4 {
    for x in 1..<4 {
      raw.samples[y * 6 + x] = 7
    }
  }
  // The first active site's only usable same-phase neighbors are four
  // columns away. The right and bottom edges of the rectangle stay valid.
  let m = raw.linearize()
  for v in m.values {
    assert_true((v * 65535.0 - 50000.0).abs() < 1.0e-9)
  }
}

///|
test "a missing same-phase donor fails required repair and preserves optional sites" {
  for optional in [true, false] {
    let code = bad_list([1, 0, 1, 0, 0, 5, 6], optional~)
    let raw = decode(container_fixture(extra={ 51008: (7, code) }))
    raw.samples[7] = 65535
    if optional {
      assert_eq(raw.linearize().values[0], 1.0)
    } else {
      assert_true(
        (Ok(raw.linearize(lens=false)) catch { e => Err(e) })
        is Err(Unsupported(_)),
      )
    }
  }
}

///|
test "reject malformed FixBadPixelsList, allow a repair while the image is still Bayer" {
  for
    words in [
      [1, 1],
      [4, 0, 0],
      [0, 1, 0],
      [0, 0, 0, 1],
      [0, 0x7fffffff, 0],
      [0, 0, -1],
      [1, 1, 0, 5, 1],
      [1, 1, 0, 3, 6],
      [1, 1, 0, -1, 0],
      [1, 0, 1, 0, 0, 0, 2],
      [1, 0, 1, 0, 1, 5, 7],
    ] {
    assert_true(
      container_error(container_fixture(extra={ 51008: (7, bad_list(words)) }))
      is Invalid(_),
    )
  }
  let code = bad_list([0, 1, 0, 0, 1])
  let raw = decode(container_fixture(extra={ 51009: (7, code) }))
  raw.samples.fill(100)
  raw.samples[8] = 0
  assert_eq(raw.linearize().values[1], raw.linearize().values[3])
  assert_true(
    container_error(container_fixture(extra={ 51022: (7, code) }))
    is Unsupported(_),
  )
  assert_true(
    container_error(linear_fixture(extra={ 51009: (7, code) }))
    is Unsupported(_),
  )
}

///|
test "an optional list cannot hide required constant repair" {
  for optional in [false, true] {
    let code = bad_list([1, 1, 0, 1, 1], optional~)
    code[3] = 2
    let constant = one_opcode(4, Bytes::make(8, 0))
    for i in 4..<constant.length() {
      code.push(constant[i])
    }
    let raw = decode(
      container_fixture(extra={
        51008: (7, code),
        50714: (3, [0, 0]),
        50717: (3, [100]),
      }),
    )
    assert_eq(raw.meta.bad_pixel_constant, Some(0))
    assert_eq(raw.meta.bad_point_count, 1)
    assert_true(raw.meta.lens_required)
    assert_eq(raw.meta.lens_optional, optional)
    raw.samples.fill(80)
    raw.samples[7] = 20
    raw.samples[9] = 0
    // The first pass replaces 20 by round((80+80+0)/3) = 53. The
    // second sees the repaired value, averaging it with four 80s.
    let full = raw.linearize()
    assert_eq(full.values[0], 0.53)
    assert_eq(full.values[2], 0.75)
    assert_eq(
      raw.linearize(lens=false).values[2],
      if optional {
        0.68
      } else {
        0.75
      },
    )
    assert_eq(raw.samples[7], 20)
    assert_eq(raw.samples[9], 0)
  }
}

///|
fn mono_defects(tag : Int32, code : Array[Int32]) -> RawImage raise DngError {
  let extra = { 262: (3, [34892]) }
  extra[tag] = (7, code)
  let raw = decode(
    container_fixture(
      omit=[33421, 33422, 50713, 50714, 50719, 50720, 50829],
      root_omit=[50723, 50730],
      extra~,
    ),
  )
  for i in 0..<30 {
    raw.samples[i] = (i * i + 1).to_uint16()
  }
  raw
}

///|
fn mono_codes(
  raw : RawImage,
  stage : Stage,
  lens~ : Bool = true,
) -> Array[Int32] raise DngError {
  let image = raw.develop(stage~, tone=Linear, orientation=1, bits=16, lens~)
  Array::makei(30, i => {
    (image.pixels[6 * i].to_int() << 8) + image.pixels[6 * i + 1].to_int()
  })
}

///|
// dng_validate 1.7.1, 6 x 5 quadratic ramp. The top left marker has
// no usable diagonal donor and must remain unchanged.
test "monochrome marker uses the opcode phase and the original neighbors" {
  for phase in 0..<4 {
    let expected = if phase == 0 || phase == 3 {
      [0, 75, 295, 510]
    } else {
      [75, 222, 271, 485]
    }
    for tag in [51008, 51009, 51022] {
      let raw = mono_defects(tag, one_opcode(4, opcode_words([0, phase])))
      let points = [0, 7, 14, 29]
      for i in points {
        raw.samples[i] = 0
      }
      let before = raw.to_le_bytes()
      let sensor = mono_codes(raw, Sensor)
      assert_eq(sensor[14], if tag == 51022 { 0 } else { expected[2] })
      let codes = mono_codes(raw, Demosaic, lens=false)
      assert_eq(points.map(i => codes[i]), expected)
      assert_eq(raw.to_le_bytes(), before)
    }
  }
}

///|
test "a monochrome marker is a 16-bit code and an optional repair can be disabled" {
  let op = one_opcode(4, opcode_words([65536, 2]), optional=true)
  let raw = mono_defects(51008, op)
  raw.samples[14] = 0
  assert_eq(raw.meta.bad_pixel_marker, Some(65536U))
  assert_eq(mono_codes(raw, Sensor, lens=false)[14], 0)
  assert_eq(mono_codes(raw, Sensor)[14], 271)
  assert_true(
    container_error(linear_fixture(extra={ 51008: (7, op) })) is Unsupported(_),
  )
}

///|
test "monochrome list points use gradients or the first available ring" {
  let op = bad_list([0, 1, 0, 2, 2], optional=true)
  let single = mono_defects(51008, op)
  single.samples[14] = 0
  assert_eq(mono_codes(single, Sensor, lens=false)[14], 0)
  assert_eq(mono_codes(single, Sensor)[14], 201)
  assert_true(
    container_error(linear_fixture(extra={ 51008: (7, op) })) is Unsupported(_),
  )
  for tag in [51008, 51009, 51022] {
    for phase in 0..<4 {
      let raw = mono_defects(
        tag,
        bad_list([phase, 4, 0, 0, 0, 1, 1, 2, 2, 4, 5]),
      )
      let points = [0, 7, 14, 29]
      for i in points {
        raw.samples[i] = 0
      }
      assert_eq(raw.meta.bad_point_count, 4)
      let codes = mono_codes(raw, Demosaic, lens=false)
      let expected = if phase == 0 || phase == 3 {
        [75, 75, 295, 510]
      } else {
        [75, 222, 271, 485]
      }
      assert_eq(points.map(i => codes[i]), expected)
    }
  }
}

///|
test "monochrome list rectangles use repaired points and write only the specified sites" {
  // SDK 1.7.1. For the row, transpose the image and the column result:
  // the SDK's direct row path writes four rows up and four columns right.
  for
    (list, indices, values) in [
      (
        [0, 1, 1, 2, 2, 1, 3, 4, 5],
        [9, 10, 14, 15, 16, 21, 22],
        [76, 65, 206, 300, 326, 556, 401],
      ),
      ([0, 0, 1, 0, 2, 5, 3], [2, 8, 14, 20, 26], [9, 69, 201, 405, 623]),
      (
        [0, 0, 1, 2, 0, 3, 6],
        [12, 13, 14, 15, 16, 17],
        [311, 347, 343, 354, 341, 399],
      ),
    ] {
    let raw = mono_defects(51008, bad_list(list))
    let expected = Array::makei(30, i => i * i + 1)
    for k, i in indices {
      expected[i] = values[k]
    }
    assert_eq(mono_codes(raw, Sensor), expected)
  }
}
