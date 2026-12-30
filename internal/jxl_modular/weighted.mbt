// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Weighted prediction works in eighths. Keep the signed error of the
// combined estimate and four absolute whole-sample errors per position.
// For each component the neighbourhood is NW, N, NE, W and WW. The
// right-edge update for W is counted at N and at the repeated NE.
#valtype
priv struct History {
  delta : Int32
  a : Int32
  b : Int32
  c : Int32
  d : Int32
}

///|
priv struct Weighted {
  errors : FixedArray[History]
}

///|
fn Weighted::new(width : Int32) -> Weighted {
  // Element zero stands in for missing west neighbours.
  let zero : History = { delta: 0, a: 0, b: 0, c: 0, d: 0, }
  { errors: FixedArray::make(width * 2 + 1, zero), }
}

///|
// H.5.1. Sharing the tree does not share the parameters of a group.
fn Reader::weights(self : Reader) -> FixedArray[Int32]? raise DecodeError {
  if self.flag() {
    return None
  }
  let params = FixedArray::make(11, 0)
  for i in 0..<11 {
    params[i] = self.take(if i < 7 { 5 } else { 4 })
  }
  Some(params)
}

///|
let reciprocal : FixedArray[Int32] = FixedArray::makei(64, i => {
  16777216 / (i + 1)
})

///|
#inline
fn predictor_weight(error : Int32, weight : Int32) -> Int32 {
  let shift = (26 - (error + 1).clz()).max(0)
  4 + ((weight * reciprocal[error >> shift]) >> shift)
}

///|
// Reuse exact fixed-point weights for small neighbourhood errors.
let common_weights : FixedArray[Int32] = FixedArray::makei(1024, i => {
  predictor_weight(i & 511, if i < 512 { 13 } else { 12 })
})

///|
#inline
fn confidence(error : Int32, weight : Int32) -> Int32 {
  if error < 512 {
    common_weights[error + (if weight == 13 { 0 } else { 512 })]
  } else {
    predictor_weight(error, weight)
  }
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
fn weighted_context(
  nodes : Array[Node],
  error : Int32,
  root~ : Int32 = 0,
) -> Int32 {
  let mut i = root
  while i < nodes.length() {
    match nodes[i] {
      Split(_, split, child) =>
        i = if error > split { child } else { child + 1 }
      Leaf(ctx, _, _, _) => return ctx
    }
  }
  0
}

///|
// For a compact property-15 tree the same integer range is visited
// repeatedly. Each endpoint also represents all errors beyond it.
// Store references to the existing histograms, never copies.
fn weighted_codes(
  nodes : Array[Node],
  code : EntropyCode,
) -> (Int32, FixedArray[FixedArray[Int32]]) {
  guard nodes[0] is Split(15, threshold, _) &&
    !code.ans.is_empty() &&
    code.min_run == 0 else {
    return (0, [])
  }
  for cfg in code.configs {
    guard cfg.split == 4 && cfg.msb == 2 && cfg.lsb == 0 else { return (0, []) }
  }
  let mut low = threshold
  let mut high = threshold
  for node in nodes {
    guard node is (Split(15, _, _) | Leaf(_, 6, 0, 1)) else { return (0, []) }
    if node is Split(_, split, _) {
      low = low.min(split)
      high = high.max(split)
    }
  }
  guard high.to_int64() - low.to_int64() <= 2046L else { return (0, []) }
  let tables = FixedArray::makei(high - low + 2, i => {
    let ctx = weighted_context(nodes, low + i)
    code.ans[code.contexts[ctx]]
  })
  (low, tables)
}

///|
fn Weighted::plane(
  self : Weighted,
  symbols : Symbols,
  model : Model,
  w : Int32,
  h : Int32,
  dst : FixedArray[Int32],
  base : Int32,
  root~ : Int32,
) -> Unit raise DecodeError {
  let fixed = match model.nodes[root] {
    Leaf(ctx, _, _, _) => ctx
    Split(_, _, _) => -1
  }
  let errors = self.errors
  let tables = model.error_codes
  let src = symbols.r.input
  let mut state = symbols.state
  let mut pos = symbols.r.bit
  for y in 0..<h {
    let row = base + y * w
    let line = 1 + (y & 1) * w
    let above = 2 + w - line
    let mut west = if y == 0 { 0 } else { dst[row - w] << 3 }
    let mut left = errors[0]
    let mut ww = left
    for x in 0..<w {
      let here = line + x
      let n = above + x
      let nw = if x == 0 { n } else { n - 1 }
      let ne = if x + 1 == w { n } else { n + 1 }
      let north = if y == 0 { west } else { dst[row + x - w] << 3 }
      let right = if y == 0 || x + 1 == w {
        north
      } else {
        dst[row + x - w + 1] << 3
      }
      // At y == 0 the previous row is still zero-initialized.
      let up = errors[n]
      let ul = errors[nw]
      let ur = errors[ne]
      let error = strongest(
        strongest(left.delta, up.delta),
        strongest(ul.delta, ur.delta),
      )
      let guess = forecast(
        west,
        north,
        right,
        ul,
        up,
        ur,
        left,
        ww,
        if x + 1 == w {
          1
        } else {
          0
        },
        None,
        0,
        0,
      )
      let raw = guess.delta
      // Bounding the correction bounds the next signed error in eighths,
      // including the extra three bits used by the weighted predictors.
      let packed = if tables.is_empty() {
        let ctx = if fixed >= 0 {
          fixed
        } else {
          weighted_context(model.nodes, error, root~)
        }
        symbols.read(ctx)
      } else {
        let index = (error - model.first_error).clamp(
          min=0,
          max=tables.length() - 1,
        )
        let slot = tables[index][state & 4095]
        let next = ans_step(state, slot)
        // The refill and the following HybridUint extension occupy at
        // most 33 bits together. Fetch them as a single word.
        let byte = pos >> 3
        let word = if byte <= src.length() - 8 {
          src.unsafe_read_uint64_le(byte)
        } else {
          tail_word(src, byte)
        }
        let bits = word >> (pos & 7)
        let refill = if next >= 0 && next < 65536 { 16 } else { 0 }
        state = (next << refill) | (bits.to_int() & ((1 << refill) - 1))
        pos += refill
        let token = slot & 255
        // Hybrid 4/2/0 keeps the leading two bits after the implicit one.
        if token < 16 {
          token
        } else {
          let n = (token >> 2) - 2
          guard n <= 17 else { raise Unsupported("wide weighted residual") }
          let extra = (bits >> refill).to_int() & ((1 << n) - 1)
          pos += n
          ((4 | (token & 3)) << n) | extra
        }
      }
      guard packed < 1048576 else {
        raise Unsupported("wide weighted residual")
      }
      let sample = ((raw + 3) >> 3) + unpack_signed(packed)
      guard sample >= -131071 && sample <= 131071 else {
        raise Unsupported("wide weighted sample")
      }
      dst[row + x] = sample
      west = sample << 3
      ww = left
      left = guess.record(west)
      errors[here] = left
    }
    guard pos <= src.length() * 8 else { raise Truncated("weighted row") }
  }
  if !tables.is_empty() {
    symbols.state = state
    symbols.r.bit = pos
  }
}

///|
// Both uniform and mixed trees must update H.5 even on samples whose
// selected leaf uses a different predictor.
#inline
fn forecast(
  west : Int32,
  north : Int32,
  right : Int32,
  ul : History,
  up : History,
  ur : History,
  left : History,
  ww : History,
  edge : Int32,
  weights : FixedArray[Int32]?,
  nw : Int32,
  nn : Int32,
) -> History {
  let en = up.delta
  let enw = ul.delta
  let ene = ur.delta
  let ew = left.delta
  let p0 = west + right - north
  let guess : History = if weights is Some(p) {
    let p1 = north - (((ew + en + ene) * p[0]) >> 5)
    let p2 = west - (((ew + en + enw) * p[1]) >> 5)
    let p3 = north -
      (
        (
          enw * p[2] +
          en * p[3] +
          ene * p[4] +
          (nn - north) * p[5] +
          (nw - west) * p[6]
        ) >>
        5
      )
    let estimate = weighted_mean(
      p0,
      p1,
      p2,
      p3,
      predictor_weight(ul.a + up.a + ur.a + (left.a << edge) + ww.a, p[7]),
      predictor_weight(ul.b + up.b + ur.b + (left.b << edge) + ww.b, p[8]),
      predictor_weight(ul.c + up.c + ur.c + (left.c << edge) + ww.c, p[9]),
      predictor_weight(ul.d + up.d + ur.d + (left.d << edge) + ww.d, p[10]),
    )
    { delta: estimate, a: p0, b: p1, c: p2, d: p3, }
  } else {
    let p1 = north - ((ew + en + ene) >> 1)
    let p2 = west - (((ew + en + enw) * 5) >> 4)
    let p3 = north - (((enw + en + ene) * 7) >> 5)
    let estimate = weighted_mean(
      p0,
      p1,
      p2,
      p3,
      confidence(ul.a + up.a + ur.a + (left.a << edge) + ww.a, 13),
      confidence(ul.b + up.b + ur.b + (left.b << edge) + ww.b, 12),
      confidence(ul.c + up.c + ur.c + (left.c << edge) + ww.c, 12),
      confidence(ul.d + up.d + ur.d + (left.d << edge) + ww.d, 12),
    )
    { delta: estimate, a: p0, b: p1, c: p2, d: p3, }
  }
  let estimate = guess.delta
  let raw = if ((en ^ ew) | (en ^ enw)) <= 0 {
    estimate.clamp(
      min=west.min(north).min(right),
      max=west.max(north).max(right),
    )
  } else {
    estimate
  }
  { ..guess, delta: raw, }
}

///|
#inline
fn History::record(self : History, west : Int32) -> History {
  {
    delta: self.delta - west,
    a: ((self.a - west).abs() + 3) >> 3,
    b: ((self.b - west).abs() + 3) >> 3,
    c: ((self.c - west).abs() + 3) >> 3,
    d: ((self.d - west).abs() + 3) >> 3,
  }
}
