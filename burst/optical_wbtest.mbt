// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "bracketing keeps short-frame optical margins when correcting row black levels" {
  let source = sensor(13, 11, inset=1, row_deltas=true)
  let short = @dng.decode(source)
  let long = @dng.decode(sensor(13, 11, shutter=2, inset=1, row_deltas=true))
  short.samples.fill(464)
  long.samples.fill(864)
  // Distinct top, left, right and bottom samples, including one below black.
  let margins = [(0, 74), (5 * 13, 54), (5 * 13 + 12, 76), (11 * 13 - 1, 80)]
  for (i, code) in margins {
    short.samples[i] = code.to_uint16()
  }
  let result = bracket([long, short])
  for (i, code) in margins {
    let dn = result.raw.data[i] * 4305.0
    assert_true((dn - (code - 64).to_double()).abs() < 0.0001)
  }
  assert_true((result.raw.data[5 * 13 + 6] * 4305.0 - 400.0).abs() < 0.0001)
  assert_eq(
    @dng.decode(result.dng(source)).to_le_bytes(),
    result.raw.to_le_bytes(),
  )
}

///|
test "denoising and merging linearize optical margins exactly once" {
  for row_deltas in [false, true] {
    let raw = @dng.decode(sensor(13, 11, inset=1, lut=true, row_deltas~))
    raw.samples.fill(37)
    let clean = denoise(raw)
    let both = merge([raw, raw])
    // The LUT doubles 37 to 74 and the 16-bit output scales it by 15.
    for i in 0..<raw.samples.length() {
      assert_eq(clean.samples[i], 1110)
      assert_eq(both.samples[i], 1110)
    }
    // A one-frame pass-through retains the original codes and LUT.
    let single = merge([raw])
    assert_eq(single.samples[0], 37)
    assert_eq(single.bayer_codes()[0], 74)
  }
}
