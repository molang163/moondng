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
test "reject malformed FixBadPixelsList counts, coordinates and wrong stage" {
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
  assert_true(
    container_error(container_fixture(extra={ 51009: (7, code) }))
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
    let data = container_fixture(extra={ 51008: (7, code) })
    if optional {
      let meta = inspect_dng(data)
      assert_eq(meta.bad_pixel_constant, Some(0))
      assert_eq(meta.bad_point_count, 0)
      assert_true(meta.lens_required)
    } else {
      assert_true(container_error(data) is Unsupported(_))
    }
  }
}
