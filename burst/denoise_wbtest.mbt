// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "single-frame filtering preserves Bayer phases, step edges and band boundaries" {
  let w = 143
  let h = 269
  fn truth(x : Int32, y : Int32, k : Int32) -> Int32 {
    128 + 190 * k + (if x < 36 + y / 4 { 0 } else { 1600 })
  }
  for profile in [true, false] {
    let input = photo(0, 0, 0, w~, h~, profile~)
    for y in 0..<h {
      for x in 0..<w {
        let k = 2 * (y & 1) + (x & 1)
        let i = y * w + x
        let noise = input.samples[i].to_int() - target(x, y, k, -200)
        input.samples[i] = (truth(x, y, k) + noise).to_uint16()
      }
    }
    let original = input.to_le_bytes()
    let result = denoise(input)
    assert_eq(result.meta.bits, 16)
    assert_true(result.meta.hints.noise_profile.is_empty())
    assert_eq(denoise(input, strength=0.0).to_le_bytes(), original)
    assert_eq(
      filter_frame(Frame::new(input), 1.0, h).to_le_bytes(),
      result.to_le_bytes(),
    )
    let half = denoise(input, strength=0.5)
    assert_eq(input.to_le_bytes(), original)
    let mut single = 0.0
    let mut filtered = 0.0
    let mut n = 0
    let mut edge = 0.0
    for y in 0..<h {
      for x in 0..<w {
        let k = 2 * (y & 1) + (x & 1)
        let i = y * w + x
        // The synthetic white and black levels both scale by exactly 15.
        let a = input.samples[i].to_double()
        let b = result.samples[i].to_double() / 15.0
        let c = half.samples[i].to_double() / 15.0
        assert_true((c - (a + b) * 0.5).abs() < 0.06)
        if x == w - 1 || y == h - 1 {
          assert_eq(b, a)
        }
        if (x - 36 - y / 4).abs() > 8 &&
          x > 4 &&
          x < w - 5 &&
          y > 4 &&
          y < h - 5 {
          let t = truth(x, y, k).to_double()
          single += (a - t) * (a - t)
          filtered += (b - t) * (b - t)
          n += 1
        }
        if x == 36 + y / 4 {
          edge += b - result.samples[i - 2].to_double() / 15.0
        }
      }
    }
    let contrast = edge / (1600.0 * h.to_double())
    println(
      "denoise profile=\{profile} RMSE \{(single/n.to_double()).sqrt()} -> \{(filtered/n.to_double()).sqrt()} DN, edge \{contrast}",
    )
    assert_true(filtered * 9.0 < single)
    assert_true((contrast - 1.0).abs() < 0.005)
  }
}

///|
test "single image strength bounds and smallest sensor" {
  let input = photo(0, 0, 0, w=2, h=2, profile=false)
  let result = denoise(input)
  for i in 0..<4 {
    assert_eq(result.samples[i].to_int(), input.samples[i].to_int() * 15)
  }
  for strength in [-1.0, 1.1, 0.0 / 0.0] {
    assert_true(
      (Ok(denoise(input, strength~)) catch { e => Err(e) })
      is Err(@dng.InvalidOption(_)),
    )
  }
}

///|
test "small denoise windows keep the outer Bayer cells and agree across one-row bands" {
  for w in [2, 3, 4, 6, 8, 11, 17] {
    for h in [2, 5, 7, 8, 11, 18] {
      let input = photo(0, 0, 0, w~, h~)
      let result = denoise(input)
      let bands = filter_frame(Frame::new(input), 1.0, 1)
      assert_eq(result.to_le_bytes(), bands.to_le_bytes())
      // The outer cells have no full patch. No neighbor may update them.
      for y in 0..<h {
        for x in 0..<w {
          if x < 2 || x / 2 >= w / 2 - 1 || y < 2 || y / 2 >= h / 2 - 1 {
            let i = y * w + x
            assert_eq(
              result.samples[i].to_int(),
              input.samples[i].to_int() * 15,
            )
          }
        }
      }
    }
  }
}

///|
test "denoised DNG contains calibrated filtered samples and a fresh digest" {
  let input = sensor(139, 149)
  let raw = photo(0, 0, 0, w=139, h=149)
  let source = @write.replace(input, raw.data, black=[64.0], white=[4369.0], noise_profile=[
    0.000005, 0.000008,
  ])
  assert_eq(denoise_dng(source, strength=0.0), source)
  let image = denoise(@dng.decode(source), strength=0.8)
  let output = denoise_dng(source, strength=0.8)
  let read = @dng.decode(output)
  assert_eq(read.to_le_bytes(), image.to_le_bytes())
  assert_eq(read.meta.black, image.meta.black)
  assert_eq(read.meta.white, image.meta.white)
  assert_true(read.meta.hints.noise_profile.is_empty())
  let checks = @dng.verify_digests(output)
  assert_true(!checks.is_empty() && checks.all(d => d.matches))
}

///|
test "noise estimation keeps the quantization floor with only seven levels above black" {
  let source = sensor(16, 16, profile=false)
  let raw = @dng.decode(source)
  raw.samples.fill(3)
  let image = @dng.decode(
    @write.replace(source, raw.data, black=[0.0], white=[7.0]),
  )
  let noise = Frame::new(image).noise[0]
  assert_true((noise.read - 1.0 / (7.0 * 7.0 * 12.0)).abs() < 1.0e-15)
  assert_eq(denoise(image).to_le_bytes(), merge([image, image]).to_le_bytes())
}
