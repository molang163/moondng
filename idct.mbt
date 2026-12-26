// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
const IDCT_BIAS : Int32 = 1 << 28

///|
#inline
fn idct_descale(x : Double, inv : Double) -> Double {
  ((x * inv).to_int() - IDCT_BIAS).to_double()
}

///|
// Two separable 8-point inverse transforms, T.81 A.3.3. Write transposed
// so the second pass can read columns again. Integer products and sums
// are exact in Double on all backends, including JS. With 8-bit
// quantizers, 11-bit coefficients and a row 1-norm <= 61,214, the
// largest second-pass sum is < 2^39.
fn idct_pass(
  src : FixedArray[Double],
  dst : FixedArray[Double],
  last : Bool,
) -> Unit {
  // The first pass keeps two fractional bits. The second also divides
  // by 8 for the normalization of the two cosine transforms.
  // A positive bias turns truncation into floor, including negative
  // half-way cases. Even a signed 16-bit coefficient times 255 yields
  // |pass 1| < 2^28 (61214 * 32768 * 255 / 2048), pass 2 is smaller.
  // The biased numerator stays below 2^47 and both scales are binary.
  let scale = if last { 262144.0 } else { 2048.0 }
  let inv = 1.0 / scale
  let bias = (IDCT_BIAS.to_double() + 0.5) * scale
  for i in 0..<8 {
    let j = i * 8
    let x0 = src[i]
    let x1 = src[i + 8]
    let x2 = src[i + 16]
    let x3 = src[i + 24]
    let x4 = src[i + 32]
    let x5 = src[i + 40]
    let x6 = src[i + 48]
    let x7 = src[i + 56]
    if x1 == 0.0 &&
      x2 == 0.0 &&
      x3 == 0.0 &&
      x4 == 0.0 &&
      x5 == 0.0 &&
      x6 == 0.0 &&
      x7 == 0.0 {
      let value = if last {
        ((x0.to_int() + 16) >> 5).to_double()
      } else {
        x0 * 4.0
      }
      for k in j..<(j + 8) {
        dst[k] = value
      }
      continue
    }
    // c(k) = sqrt(2) cos(k pi / 16). Round each factor to 13
    // fractional bits before combining it, not each matrix entry.
    let sum = (x0 + x4) * 8192.0 + bias
    let diff = (x0 - x4) * 8192.0 + bias
    let rotation = 4433.0 * (x2 + x6)
    let u = rotation + 6270.0 * x2
    let v = rotation - 15137.0 * x6
    // The odd part is symmetric. Start with c(3) everywhere, then
    // add the pair corrections for c(5), c(7), -c(1), -c(5) and
    // finally the four diagonal terms.
    let common = 9633.0 * (x1 + x3 + x5 + x7)
    let a = -3196.0 * (x1 + x5)
    let b = -7373.0 * (x1 + x7)
    let c = -20995.0 * (x3 + x5)
    let d = -16069.0 * (x3 + x7)
    let p = common + a + b + 12299.0 * x1
    let q = common + c + d + 25172.0 * x3
    let r = common + a + c + 16819.0 * x5
    let s = common + b + d + 2446.0 * x7
    dst[j] = idct_descale(sum + u + p, inv)
    dst[j + 7] = idct_descale(sum + u - p, inv)
    dst[j + 1] = idct_descale(diff + v + q, inv)
    dst[j + 6] = idct_descale(diff + v - q, inv)
    dst[j + 2] = idct_descale(diff - v + r, inv)
    dst[j + 5] = idct_descale(diff - v - r, inv)
    dst[j + 3] = idct_descale(sum - u + s, inv)
    dst[j + 4] = idct_descale(sum - u - s, inv)
  }
}
