// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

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
  visit : (Int32, Int32, Int32) -> Unit,
) -> Unit {
  let pitch = width * planes
  for c in 0..<planes {
    for y in 0..<height {
      let row = y * pitch + c
      let mut w = if y > 0 { data[row - pitch].to_int() } else { 0 }
      for x in 0..<width {
        let i = row + x * planes
        let prediction = if bayer {
          if x < 2 {
            w
          } else {
            data[i - 2 * planes].to_int()
          }
        } else if x == 0 || y == 0 {
          w
        } else {
          let n = data[i - pitch].to_int()
          let nw = data[i - pitch - planes].to_int()
          (w + n - nw).clamp(min=w.min(n), max=w.max(n))
        }
        w = data[i].to_int()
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
  let b = Bits::new()
  b.put(1, 1) // default LF dequantization
  b.put(1, 0) // no global MA tree
  b.put(1, 0) // local tree
  b.put(1, 1) // default weighted predictor parameters
  b.put(2, 0) // no transforms
  b.tree(if bayer { 9 } else { 5 })
  let count = FixedArray::make(34, 0)
  residuals(data, width, height, planes, bayer, (token, _, _) => {
    count[token] += 1
  })
  let code = b.prefix(count)
  residuals(data, width, height, planes, bayer, (token, extra, value) => {
    b.put(code.depth[token], code.bits[token])
    b.put(extra, value)
  })
  b.align()
  codestream(width, height, planes, bits, floating, b.out.to_bytes())
}
