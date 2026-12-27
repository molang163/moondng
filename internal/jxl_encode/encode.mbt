// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Reversible YCoCg-R (Modular RCT 6). Compute one signed channel at a
// time so the encoder never needs a full transformed RGB tile.
#inline
fn ycocg(data : FixedArray[UInt16], i : Int32, c : Int32) -> Int32 {
  let blue = data[i + 2].to_int()
  let co = data[i].to_int() - blue
  if c == 1 {
    return co
  }
  let tmp = blue + (co >> 1)
  let cg = data[i + 1].to_int() - tmp
  if c == 0 {
    tmp + (cg >> 1)
  } else {
    cg
  }
}

///|
// Read one colour plane at a time. Bayer uses WestWest (9) to predict
// from the preceding site of the same colour. Ordinary images use the
// clamped gradient (5). Both predictors fall back to the north sample at
// the left edge. Visit twice to avoid storing a second tile of residuals.
#inline
fn residuals(
  data : FixedArray[UInt16],
  width : Int32,
  height : Int32,
  planes : Int32,
  bayer : Bool,
  rct : Bool,
  visit : (Int32, Int32, Int32) -> Unit,
) -> Unit {
  let pitch = width * planes
  let prev = FixedArray::make(width, 0)
  for c in 0..<planes {
    for y in 0..<height {
      let row = y * pitch
      let mut w = if y > 0 { prev[0] } else { 0 }
      let mut ww = w
      let mut nw = w
      for x in 0..<width {
        let i = row + x * planes
        let n = prev[x]
        let prediction = if bayer {
          if x < 2 {
            w
          } else {
            ww
          }
        } else if x == 0 || y == 0 {
          w
        } else {
          (w + n - nw).clamp(min=w.min(n), max=w.max(n))
        }
        ww = w
        nw = n
        w = if rct { ycocg(data, i, c) } else { data[i + c].to_int() }
        prev[x] = w
        let d = w - prediction
        let u = (d << 1) ^ (d >> 31)
        if u < 4 {
          visit(u, 0, 0)
        } else {
          let extra = 30 - u.clz()
          let token = 4 + 2 * (extra - 1) + ((u >> extra) & 1)
          visit(token, extra, u & ((1 << extra) - 1))
        }
      }
    }
  }
}

///|
priv struct Plan {
  header : Bits
  code : Code
  rct : Bool
  size : Int32
}

///|
fn plan(
  data : FixedArray[UInt16],
  width : Int32,
  height : Int32,
  planes : Int32,
  bayer : Bool,
  rct : Bool,
) -> Plan {
  let b = Bits::new()
  b.put(1, 1) // default LF dequantization
  b.put(1, 0) // no global MA tree
  b.put(1, 0) // local tree
  b.put(1, 1) // default weighted predictor parameters
  if rct {
    b.put(2, 1) // one transform
    b.put(9, 0) // RCT, begin_c = 0, type 6
  } else {
    b.put(2, 0)
  }
  b.tree(if bayer { 9 } else { 5 })
  // RCT chroma differences span -65535..65535, so a residual may need
  // one more bit (two additional hybrid integer tokens).
  let count = FixedArray::make(if rct { 36 } else { 34 }, 0)
  residuals(data, width, height, planes, bayer, rct, (token, _, _) => {
    count[token] += 1
  })
  let code = b.prefix(count.copy())
  let mut size = b.out.length() * 8 + b.used
  for token, n in count {
    let extra = if token < 4 { 0 } else { (token >> 1) - 1 }
    size += (code.depth[token] + extra) * n
  }
  { header: b, code, rct, size: (size + 7) / 8, }
}

///|
/// Encode one DNG tile as a raw lossless JPEG XL codestream. The caller
/// supplies interleaved samples, 1 or 3 planes, and both dimensions in
/// 1..256. For binary16, data contains the exact IEEE half bit patterns.
pub fn encode(
  data : FixedArray[UInt16],
  width : Int32,
  height : Int32,
  planes : Int32,
  bits : Int32,
  bayer~ : Bool = false,
  floating~ : Bool = false,
) -> Bytes {
  let plain = plan(data, width, height, planes, bayer, false)
  // Compare exact coded byte counts including the trees. No second
  // compressed buffer is needed. Keep half-precision bit patterns intact.
  let selected = if planes == 3 && !floating {
    let colour = plan(data, width, height, planes, bayer, true)
    if colour.size < plain.size {
      colour
    } else {
      plain
    }
  } else {
    plain
  }
  let { header: b, code, rct, .. } = selected
  residuals(data, width, height, planes, bayer, rct, (token, extra, value) => {
    b.put(code.depth[token], code.bits[token])
    b.put(extra, value)
  })
  b.align()
  codestream(width, height, planes, bits, floating, b.out.to_bytes())
}
