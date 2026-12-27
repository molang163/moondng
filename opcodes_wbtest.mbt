// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn opcode_sequence(records : Array[Array[Int32]]) -> Array[Int32] {
  let bytes = [0, 0, 0, records.length()]
  for record in records {
    for i in 4..<record.length() {
      bytes.push(record[i])
    }
  }
  bytes
}

///|
fn opcode_words(words : Array[Int32]) -> Bytes {
  let buf = @buffer.Buffer()
  for word in words {
    buf.write_int_be(word)
  }
  buf.to_bytes()
}

///|
test "TrimBounds resets the origin before a marker repair and leaves raw export unchanged" {
  let trim = one_opcode(6, opcode_words([1, 1, 4, 5]))
  let marker = one_opcode(4, opcode_words([0, 0]))
  let raw = decode(
    container_fixture(extra={
      51009: (7, opcode_sequence([trim, marker])),
      50714: (3, [0, 0]),
      50717: (3, [100]),
    }),
  )
  for i in 0..<raw.data.length() {
    raw.samples[i] = 25
  }
  raw.samples[22] = 0
  let codes = raw.to_le_bytes()
  let linear = raw.linearize()
  assert_eq(linear.width, 4)
  assert_eq(linear.height, 3)
  assert_eq(linear.values[6], 0.25)
  assert_eq(raw.to_le_bytes(), codes)
  assert_eq(raw.source_position(0, 0, orientation=1), Some((3, 2)))
  assert_eq(raw.source_position(2, 2, orientation=1), Some((5, 4)))
}

///|
test "normalized and raw frames use their own coordinates in all three lists" {
  let trim = one_opcode(6, opcode_words([1, 1, 5, 6]))
  let crop = one_opcode(6, opcode_words([0, 1, 4, 5]), optional=true)
  let small = one_opcode(6, opcode_words([1, 0, 4, 4]))
  let raw = decode(
    container_fixture(extra={
      50829: (3, [0, 0, 4, 5]),
      51008: (7, trim),
      51009: (7, crop),
      51022: (7, small),
    }),
  )
  assert_eq(
    raw.meta.opcode_bounds,
    Some(Rect::{ x: 2, y: 2, width: 4, height: 3, }),
  )
  assert_eq(
    raw.meta.required_bounds,
    Some(Rect::{ x: 1, y: 2, width: 4, height: 3, }),
  )
  assert_eq(raw.sensor_bounds(), Rect::{ x: 2, y: 1, width: 4, height: 4, })
  assert_eq(raw.sensor_bounds(lens=false), Rect::{
    x: 1,
    y: 1,
    width: 5,
    height: 4,
  })
  assert_eq(raw.sensor_plane().length(), 16)
  assert_eq(raw.sensor_plane(lens=false).length(), 20)
  assert_eq(raw.mosaic_site(1, 1), None)
  assert_eq(raw.mosaic_site(3, 2), Some((1, 1)))
  assert_eq(raw.mosaic_site(3, 2, lens=false), Some((2, 1)))
  assert_eq(raw.mosaic_site(6, 4), None)
  assert_eq(raw.mosaic_site(5, 5), None)
  for stage in [Sensor, Demosaic] {
    assert_eq(raw.source_position(0, 0, orientation=1, stage~), Some((3, 2)))
    assert_eq(
      raw.source_position(0, 0, orientation=1, stage~, lens=false),
      Some((2, 2)),
    )
    assert_eq(raw.source_position(0, 0, stage~), Some((3, 4)))
    ignore(raw.develop(stage~))
    ignore(raw.develop(stage~, lens=false))
  }
}

///|
test "future versions are skipped only when optional and preview flags do not weaken full rendering" {
  let record = one_opcode(6, opcode_words([1, 0, 4, 5]))
  record[15] = 2
  let raw = decode(container_fixture(extra={ 51009: (7, record) }))
  assert_eq(raw.linearize(lens=false).height, 3)
  record[9] = 7
  record[10] = 1
  assert_eq(
    inspect_dng(container_fixture(extra={ 51009: (7, record) })).opcode_lists[1][0].version,
    0x01070100U,
  )
  for leading in [1, 255] {
    record[8] = leading
    record[11] = 1
    record[15] = 2
    assert_true(
      (Ok(inspect_dng(container_fixture(extra={ 51009: (7, record) }))) catch {
        e => Err(e)
      })
      is Err(Unsupported(_)),
    )
    record[15] = 3
    let meta = inspect_dng(container_fixture(extra={ 51009: (7, record) }))
    assert_false(meta.opcode_lists[1][0].applied)
    assert_false(meta.lens_optional)
    assert_eq(meta.opcode_bounds, None)
  }
}

///|
test "an optional WarpRectilinear2 can suppress an unreadable required fallback" {
  let curve = Array::make(19, 0.0)
  curve[0] = 1.0
  curve[18] = 1.0
  let modern = one_opcode(
    14,
    warp_model_bytes([curve], division=0),
    optional=true,
  )
  modern[9] = 6
  for fallback in [one_opcode(1, b""), one_opcode(2, b"")] {
    if fallback[7] == 2 {
      fallback[8] = 2
    }
    let raw = decode(
      container_fixture(extra={
        51022: (7, opcode_sequence([modern, fallback])),
      }),
    )
    ignore(raw.develop(stage=Demosaic))
    assert_false(raw.meta.opcode_lists[2][1].applied)
    assert_true(
      (Ok(raw.develop(lens=false, stage=Demosaic)) catch { e => Err(e) })
      is Err(_),
    )
    assert_eq(raw.source_position(0, 0, lens=false), None)
    assert_eq(raw.sensor_plane(lens=false).length(), 20)
    ignore(raw.develop(lens=false, stage=Sensor))
  }
}

///|
test "list 3 addresses the file plane even when the camera rows were permuted" {
  for colors in [[2, 1, 0], [1, 0, 2], [0, 1, 2]] {
    let curve = polynomial_payload([0.0], region=[0, 0, 4, 5, 0, 1, 1, 1])
    let raw = decode(
      container_fixture(extra={
        50710: (1, colors),
        50714: (3, [0, 0]),
        50717: (3, [100]),
        51022: (7, one_opcode(8, curve)),
      }),
    )
    for i in 0..<raw.samples.length() {
      raw.samples[i] = 80
    }
    let image = raw.develop(stage=Demosaic, tone=Linear)
    for i in 0..<image.pixels.length() {
      assert_eq(
        image.pixels[i].to_int(),
        if i % 3 == colors[0] {
          0
        } else {
          204
        },
      )
    }
  }
}

///|
test "an HDR code outside a float list 1 table retains its stored range" {
  let area = OpArea::{
    top: 0,
    left: 0,
    right: 1,
    bottom: 1,
    plane: 0,
    planes: 1,
    row_pitch: 1,
    col_pitch: 1,
  }
  let table = Correction::Lookup(area, FixedArray::make(1, 65535))
  let result = apply_plane(
    FixedArray::make(2, 2.0),
    { x: 0, y: 0, width: 2, height: 1, },
    [table],
    0,
    4294967295.0,
    stored=true,
  )
  assert_eq(result[0], 1.0)
  assert_eq(result[1], 2.0)
}

///|
test "probes use the actual scale footprint before undoing a crop and a warp" {
  let ops = opcode_sequence([
    one_opcode(1, warp_payload([4.0])),
    one_opcode(6, opcode_words([0, 1, 4, 4])),
  ])
  let raw = decode(
    container_fixture(extra={
      50719: (3, [0, 0]),
      50720: (3, [5, 4]),
      51022: (7, ops),
    }),
  )
  assert_eq(raw.source_position(0, 0, orientation=1), Some((5, 1)))
  assert_eq(raw.mosaic_site(5, 1), Some((4, 0)))
  assert_eq(
    raw.source_position(0, 0, orientation=1, stage=Sensor),
    Some((2, 1)),
  )
}

///|
test "a warp before demosaic prevents assigning a CFA color to a stored code" {
  let warp = one_opcode(1, warp_payload([0.5]), optional=true)
  for tag in [51008, 51009] {
    let extra = Map([])
    extra[tag] = (7, warp)
    let raw = decode(container_fixture(extra~))
    assert_eq(raw.mosaic_site(2, 2), None)
    assert_eq(raw.mosaic_site(2, 2, lens=false), Some((1, 1)))
  }
}

///|
test "each CFA reading uses its own unmodified neighboring codes for repairs" {
  for tag in [51008, 51009] {
    let extra = {
      256: (4, [3]),
      257: (4, [4]),
      258: (3, [16, 16]),
      277: (3, [2]),
      278: (3, [2]),
      279: (4, [24, 24]),
      50713: (3, [1, 1]),
      50714: (3, [10, 20]),
      50717: (3, [110, 220]),
      50719: (3, [0, 0]),
      50720: (3, [3, 4]),
    }
    extra[tag] = (7, bad_list([2, 1, 0, 0, 0]))
    let raw = decode(container_fixture(omit=[50829], extra~))
    for i in 1..<12 {
      raw.samples[2 * i] = 30
      raw.samples[2 * i + 1] = 180
    }
    assert_true((raw.sensor_plane()[0] - 0.2).abs() < 1.0e-12)
    assert_true((raw.sensor_plane(sample=1)[0] - 0.8).abs() < 1.0e-12)
  }
}

///|
test "malformed trim, lookup and row parameters are rejected before decoding" {
  let area = [0, 0, 4, 5, 0, 1, 2, 2]
  let buf = @buffer.Buffer()
  buf.write_bytesview(opcode_words(area))
  buf.write_int_be(2)
  buf.write_int_be(0x7f800000)
  buf.write_int_be(0)
  let invalid = [
    one_opcode(6, opcode_words([0, 4, 4, 4])),
    one_opcode(6, opcode_words([0, 0, 4, 6])),
    one_opcode(7, opcode_words(area + [0])),
    one_opcode(7, opcode_words(area + [1, 0])),
    one_opcode(7, opcode_words(area + [65537])),
    one_opcode(10, opcode_words(area + [1, 0])),
    one_opcode(11, opcode_words(area + [2, 0, 0])),
    one_opcode(12, buf.to_bytes()),
    one_opcode(13, opcode_words([0, 0, 4, 5, 0, 1, 1, 0, 1, 0])),
    one_opcode(13, opcode_words([0, 0, 4, 5, 1, 1, 1, 5, 1, 0])),
    opcode_sequence([
      one_opcode(6, opcode_words([0, 0, 3, 4])),
      one_opcode(6, opcode_words([0, 0, 4, 4])),
    ]),
  ]
  for record in invalid {
    assert_true(
      container_error(container_fixture(extra={ 51009: (7, record) }))
      is Invalid(_),
    )
  }
  assert_true(
    container_error(
      container_fixture(extra={
        51008: (7, one_opcode(6, opcode_words([0, 0, 4, 5]))),
      }),
    )
    is Invalid(_),
  )
}

///|
test "list 2 markers use 16-bit linear codes for defects and their neighbors" {
  for marker in [1, 12345, 65535] {
    let raw = decode(
      container_fixture(extra={
        50714: (3, [0, 0]),
        50717: (3, [65535]),
        51009: (7, one_opcode(4, opcode_words([marker, 0]))),
      }),
    )
    raw.samples.fill(20000)
    // Two adjacent defects of the same phase must not repair each other.
    raw.samples[14] = marker.to_uint16()
    raw.samples[16] = marker.to_uint16()
    if marker == 1 {
      raw.samples[7] = 65535
    }
    let linear = raw.linearize()
    for i in [6, 8] {
      assert_eq((linear.values[i] * 65535.0).round(), 20000.0)
    }
    if marker == 1 {
      assert_eq(linear.values[0], 1.0)
    }
  }
}

///|
test "linear integer row and column deltas are in 16-bit units" {
  for (kind, n) in [(10, 4), (11, 5)] {
    let payload = opcode_words(
      [0, 0, 4, 5, 0, 1, 1, 1, n] + Array::make(n, 0x44800000),
    )
    let record = one_opcode(kind, payload)
    let raw = decode(
      container_fixture(extra={
        50714: (3, [0, 0]),
        50717: (3, [4095]),
        51009: (7, record),
        51022: (7, record),
      }),
    )
    raw.samples.fill(1000)
    let linear = raw.linearize().values
    let v = 1000.0 / 4095.0 + 1024.0 / 65535.0
    assert_true((linear[8] - v).abs() < 1.0e-12)
    let after = correct_channel(raw.lens.full.rgb, 3, 1, 5, 4, 0, 2.0, 2.0 * v)
    assert_true((after - 2.0 * (v + 1024.0 / 65535.0)).abs() < 1.0e-12)
  }
}

///|
test "opcode plane count is clipped to channels present without wrapping" {
  for count in [2, 3, -1] {
    let data = opcode_words([0, 0, 4, 5, 1, count, 1, 1, 2, 0])
    let raw = decode(
      container_fixture(extra={ 51022: (7, one_opcode(7, data)) }),
    )
    for c in 0..<3 {
      assert_eq(
        correct_channel(raw.lens.full.rgb, 3, 1, 5, 4, c, 1.0, 0.5),
        if c == 0 {
          0.5
        } else {
          0.0
        },
      )
    }
  }
  for (plane, count) in [(0, 0), (3, 1), (-1, 1)] {
    let data = opcode_words([0, 0, 4, 5, plane, count, 1, 1, 2, 0])
    assert_true(
      container_error(
        container_fixture(extra={ 51022: (7, one_opcode(7, data)) }),
      )
      is Invalid(_),
    )
  }
}
