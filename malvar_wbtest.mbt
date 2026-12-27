// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "MHC preserves a constant color and every measured value in all phases" {
  for bayer in [Bayer::RGGB, GRBG, GBRG, BGGR] {
    for (width, height) in [(2, 2), (9, 8), (8, 9)] {
      let values = FixedArray::makei(width * height, i => {
        [0.125, 0.5, 1.25][bayer.channel(i % width, i / width)]
      })
      let m : Mosaic = { width, height, bayer, values, }
      assert_true(m.malvar(-1, 1) is None)
      assert_true(m.malvar(0, height) is None)
      for y in 0..<height {
        for x in 0..<width {
          assert_eq(m.malvar(x, y), Some((0.125, 0.5, 1.25)))
        }
      }
      for i in 0..<values.length() {
        values[i] = (i * 17 % 23).to_double()
      }
      for y in 0..<height {
        for x in 0..<width {
          let (r, g, b) = m.mhc(x, y).tuple()
          assert_eq([r, g, b][bayer.channel(x, y)], values[y * width + x])
          if x < 2 || y < 2 || x >= width - 2 || y >= height - 2 {
            assert_eq(m.malvar(x, y), m.bilinear(x, y))
          }
        }
      }
    }
  }
}

///|
test "MHC impulse response distinguishes red, blue and both green axes" {
  let values = FixedArray::make(49, 0.0)
  let m : Mosaic = { width: 7, height: 7, bayer: RGGB, values, }
  values[2 * 7 + 2] = 1.0
  assert_eq(m.mhc(2, 2).tuple(), (1.0, 0.5, 0.75))
  assert_eq(m.mhc(3, 3).tuple(), (0.25, 0.0, 0.0))
  assert_eq(m.mhc(4, 2).tuple(), (0.0, -0.125, -0.1875))
  values[2 * 7 + 2] = 0.0
  values[2 * 7 + 3] = 1.0
  assert_eq(m.mhc(3, 2).tuple(), (0.625, 1.0, 0.625))
  assert_eq(m.mhc(3, 4).tuple(), (0.0625, 0.0, -0.125))
  assert_eq(m.mhc(2, 3).tuple(), (-0.125, 0.0, -0.125))
}
