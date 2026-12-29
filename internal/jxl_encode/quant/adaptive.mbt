// Copyright (c) the JPEG XL Project Authors.
//
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file or at
// https://developers.google.com/open-source/licenses/bsd
//
// Copyright 2026 moondng contributors
// SPDX-License-Identifier: BSD-3-Clause
// See NOTICE for the full BSD license and disclaimer.
// Adapted from libjxl-tiny encoder/enc_adaptive_quantization.cc.

///|
/// Ratio of derivatives of the perceptual and opsin transfer functions.
fn gamma_ratio(v : Float) -> Float {
  (119.52369F * v * v + 0.01F) / (156.68457F * v * v * v + 4.963732F)
}

///|
/// Estimate masking locally so we can transform and discard one block at a
/// time. A linear ramp has no interior Laplacian and retains fine quantization.
/// The second term measures contrast even for sharp, isolated edges.
fn adaptive_quant(
  y : FixedArray[Float],
  mean : Float,
  target : Double,
) -> Int32 {
  let gamma = 1.0F / gamma_ratio(mean + 0.019F)
  let mut activity = 0.0F
  let mut contrast = 0.0F
  for row in 1..<7 {
    for col in 1..<7 {
      let i = row * 8 + col
      let avg = (y[i - 1] + y[i + 1] + y[i - 8] + y[i + 8]) * 0.25F
      let diff = (y[i] - avg) * gamma
      activity += (26.48147F + 145433.0F * diff * diff).sqrt()
      contrast += (y[i] - y[i + 1]).abs() + (y[i] - y[i + 8]).abs()
    }
  }
  let v = activity * (0.74760422F / 36.0F)
  let mask = -0.74174993F +
    12.906028F / (v + 305.04036F) +
    5.0220313F / (v * v + 2.192574F) +
    3.2353258F / (v * v + 0.5481435F)
  let log_scale = (mask - contrast * (2.0052193F / 72.0F)).to_double() -
    0.15526878 * @math.ln(gamma_ratio(mean + 0.16F).to_double())
  (target * @math.exp(log_scale) + 0.5).to_int().clamp(min=1, max=256)
}
