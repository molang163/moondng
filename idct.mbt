// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Two separable 8-point inverse transforms, T.81 A.3.3. Write transposed
// so the second pass can read columns again. Integer products and sums
// are exact in Double on all backends, including JS. Even with 16-bit
// quantizers, 11-bit coefficients and a row 1-norm <= 61,214, the
// largest second-pass sum is < 2^47.
fn idct_pass(
  src : FixedArray[Double],
  dst : FixedArray[Double],
  last : Bool,
) -> Unit {
  // The first pass keeps two fractional bits. The second also divides
  // by 8 for the normalization of the two cosine transforms.
  let scale = if last { 262144.0 } else { 2048.0 }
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
      let value = (x0 * 8192.0 / scale + 0.5).floor()
      for k in j..<(j + 8) {
        dst[k] = value
      }
      continue
    }
    // c(k) = sqrt(2) cos(k pi / 16). Round each factor to 13
    // fractional bits before combining it, not each matrix entry.
    let sum = (x0 + x4) * 8192.0 + scale * 0.5
    let diff = (x0 - x4) * 8192.0 + scale * 0.5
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
    dst[j] = ((sum + u + p) / scale).floor()
    dst[j + 7] = ((sum + u - p) / scale).floor()
    dst[j + 1] = ((diff + v + q) / scale).floor()
    dst[j + 6] = ((diff + v - q) / scale).floor()
    dst[j + 2] = ((diff - v + r) / scale).floor()
    dst[j + 5] = ((diff - v - r) / scale).floor()
    dst[j + 3] = ((sum - u + s) / scale).floor()
    dst[j + 4] = ((sum - u - s) / scale).floor()
  }
}
