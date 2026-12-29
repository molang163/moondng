// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// The spacing of Double values near 1.5 * 2^52 is exactly one.
// Adding the offset rounds to an integer, subtracting it is exact.
// JPEG rounds ties towards +infinity. Nudge the integer numerator by
// 1/4 before scaling: a tie moves up, no other input crosses a tie.
// The largest first-pass numerator is 61214 * 16384 * 65535.
// The second pass stays below 2^50 even with 16-bit quantizers,
// so the extra two fractional bits are represented exactly.
#inline
fn idct_descale(x : Double, inv : Double) -> Double {
  let offset = 6755399441055744.0
  x * inv + offset - offset
}

///|
// Two separable 8-point inverse transforms, T.81 A.3.3. Write transposed
// so the second pass can read columns again. Integer products and sums
// are exact in Double on all backends, including JS. With 8-bit
// quantizers, 11-bit coefficients and a row 1-norm <= 61,214, the
// largest second-pass sum is < 2^39. With 12-bit samples the limits
// are 15-bit signed coefficients and 16-bit quantizers. The first
// pass uses one fractional bit, keeping the next sum below 2^50.
fn idct_pass(
  src : FixedArray[Double],
  dst : FixedArray[Double],
  last : Bool,
  wide~ : Bool = false,
) -> Unit {
  // The second pass also divides by 8 for the two cosine transforms.
  let fraction = if wide { 2.0 } else { 4.0 }
  let inv = if last { 1.0 / (65536.0 * fraction) } else { fraction / 8192.0 }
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
        idct_descale(x0 * 8192.0 + 0.25, inv)
      } else {
        x0 * fraction
      }
      for k in j..<(j + 8) {
        dst[k] = value
      }
      continue
    }
    // c(k) = sqrt(2) cos(k pi / 16). Round each factor to 13
    // fractional bits before combining it, not each matrix entry.
    let sum = (x0 + x4) * 8192.0 + 0.25
    let diff = (x0 - x4) * 8192.0 + 0.25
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

///|
// Up to zigzag index 5 only the first three rows and columns can be
// nonzero. Keep exactly the same 13-bit matrix and both rounding steps
// as idct_pass. The second pass reads only the three transposed rows.
fn idct_low_pass(
  src : FixedArray[Double],
  dst : FixedArray[Double],
  last : Bool,
) -> Unit {
  let inv = if last { 1.0 / 262144.0 } else { 1.0 / 2048.0 }
  let count = if last { 8 } else { 3 }
  for i in 0..<count {
    let j = i * 8
    let dc = src[i] * 8192.0 + 0.25
    let odd = src[i + 8]
    let even = src[i + 16]
    let u = 10703.0 * even
    let v = 4433.0 * even
    dst[j] = idct_descale(dc + u + 11363.0 * odd, inv)
    dst[j + 7] = idct_descale(dc + u - 11363.0 * odd, inv)
    dst[j + 1] = idct_descale(dc + v + 9633.0 * odd, inv)
    dst[j + 6] = idct_descale(dc + v - 9633.0 * odd, inv)
    dst[j + 2] = idct_descale(dc - v + 6437.0 * odd, inv)
    dst[j + 5] = idct_descale(dc - v - 6437.0 * odd, inv)
    dst[j + 3] = idct_descale(dc - u + 2260.0 * odd, inv)
    dst[j + 4] = idct_descale(dc - u - 2260.0 * odd, inv)
  }
}
