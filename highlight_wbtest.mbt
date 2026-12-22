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
