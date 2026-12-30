// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0

///|
test "scaled DCT8 and default matrices roundtrip through the decoder" {
  let tables = @vardct.DequantMatrixSet::parse(
    @bitstream.Bitstream::new(b"\x01"),
    @vardct.DequantMatrixSetParams::new(0, 0, None, None),
  )
  let samples = FixedArray::makei(64, i => {
    Float::from_int((17 * i * i + 43 * i + 3) % 131) / 130.0F
  })
  let freq = FixedArray::make(64, 0.0F)
  dct(samples, freq)
  for c, matrix in [x_weights, y_weights, b_weights] {
    let decode = tables.get(c, Dct8)
    let recovered = FixedArray::makei(64, i => {
      let t = i % 8 * 8 + i / 8
      freq[t] * matrix[t] * decode[i]
    })
    @vardct.dct_2d(@grid.SubGrid::from_buf(recovered, 0, 8, 8, 8), Inverse)
    for i in 0..<64 {
      assert_true((recovered[i] - samples[i]).abs() < 0.000005F)
    }
  }
}

///|
test "forward sRGB and XYB invert with the decoder's default opsin matrix" {
  let input = FixedArray::makei(192, i => {
    (match i {
      0 | 1 | 2 => 0
      3 | 4 | 5 | 6 | 10 | 14 => 65535
      7 | 8 | 9 | 11 | 12 | 13 => 0
      _ => (i * 27397) & 65535
    }).to_uint16()
  })
  let x = FixedArray::make(64, 0.0F)
  let y = FixedArray::make(64, 0.0F)
  let b = FixedArray::make(64, 0.0F)
  to_xyb(input, 0, 24, false, x, y, b)
  let oim = @image.OpsinInverseMatrix::default()
  let bias = @color.XybBias::new(oim.opsin_bias)
  for i in 0..<64 {
    let @color.MixedLms(l, m, s) = bias.mixed_lms(x[i], y[i], b[i])
    for c in 0..<3 {
      let row = oim.inv_mat[c]
      let actual = row[0] * l + row[1] * m + row[2] * s
      let code = input[3 * i + c].to_int().to_double() / 65535.0
      let expected = if code <= 0.04045 {
        code / 12.92
      } else {
        @math.pow((code + 0.055) / 1.055, 2.4)
      }
      assert_true((actual.to_double() - expected).abs() < 0.00002)
    }
  }
}

///|
test "only a block crossing the active boundary needs the precision floor" {
  let samples = FixedArray::makei(24 * 16, i => {
    (if i % 8 < 4 { 0 } else { 65535 }).to_uint16()
  })
  let all = quantize(samples, 24, 16, 1, 0.2)
  let aligned = quantize(samples, 24, 16, 1, 0.2, active=(8, 8, 24, 16))
  let partial = quantize(samples, 24, 16, 1, 0.2, active=(12, 8, 24, 16))
  for i in 0..<6 {
    assert_eq(aligned.quant[i], all.quant[i])
    if i == 4 {
      assert_true(partial.quant[i] > all.quant[i])
    } else {
      assert_eq(partial.quant[i], all.quant[i])
    }
  }
}

///|
test "gray has no chroma and frequencies are transposed in raster-order blocks" {
  let samples = FixedArray::makei(16 * 16, i => {
    let x = i % 16
    let y = i / 16
    (if y < 8 {
      if x < 8 {
        0
      } else {
        65535
      }
    } else if x < 8 {
      x * 9000
    } else {
      (y - 8) * 9000
    }).to_uint16()
  })
  let tile = quantize(samples, 16, 16, 1, 0.2)
  assert_eq(tile.quant.length(), 4)
  assert_eq(tile.coeffs.length(), 4 * 192)
  for i in 0..<tile.coeffs.length() {
    if i % 192 / 64 != 1 {
      assert_eq(tile.coeffs[i], 0)
    }
  }
  assert_eq(tile.coeffs[64], 0)
  assert_true(tile.coeffs[192 + 64] > 0)
  assert_true(tile.coeffs[2 * 192 + 64 + 8] < 0)
  assert_eq(tile.coeffs[2 * 192 + 64 + 1], 0)
  assert_true(tile.coeffs[3 * 192 + 64 + 1] < 0)
  assert_eq(tile.coeffs[3 * 192 + 64 + 8], 0)
}

///|
test "masking reduces the AC multiplier in textured areas" {
  let samples = FixedArray::makei(16 * 8, i => {
    (if i % 16 < 8 {
      32768
    } else if (i + i / 16) % 2 == 0 {
      29491
    } else {
      36045
    }).to_uint16()
  })
  for distance in [0.1, 0.2, 0.5, 1.0, 3.0] {
    let tile = quantize(samples, 16, 8, 1, distance)
    assert_true(tile.quant[0] > tile.quant[1])
    assert_true(tile.quant[1] >= 1 && tile.quant[0] <= 256)
  }
}

///|
test "RGB residuals reconstruct each coefficient to within one quantization step" {
  let samples = FixedArray::makei(192, i => {
    ((i * i * 77 + i * 3271) & 65535).to_uint16()
  })
  let xyb = FixedArray::makei(3, _ => FixedArray::make(64, 0.0F))
  to_xyb(samples, 0, 24, false, xyb[0], xyb[1], xyb[2])
  for plane in xyb {
    @vardct.dct_2d(@grid.SubGrid::from_buf(plane, 0, 8, 8, 8), Forward)
  }
  let oim = @image.OpsinInverseMatrix::default()
  let tables = @vardct.DequantMatrixSet::parse(
    @bitstream.Bitstream::new(b"\x01"),
    @vardct.DequantMatrixSetParams::new(0, 0, None, None),
  )
  let lf = @vardct.LfChannelDequantization::default()
  let dc_weights = [
    lf.m_x_lf_unscaled(),
    lf.m_y_lf_unscaled(),
    lf.m_b_lf_unscaled(),
  ]
  for span in [0.0, 0.5, 1.0] {
    for distance in [0.2, 0.5, 1.0, 3.0] {
      let tile = quantize(samples, 8, 8, 3, distance, span~)
      let hf : @vardct.HfDequant = {
        matrices: tables,
        global_scale: Float::from_int(tile.global_scale),
        qm_scale: [
          Float::from_double(@math.pow(0.8, (tile.x_qm_scale - 2).to_double())),
          1.0F,
          Float::from_double(@math.pow(0.8, (tile.b_qm_scale - 2).to_double())),
        ],
        bias: oim.quant_bias,
        bias_numerator: oim.quant_bias_numerator,
      }
      for c in 0..<3 {
        let weights = hf.weights(c, Dct8)
        let scale = hf.scale(c, tile.quant[0])
        for i in 0..<64 {
          let code = tile.coeffs[c * 64 + i % 8 * 8 + i / 8]
          let (step, residual) = if i == 0 {
            let step = dc_weights[c] *
              65536.0F /
              Float::from_int(tile.global_scale * tile.quant_dc)
            (step, Float::from_int(code) * step)
          } else {
            (weights[i] * scale, hf.coefficient(c, code, weights[i], scale))
          }
          let target = if c == 2 { xyb[2][i] - xyb[1][i] } else { xyb[c][i] }
          assert_true((residual - target).abs() < 0.8F * step)
        }
      }
    }
  }
}
