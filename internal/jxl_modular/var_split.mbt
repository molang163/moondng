// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Orthonormal AFV basis at binary32 precision (I.9.8).
let afv_basis : FixedArray[Float] = [
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.25F,
  0.87690294F,
  0.2206518F,
  -0.1014005F,
  -0.1014005F,
  0.2206518F,
  -0.1014005F,
  -0.1014005F,
  -0.1014005F,
  -0.1014005F,
  -0.1014005F,
  -0.1014005F,
  -0.1014005F,
  -0.1014005F,
  -0.1014005F,
  -0.1014005F,
  -0.1014005F,
  0.0F,
  0.0F,
  0.40670076F,
  0.44444817F,
  0.0F,
  0.0F,
  0.195744F,
  0.29291F,
  -0.40670076F,
  -0.195744F,
  0.0F,
  0.11379074F,
  -0.44444817F,
  -0.29291F,
  -0.11379074F,
  0.0F,
  0.0F,
  0.0F,
  -0.21255748F,
  0.3085497F,
  0.0F,
  0.47067022F,
  -0.16212052F,
  0.0F,
  -0.21255748F,
  -0.16212052F,
  -0.47067022F,
  -0.14642918F,
  0.3085497F,
  0.0F,
  -0.14642918F,
  0.42511496F,
  0.0F,
  -0.70710677F,
  0.0F,
  0.0F,
  0.70710677F,
  0.0F,
  0.0F,
  0.0F,
  0.0F,
  0.0F,
  0.0F,
  0.0F,
  0.0F,
  0.0F,
  0.0F,
  0.0F,
  -0.41053775F,
  0.6235485F,
  -0.06435072F,
  -0.06435072F,
  0.6235485F,
  -0.06435072F,
  -0.06435072F,
  -0.06435072F,
  -0.06435072F,
  -0.06435072F,
  -0.06435072F,
  -0.06435072F,
  -0.06435072F,
  -0.06435072F,
  -0.06435072F,
  -0.06435072F,
  0.0F,
  0.0F,
  -0.45175567F,
  0.15854503F,
  0.0F,
  -0.040385153F,
  0.0074182265F,
  0.39351034F,
  -0.45175567F,
  0.0074182265F,
  0.11074166F,
  0.08298163F,
  0.15854503F,
  0.39351034F,
  0.08298163F,
  -0.45175567F,
  0.0F,
  0.0F,
  -0.30468476F,
  0.51126164F,
  0.0F,
  0.0F,
  -0.29048014F,
  -0.06578702F,
  0.30468476F,
  0.29048014F,
  0.0F,
  -0.23889774F,
  -0.51126164F,
  0.06578702F,
  0.23889774F,
  0.0F,
  0.0F,
  0.0F,
  0.30179295F,
  0.25792363F,
  0.0F,
  0.1627234F,
  0.095200226F,
  0.0F,
  0.30179295F,
  0.095200226F,
  -0.1627234F,
  -0.35312384F,
  0.25792363F,
  0.0F,
  -0.35312384F,
  -0.6035859F,
  0.0F,
  0.0F,
  0.4082483F,
  0.0F,
  0.0F,
  0.0F,
  0.0F,
  -0.4082483F,
  -0.4082483F,
  0.0F,
  0.0F,
  -0.4082483F,
  0.0F,
  0.4082483F,
  0.4082483F,
  0.0F,
  0.0F,
  0.0F,
  0.1747867F,
  0.08126112F,
  0.0F,
  0.0F,
  -0.3675398F,
  -0.30788222F,
  -0.1747867F,
  0.3675398F,
  0.0F,
  0.4826689F,
  -0.08126112F,
  0.30788222F,
  -0.4826689F,
  0.0F,
  0.0F,
  0.0F,
  -0.21105601F,
  0.1856718F,
  0.0F,
  0.0F,
  0.4921586F,
  -0.38525015F,
  0.21105601F,
  -0.4921586F,
  0.0F,
  0.17419413F,
  -0.1856718F,
  0.38525015F,
  -0.17419413F,
  0.0F,
  0.0F,
  0.0F,
  -0.14266084F,
  -0.34164467F,
  0.0F,
  0.73674977F,
  0.24627107F,
  -0.08574019F,
  -0.14266084F,
  0.24627107F,
  0.14883399F,
  -0.047686804F,
  -0.34164467F,
  -0.08574019F,
  -0.047686804F,
  -0.14266084F,
  0.0F,
  0.0F,
  -0.1381354F,
  0.33022827F,
  0.0F,
  0.08755115F,
  -0.079467066F,
  -0.46133748F,
  -0.1381354F,
  -0.079467066F,
  0.49724647F,
  0.12538059F,
  0.33022827F,
  -0.46133748F,
  0.12538059F,
  -0.1381354F,
  0.0F,
  0.0F,
  -0.17437603F,
  0.07027907F,
  0.0F,
  -0.29210266F,
  0.36238173F,
  0.0F,
  -0.17437603F,
  0.36238173F,
  0.29210266F,
  -0.4326608F,
  0.07027907F,
  0.0F,
  -0.4326608F,
  0.34875205F,
  0.0F,
  0.0F,
  0.11354987F,
  -0.074175045F,
  0.0F,
  0.19402893F,
  -0.4351905F,
  0.21918684F,
  0.11354987F,
  -0.4351905F,
  0.55504435F,
  -0.25468278F,
  -0.074175045F,
  0.21918684F,
  -0.25468278F,
  0.11354987F,
]

///|
// Expand one level of the 2x2 hierarchy in the top left corner.
// The three detail coefficients are stored as separate quadrants.
fn split_dc(
  a : FixedArray[Float],
  tmp : FixedArray[Float],
  side : Int32,
) -> Unit {
  let n = side >> 1
  for y in 0..<n {
    for x in 0..<n {
      let i = 8 * y + x
      let base = a[i]
      let detail = a[i + n * 9]
      let v = a[i + n]
      let h = a[i + 8 * n]
      let j = 2 * i
      tmp[j] = base + v + h + detail
      tmp[j + 1] = base + v - h - detail
      tmp[j + 8] = base - v + h - detail
      tmp[j + 9] = base - v - h + detail
    }
  }
  for y in 0..<side {
    for x in 0..<side {
      a[8 * y + x] = tmp[8 * y + x]
    }
  }
}

///|
fn residual_quarter(
  a : FixedArray[Float],
  first : Int32,
  out : FixedArray[Float],
  at : Int32,
  row : Int32,
) -> Unit {
  let mut sum = 0.0F
  for i in 1..<16 {
    sum += a[first + (i >> 2) * 16 + (i & 3) * 2]
  }
  let center = a[first] - sum * 0.0625F
  for y in 0..<4 {
    for x in 0..<4 {
      out[at + y * row + x] = center + a[first + 16 * y + 2 * x]
    }
  }
  out[at] = center + a[first + 18]
  out[at + row + 1] = center
}

///|
fn split_transform(
  kind : Int32,
  a : FixedArray[Float],
  part : FixedArray[Float],
  tmp : FixedArray[Float],
  out : FixedArray[Float],
  at : Int32,
  row : Int32,
) -> Unit {
  if kind <= 3 {
    split_dc(a, tmp, 2)
    if kind == 2 {
      split_dc(a, tmp, 4)
      split_dc(a, tmp, 8)
      for y in 0..<8 {
        for x in 0..<8 {
          out[at + y * row + x] = a[8 * y + x]
        }
      }
      return
    }
    for i in 0..<4 {
      let first = (i >> 1) * 8 + (i & 1)
      let dst = at + 4 * ((i >> 1) * row + (i & 1))
      if kind == 1 {
        residual_quarter(a, first, out, dst, row)
      } else {
        for j in 0..<16 {
          part[j] = a[first + 16 * (j >> 2) + 2 * (j & 3)]
        }
        idct_rect(part, tmp, 4, 4, out, dst, row)
      }
    }
    return
  }
  if kind <= 13 {
    let horizontal = kind == 12
    for i in 0..<2 {
      for j in 0..<32 {
        part[j] = a[16 * (j >> 3) + 8 * i + (j & 7)]
      }
      part[0] = if i == 0 { a[0] + a[8] } else { a[0] - a[8] }
      if horizontal {
        idct_rect(part, tmp, 8, 4, out, at + 4 * i * row, row)
      } else {
        idct_rect(part, tmp, 4, 8, out, at + 4 * i, row)
      }
    }
    return
  }
  let right = (kind & 1) != 0
  let bottom = kind >= 16
  // One quadrant is reconstructed with AFV. The other quadrant and
  // the opposite half use ordinary interleaved DCT coefficients.
  for i in 1..<16 {
    part[i] = a[16 * (i >> 2) + 2 * (i & 3)]
  }
  part[0] = 4.0F * (a[0] + a[8] + a[1])
  for k in 0..<16 {
    let mut dot = 0.0F
    for j in 0..<16 {
      dot += part[j] * afv_basis[16 * j + k]
    }
    let x = if right { 7 - (k & 3) } else { k & 3 }
    let y = if bottom { 7 - (k >> 2) } else { k >> 2 }
    out[at + y * row + x] = dot
  }
  for i in 1..<16 {
    part[i] = a[16 * (i >> 2) + 2 * (i & 3) + 1]
  }
  part[0] = a[0] + a[8] - a[1]
  let quarter = at +
    (if right { 0 } else { 4 }) +
    (if bottom { 4 * row } else { 0 })
  idct_rect(part, tmp, 4, 4, out, quarter, row)
  for i in 1..<32 {
    part[i] = a[16 * (i >> 3) + 8 + (i & 7)]
  }
  part[0] = a[0] - a[8]
  idct_rect(part, tmp, 8, 4, out, if bottom { at } else { at + 4 * row }, row)
}
