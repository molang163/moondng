// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "AHD keeps measured sites and uses MHC where its stencil is incomplete" {
  for bayer in [Bayer::RGGB, GRBG, GBRG, BGGR] {
    for (width, height) in [(2, 2), (13, 13), (22, 25)] {
      let values = FixedArray::makei(width * height, i => {
        ((i * i + i * 31 + 5) % 257).to_double() / 128.0
      })
      let m : Mosaic = { width, height, bayer, values, }
      let a = Ahd::new(m)
      for y in 0..<height {
        a.prepare(y)
        for x in 0..<width {
          let (r, g, b) = a.pixel(x, y).tuple()
          assert_eq([r, g, b][bayer.channel(x, y)], values[y * width + x])
          if x < 6 || y < 6 || x >= width - 6 || y >= height - 6 {
            assert_eq((r, g, b), m.mhc(x, y).tuple())
          }
        }
      }
    }
  }
}

///|
test "AHD interpolates each difference from measured sites across ring wraps" {
  let width = 19
  let height = 23
  let values = FixedArray::makei(width * height, i => {
    ((i * i + i * 13 + 5) % 251).to_double() / 128.0
  })
  for bayer in [Bayer::RGGB, GRBG, GBRG, BGGR] {
    let a = Ahd::new({ width, height, bayer, values, })
    for k in 2..<(height - 2) {
      a.green(k)
      if k < 4 {
        continue
      }
      let y = k - 1
      for rows in [a.horizontal, a.vertical] {
        ahd_chroma(rows, y)
        let row = rows[y & 3]
        for x in 3..<(width - 3) {
          // A 3x3 square contains one, two or four sites of each color.
          // The dyadic samples here make the order of summation immaterial.
          for (color, channel) in [(0, row.red), (2, row.blue)] {
            let mut sum = 0.0
            let mut count = 0
            for j in (y - 1)..<=(y + 1) {
              for i in (x - 1)..<=(x + 1) {
                if bayer.channel(i, j) == color {
                  sum += values[j * width + i] - rows[j & 3].green[i]
                  count += 1
                }
              }
            }
            assert_eq(channel[x], sum / count.to_double())
          }
        }
      }
    }
  }
}

///|
test "AHD reproduces linear color ramps and edges in both directions" {
  let width = 25
  let height = 24
  for bayer in [Bayer::RGGB, GRBG, GBRG, BGGR] {
    for axis in 0..<3 {
      fn signal(x : Int32, y : Int32) -> Double {
        if axis == 0 {
          return (3 * x + y).to_double() / 128.0
        }
        let t = if axis == 1 { x } else { y }
        if t < 12 {
          0.25
        } else {
          1.0
        }
      }
      let values = FixedArray::makei(width * height, i => {
        let x = i % width
        let y = i / width
        signal(x, y) + [0.25, 0.0, -0.125][bayer.channel(x, y)]
      })
      let m : Mosaic = { width, height, bayer, values, }
      let a = Ahd::new(m)
      for y in 6..<(height - 6) {
        a.prepare(y)
        for x in 6..<(width - 6) {
          let v = signal(x, y)
          assert_eq(a.pixel(x, y).tuple(), (v + 0.25, v, v - 0.125))
        }
      }
    }
  }
}

///|
test "AHD can start at a crop, skip scanlines and seek backwards" {
  let width = 25
  let height = 49
  let values = FixedArray::makei(width * height, i => {
    ((i * 331 + i * i) % 877).to_double() / 877.0
  })
  let m : Mosaic = { width, height, bayer: GRBG, values, }
  let full = Ahd::new(m)
  let expected = FixedArray::makei(height, y => {
    full.prepare(y)
    FixedArray::makei(width, x => full.pixel(x, y).tuple())
  })
  let crop = Ahd::new(m)
  for y in [9, 10, 12, 15, 19, 24, 30, 37, 37, 8, 16, 25, 41, 48, 6] {
    crop.prepare(y)
    for x in 0..<width {
      assert_eq(crop.pixel(x, y).tuple(), expected[y][x])
    }
  }
}

///|
test "AHD keeps directional ties when raw values and white level scale together" {
  // The same oblique step at two encodings. Only the center uses AHD.
  fn center(k : Double) -> Double {
    let scale = 1.0 / (992.0 * k)
    let values = FixedArray::makei(13 * 13, i => {
      let v = if 2 * (i % 13) + 3 * (i / 13) >= 29 { 842.0 } else { 42.0 }
      v * k * scale
    })
    let m : Mosaic = { width: 13, height: 13, bayer: RGGB, values, }
    let a = Ahd::new(m)
    a.prepare(6)
    let (_, _, blue) = a.pixel(6, 6).tuple()
    blue
  }
  assert_true((center(1.0) - center(3.0)).abs() < 1.0e-12)
}
