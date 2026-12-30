// Copyright (c) the JPEG XL Project Authors.
//
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file or at
// https://developers.google.com/open-source/licenses/bsd
//
// Copyright 2026 moondng contributors
// SPDX-License-Identifier: BSD-3-Clause
// See NOTICE for the full BSD license and disclaimer.
// Adapted from libjxl-tiny encoder/enc_frame.cc, enc_group.cc and
// quant_weights.{h,cc}. Restricted to 8x8 transforms and default matrices.

///|
/// Blocks are in raster order. Each has one AC multiplier in quant and
/// three groups of 64 signed coefficients in coeffs (X, Y, B minus Y).
pub struct Quantized {
  global_scale : Int32
  quant_dc : Int32
  x_qm_scale : Int32
  b_qm_scale : Int32
  quant : FixedArray[Int32]
  coeffs : FixedArray[Int32]
}

///|
/// Derive JPEG XL's default DCT8 weights from the six radial bands.
/// Include the normalization that was skipped by the scaled AAN DCT.
fn weights(first : Double, divisors : FixedArray[Double]) -> FixedArray[Float] {
  let scale = FixedArray::makei(8, i => {
    if i == 0 {
      1.0
    } else {
      2.0.sqrt() * @math.cos(@math.PI * i.to_double() / 16.0)
    }
  })
  let bands = FixedArray::make(6, first)
  for i in 0..<5 {
    bands[i + 1] = bands[i] / divisors[i]
  }
  FixedArray::makei(64, i => {
    let u = i >> 3
    let v = i & 7
    let radius = (u * u + v * v).to_double().sqrt() *
      5.0 /
      (7.0 * (2.0.sqrt() + 1.0e-6))
    let band = radius.to_int()
    let ac = bands[band] * @math.pow(divisors[band], band.to_double() - radius)
    Float::from_double(ac / (64.0 * scale[u] * scale[v]))
  })
}

///|
let x_weights : FixedArray[Float] = weights(3150.0, [1.0, 1.4, 1.4, 1.4, 3.0])

///|
let y_weights : FixedArray[Float] = weights(560.0, [1.0, 1.3, 1.3, 1.3, 1.3])

///|
let b_weights : FixedArray[Float] = weights(512.0, [3.0, 2.0, 1.0, 2.0, 3.0])

///|
/// The threshold for suppressing small AC coefficients varies by quadrant.
fn thresholds(
  low : Float,
  high : Float,
  both : Float,
  base~ : Float = 0.58,
) -> FixedArray[Float] {
  FixedArray::makei(64, i => {
    match i & 36 {
      0 => base
      4 => low
      32 => high
      _ => both
    }
  })
}

///|
let x_thresholds : FixedArray[Float] = thresholds(0.8, 0.8, 0.8, base=0.7)

///|
let y_thresholds : FixedArray[Float] = thresholds(0.635, 0.66, 0.70)

///|
let b_thresholds : FixedArray[Float] = thresholds(0.75, 0.75, 0.75)

///|
#inline
fn quantize_value(v : Float, threshold : Float) -> Int32 {
  if v.abs() < threshold {
    0
  } else if v < 0.0F {
    (v - 0.5F).to_int()
  } else {
    (v + 0.5F).to_int()
  }
}

///|
/// Encode one tile of 16-bit sRGB codes, either gray or interleaved RGB.
/// Both dimensions are multiples of eight. Distance is in [0.1, 3].
/// For a partial CFA tile, active is the half-open (left, top, right, bottom).
pub fn quantize(
  data : FixedArray[UInt16],
  width : Int32,
  height : Int32,
  planes : Int32,
  distance : Double,
  span~ : Double = 1.0,
  active? : (Int32, Int32, Int32, Int32),
) -> Quantized {
  let gray = planes == 1
  // Calibrated on the SDK's companded 16-bit inputs. These fixed DCT8
  // groups do not have the adaptive transform or restoration filters
  // of the full encoder. Gray also has no chroma masking.
  // When the linear signal occupies only a small part of the range,
  // lifting the exposure makes noise in those shadows much more visible.
  let step = distance * (if gray { 0.325 } else { 0.50 + 0.28 * span })
  let effective = step.min(2.9 * @math.pow(step / 2.9, 0.57))
  let dc = (if gray { 1.12 } else { 1.92 }) / effective
  let global_scale = (65536.0 * 0.8 / (step * 5.0))
    .min(dc * 4096.0 * 1.6)
    .min(32768.0)
    .to_int()
  let scale = global_scale.to_double() / 65536.0
  let quant_dc = (dc / scale + 0.5).to_int()
  let dc_scale = Float::from_double(scale * quant_dc.to_double() / 64.0)
  // Camera colour matrices amplify errors in chroma much more than
  // those shared by all three planes. JPEG XL scales X and B separately.
  let x_qm_scale = if gray { 3 } else { 7 }
  let b_qm_scale = if gray { 2 } else { 6 }
  let x_mul = Float::from_double(@math.pow(1.25, (x_qm_scale - 2).to_double()))
  let b_mul = Float::from_double(@math.pow(1.25, (b_qm_scale - 2).to_double()))
  let target = 0.8294 / (step * scale)
  // Luma masking underestimates the cost of errors across saturated
  // colour edges, which the inverse scene curve amplifies near white.
  let floor = if gray { 1 } else { (target * 0.75 + 0.5).to_int() }
  let n = width * height / 64
  let quant = FixedArray::make(n, 0)
  let coeffs = FixedArray::make(192 * n, 0)
  let x = FixedArray::make(64, 0.0F)
  let y = FixedArray::make(64, 0.0F)
  let b = FixedArray::make(64, 0.0F)
  let freq = FixedArray::make(64, 0.0F)
  for by in 0..<(height / 8) {
    for bx in 0..<(width / 8) {
      let block = by * (width / 8) + bx
      let at = block * 192
      let base = (by * width + bx) * 8 * planes
      to_xyb(data, base, width * planes, gray, x, y, b)
      dct(y, freq)
      // The sharp step into optical black is not texture masking. Keep
      // nominal AC precision in blocks straddling it to avoid ringing.
      let crosses = if active is Some((left, top, right, bottom)) {
        let w = right.min(bx * 8 + 8) - left.max(bx * 8)
        let h = bottom.min(by * 8 + 8) - top.max(by * 8)
        w > 0 && h > 0 && (w < 8 || h < 8)
      } else {
        false
      }
      let local_floor = if crosses { (target + 0.5).to_int() } else { floor }
      let q = adaptive_quant(y, freq[0] / 64.0F, target).max(local_floor)
      quant[block] = q
      let ac = Float::from_double(scale * q.to_double())
      coeffs[at + 64] = quantize_value(freq[0] * (512.0F * dc_scale), 0.5F)
      for i in 1..<64 {
        coeffs[at + 64 + i] = quantize_value(
          freq[i] * y_weights[i] * ac,
          if gray {
            y_thresholds[i]
          } else {
            0.8F
          },
        )
      }
      if !gray {
        dct(x, freq)
        coeffs[at] = quantize_value(freq[0] * (4096.0F * dc_scale), 0.5F)
        let x_ac = ac * x_mul
        for i in 1..<64 {
          coeffs[at + i] = quantize_value(
            freq[i] * x_weights[i] * x_ac,
            x_thresholds[i],
          )
        }
        // Quantize B - Y before adding any luma quantization noise.
        // The decoder's default correlation adds reconstructed Y back,
        // so small luma errors remain neutral instead of tinting edges.
        for i in 0..<64 {
          b[i] -= y[i]
        }
        dct(b, freq)
        coeffs[at + 128] = quantize_value(freq[0] * (256.0F * dc_scale), 0.5F)
        let b_ac = ac * b_mul
        for i in 1..<64 {
          coeffs[at + 128 + i] = quantize_value(
            freq[i] * b_weights[i] * b_ac,
            b_thresholds[i],
          )
        }
      }
    }
  }
  { global_scale, quant_dc, x_qm_scale, b_qm_scale, quant, coeffs, }
}
