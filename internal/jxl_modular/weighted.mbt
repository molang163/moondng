// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Weighted prediction works in eighths. Keep the signed error of the
// combined estimate and four absolute whole-sample errors per position.
// For each component the neighbourhood is NW, N, NE, W and WW. The
// right-edge update for W is counted at N and at the repeated NE.
priv struct Weighted {
  errors : FixedArray[Int32]
}

///|
fn Weighted::new(width : Int32) -> Weighted {
  { errors: FixedArray::make(width * 10, 0), }
}

///|
let reciprocal : FixedArray[Int32] = FixedArray::makei(64, i => {
  16777216 / (i + 1)
})

///|
#inline
fn confidence(error : Int32, weight : Int32) -> Int32 {
  let shift = (26 - (error + 1).clz()).max(0)
  4 + ((weight * reciprocal[error >> shift]) >> shift)
}

///|
#inline
fn weighted_mean(
  p0 : Int32,
  p1 : Int32,
  p2 : Int32,
  p3 : Int32,
  a : Int32,
  b : Int32,
  c : Int32,
  d : Int32,
) -> Int32 {
  // Normalize to a sum below 32, dropping low bits independently.
  let shift = 27 - (a + b + c + d).clz()
  let a = a >> shift
  let b = b >> shift
  let c = c >> shift
  let d = d >> shift
  let total = a + b + c + d
  let sum = a * p0 + b * p1 + c * p2 + d * p3 + (total >> 1) - 1
  ((sum.to_int64() * reciprocal[total - 1].to_int64()) >> 24).to_int()
}

///|
#inline
fn strongest(a : Int32, b : Int32) -> Int32 {
  if a.abs() >= b.abs() {
    a
  } else {
    b
  }
}

///|
fn Model::weighted_context(self : Model, error : Int32) -> Int32 {
  let mut i = 0
  while i < self.nodes.length() {
    match self.nodes[i] {
      Split(_, split, child) =>
        i = if error > split { child } else { child + 1 }
      Leaf(ctx, _, _, _) => return ctx
    }
  }
  0
}

///|
fn Weighted::plane(
  self : Weighted,
  symbols : Symbols,
  model : Model,
  fixed : Int32,
  w : Int32,
  h : Int32,
  dst : FixedArray[Int32],
  base : Int32,
) -> Unit raise DecodeError {
  let errors = self.errors
  let weight = FixedArray::make(4, 0)
  for y in 0..<h {
    let row = base + y * w
    let line = (y & 1) * (w * 5)
    let above = 5 * w - line
    let mut west = if y == 0 { 0 } else { dst[row - w] << 3 }
    let mut ew = 0
    for x in 0..<w {
      let here = line + 5 * x
      let n = above + 5 * x
      let nw = if x == 0 { n } else { n - 5 }
      let ne = if x + 1 == w { n } else { n + 5 }
      let north = if y == 0 { west } else { dst[row + x - w] << 3 }
      let right = if y == 0 || x + 1 == w {
        north
      } else {
        dst[row + x - w + 1] << 3
      }
      let en = if y == 0 { 0 } else { errors[n] }
      let enw = if y == 0 { 0 } else { errors[nw] }
      let ene = if y == 0 { 0 } else { errors[ne] }
      let ctx = if fixed >= 0 {
        fixed
      } else {
        model.weighted_context(
          strongest(strongest(ew, en), strongest(enw, ene)),
        )
      }
      let p0 = west + right - north
      let p1 = north - (((ew + en + ene) * 16) >> 5)
      let p2 = west - (((ew + en + enw) * 10) >> 5)
      let p3 = north - (((enw + en + ene) * 7) >> 5)
      for k in 1..<=4 {
        let mut s = if y == 0 {
          0
        } else {
          errors[nw + k] + errors[n + k] + errors[ne + k]
        }
        if x > 0 {
          s += errors[here - 5 + k]
          if x + 1 == w {
            s += errors[here - 5 + k]
          }
        }
        if x > 1 {
          s += errors[here - 10 + k]
        }
        weight[k - 1] = confidence(s, if k == 1 { 13 } else { 12 })
      }
      let estimate = weighted_mean(
        p0,
        p1,
        p2,
        p3,
        weight[0],
        weight[1],
        weight[2],
        weight[3],
      )
      let raw = if ((en ^ ew) | (en ^ enw)) <= 0 {
        estimate.clamp(
          min=west.min(north).min(right),
          max=west.max(north).max(right),
        )
      } else {
        estimate
      }
      // Bounding the correction bounds the next signed error in eighths,
      // including the extra three bits used by the weighted predictors.
      let packed = symbols.read(ctx)
      guard packed < 1048576 else { raise LimitExceeded("weighted residual") }
      let sample = ((raw + 3) >> 3) + unpack_signed(packed)
      guard sample >= -131071 && sample <= 131071 else {
        raise LimitExceeded("weighted sample")
      }
      dst[row + x] = sample
      west = sample << 3
      ew = raw - west
      errors[here] = ew
      errors[here + 1] = ((p0 - west).abs() + 3) >> 3
      errors[here + 2] = ((p1 - west).abs() + 3) >> 3
      errors[here + 3] = ((p2 - west).abs() + 3) >> 3
      errors[here + 4] = ((p3 - west).abs() + 3) >> 3
    }
  }
}
