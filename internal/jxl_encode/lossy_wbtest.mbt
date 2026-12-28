// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "VarDCT preserves sample coordinates and RGB channel order" {
  for (w, h, c) in [(8, 8, 1), (16, 24, 3), (256, 8, 1), (8, 256, 3)] {
    let input = FixedArray::makei(w * h * c, i => {
      let x = i / c % w
      let y = i / c / w
      let r = x * 65535 / (w - 1)
      let g = y * 65535 / (h - 1)
      let b = 65535 - (r + g) / 2
      (match i % c {
        0 => r
        1 => g
        _ => b
      }).to_uint16()
    })
    for distance in [0.1, 0.5, 3.0] {
      let image = render_vardct(encode_lossy(input, w, h, c, distance), w, h, c)
      let mut error = 0.0
      for i in 0..<input.length() {
        let code = @jxl.sample_f32_to_u16(image[i])
        let d = (code - input[i].to_int()).to_double() / 65535.0
        error += d * d
      }
      let rms = (error / input.length().to_double()).sqrt()
      assert_true(rms < 0.005 + 0.025 * distance)
    }
  }
}
