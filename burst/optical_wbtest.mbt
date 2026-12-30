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

///|
test "zero row deltas do not round away fractional black levels" {
  let a = @dng.decode(sensor(32, 32, fractional=true))
  let b = @dng.decode(sensor(32, 32, fractional=true, row_deltas=true))
  let x = @dng.decode(sensor(32, 32, fractional=true, shutter=2))
  let y = @dng.decode(
    sensor(32, 32, fractional=true, shutter=2, row_deltas=true),
  )
  for raw in [a, b, x, y] {
    raw.samples.fill(64)
  }
  let k = 16 * 32 + 16
  let stack = merge([a, a])
  let clean = denoise(a)
  let hdr = bracket([a, x]).raw
  assert_eq(stack.samples[k], 968)
  assert_eq(clean.samples[k], 968)
  assert_true((hdr.data[k] * 4304.0 + 0.3).abs() < 0.0001)
  assert_eq(merge([b, b]).to_le_bytes(), stack.to_le_bytes())
  assert_eq(denoise(b).to_le_bytes(), clean.to_le_bytes())
  assert_eq(bracket([b, y]).raw.to_le_bytes(), hdr.to_le_bytes())
}

///|
test "a half-cell shift removes each tap's fractional and row-dependent black" {
  for step in [0, 3] {
    let raw = @dng.decode(
      sensor(
        12,
        12,
        inset=1,
        fractional=true,
        row_deltas=step != 0,
        row_step=step,
      ),
    )
    for y in 0..<10 {
      for x in 0..<10 {
        raw.samples[(y + 1) * 12 + x + 1] = (300 + x + (2 + step) * y).to_uint16()
      }
    }
    let frame = Frame::new(raw)
    let tile = Tile::new()
    tile.base.fill(250.0 * frame.scale)
    tile.add(frame, frame, { dx: 1.0, dy: 1.0, }, 0, 0, 8, 8)
    for y in 0..<8 {
      let black = if y % 2 == 0 { 64.5 } else { 65.0 }
      for x in 0..<8 {
        // The center is at (x+1,y+1), but all taps have the phase of (x,y).
        let expected = (303 + x + 2 * y).to_double() - black
        assert_eq(tile.values[8 * y + x], expected * frame.scale)
      }
    }
  }
}
