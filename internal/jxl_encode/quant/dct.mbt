// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0

///|
/// Arai, Agui and Nakajima's scaled DCT, as in edit/jpeg.mbt. The first
/// pass writes each transformed row down a column (step = 8). The
/// second keeps each row in place (step = 1). All inputs precede any store.
#inline
fn dct_line(
  src : FixedArray[Float],
  offset : Int32,
  d : FixedArray[Float],
  at : Int32,
  step : Int32,
) -> Unit {
  let v0 = src[offset]
  let v1 = src[offset + 1]
  let v2 = src[offset + 2]
  let v3 = src[offset + 3]
  let v4 = src[offset + 4]
  let v5 = src[offset + 5]
  let v6 = src[offset + 6]
  let v7 = src[offset + 7]
  let s0 = v0 + v7
  let s7 = v0 - v7
  let s1 = v1 + v6
  let s6 = v1 - v6
  let s2 = v2 + v5
  let s5 = v2 - v5
  let s3 = v3 + v4
  let s4 = v3 - v4
  let e0 = s0 + s3
  let e3 = s0 - s3
  let e1 = s1 + s2
  let e2 = s1 - s2
  d[at] = e0 + e1
  d[at + 4 * step] = e0 - e1
  let z = (e2 + e3) * 0.70710677F
  d[at + 2 * step] = e3 + z
  d[at + 6 * step] = e3 - z
  let o0 = s4 + s5
  let o1 = s5 + s6
  let o2 = s6 + s7
  let z5 = (o0 - o2) * 0.38268343F
  let z2 = 0.5411961F * o0 + z5
  let z4 = 1.306563F * o2 + z5
  let z3 = o1 * 0.70710677F
  let a = s7 + z3
  let b = s7 - z3
  d[at + 5 * step] = b + z2
  d[at + 3 * step] = b - z2
  d[at + step] = a + z4
  d[at + 7 * step] = a - z4
}

///|
/// Output offset u * 8 + v for horizontal frequency u and vertical v.
/// The quantization weights absorb both axes' normalization.
fn dct(src : FixedArray[Float], out : FixedArray[Float]) -> Unit {
  for y in 0..<8 {
    dct_line(src, 8 * y, out, y, 8)
  }
  for u in 0..<8 {
    dct_line(out, 8 * u, out, 8 * u, 1)
  }
}
