// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "only clean, coherent neighbors can estimate a truly clipped green" {
  let raw = decode(
    container_fixture(extra={ 50714: (3, [0, 0]), 50717: (3, [100]) }),
  )
  let gains : Array[Double] = [2.0, 1.0, 2.0]
  // One clipped G at active (1,1) in GBRG. Four independent adjacent
  // red or blue readings of 60% map to green 1.2 under these shot gains.
  raw.samples.fill(60)
  raw.samples[14] = 100
  let plane = raw.linearize(gains~)
  raw.recover_green(plane, gains, gains)
  assert_true((plane.values[6] - 1.2).abs() < 1.0e-9)
  assert_eq(raw.samples[14], 100)
  for neighbor in [10, 100] {
    raw.samples[13] = neighbor.to_uint16()
    let plane = raw.linearize(gains~)
    raw.recover_green(plane, gains, gains)
    assert_eq(plane.values[6], 1.0)
  }
  // A gain map can clip an otherwise usable green. Check actual raw codes.
  raw.samples.fill(60)
  let lit = raw.linearize(gains~)
  lit.values[6] = 1.0
  raw.recover_green(lit, gains, gains)
  assert_eq(lit.values[6], 1.0)
  // A compensated but originally clipped neighbor is still unusable.
  raw.samples[14] = 100
  raw.samples[13] = 100
  raw.recover_green(lit, gains, gains)
  assert_eq(lit.values[6], 1.0)
}

///|
test "highlight estimation checks linearized codes and leaves diagnostics unchanged" {
  let gains : Array[Double] = [2.0, 1.0, 2.0]
  let raw = decode(
    container_fixture(extra={
      50712: (3, [0, 60, 100]),
      50714: (3, [0, 0]),
      50717: (3, [100]),
    }),
  )
  raw.samples.fill(1)
  raw.samples[14] = 2
  let plane = raw.linearize(gains~)
  raw.recover_green(plane, gains, gains)
  assert_true((plane.values[6] - 1.2).abs() < 1.0e-9)
  for stage in [Sensor, Demosaic] {
    assert_eq(
      raw.develop(stage~, highlights=true).pixels,
      raw.develop(stage~).pixels,
    )
  }
}

///|
test "a required RGB opcode clips its own output but cannot erase a separately estimated highlight" {
  // Identity vignette, geometry and RGB gain still clamp to [0,1].
  let grid = @buffer.Buffer()
  for n in [0, 0, 4, 5, 0, 3, 1, 1, 1, 1] {
    grid.write_int_be(n)
  }
  for v in [1.0, 1.0, 0.0, 0.0] {
    grid.write_double_be(v)
  }
  grid.write_int_be(1)
  grid.write_float_be(1.0F)
  for
    code in [
      one_opcode(3, Bytes::make(56, 0)),
      one_opcode(1, warp_payload([1.0])),
      one_opcode(9, grid.to_bytes()),
    ] {
    let raw = decode(
      container_fixture(extra={
        50714: (3, [0, 0]),
        50717: (3, [100]),
        51022: (7, code),
      }),
    )
    let camera = { ..color_fixture(), neutral: [0.5, 1.0, 0.5], }
    let image = { ..raw, meta: { ..raw.meta, camera, }, }
    image.samples.fill(60)
    image.samples[14] = 100
    // At crop (0,0), R and B indicate 1.2. With -1 EV, linear neutral
    // RGB should be 0.6 in every channel. The unedited green stays clipped.
    let restored = image.develop(
      orientation=1,
      exposure=-1.0,
      tone=Linear,
      highlights=true,
    )
    let original = image.develop(orientation=1, exposure=-1.0, tone=Linear)
    assert_eq(restored.pixels[:3].to_owned(), b"\x99\x99\x99")
    assert_true(original.pixels[:3] != restored.pixels[:3])
    assert_eq(original.pixels[18:], restored.pixels[18:])
  }
}

///|
test "green recovery scales the shot ratios and clipping threshold with edited white balance" {
  let raw = decode(
    container_fixture(extra={ 50714: (3, [0, 0]), 50717: (3, [100]) }),
  )
  raw.samples.fill(60)
  raw.samples[14] = 100
  // Under the shot light the neighbors imply green at 120% of saturation.
  // A cooler edit can put the green clipping point above display white.
  let shot = [2.0, 1.0, 2.0]
  let edited = [1.0, 1.5, 3.0]
  let plane = raw.linearize(gains=edited)
  raw.recover_green(plane, edited, shot)
  assert_true((plane.values[6] - 1.8).abs() < 1.0e-9)
  // When blue itself saturates first these neighbors cannot restore green.
  let dim = raw.linearize(gains=edited)
  raw.recover_green(dim, edited, edited)
  assert_eq(dim.values[6], 1.5)
}
