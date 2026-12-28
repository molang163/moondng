// Copyright (c) the JPEG XL Project Authors.
// All rights reserved.
//
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file or at
// https://developers.google.com/open-source/licenses/bsd
//
// Adapted from libjxl-tiny encoder/{enc_frame.cc,enc_group.cc,ac_context.h}.
// Copyright 2026 moondng contributors
// SPDX-License-Identifier: BSD-3-Clause
// See NOTICE for the license terms and disclaimer.

///|
#inline
fn hybrid_token(u : Int32) -> Int32 {
  if u < 4 {
    u
  } else {
    let extra = 30 - u.clz()
    2 + (extra << 1) + ((u >> extra) & 1)
  }
}

///|
#inline
fn pack_signed(x : Int32) -> Int32 {
  (x << 1) ^ (x >> 31)
}

///|
// The global Modular tree is shared by the LF image and HF metadata.
// Breadth-first, with the > branch first. The fixed fields (sharpness,
// colour maps, DCT8 strategy) are all zero and share a zero-bit code.
let vardct_ma_tree : FixedArray[Int32] = [
  2, 4, // stream index > 2 (metadata vs. LF)
   1, 4, 1, 0, // metadata channel > 2, LF channel > 0
   0, 0, 0, 0, 0, // sharpness
   1, 2, // metadata channel > 1
   0, 5, 0, 0, 0, // LF chroma: clamped gradient
   0, 5, 0, 0, 0, // LF luma: clamped gradient
   3, 0, // row > 0 (quant field vs. strategy)
   0, 0, 0, 0, 0, // colour maps
   0, 1, 0, 0, 0, // quant field: left
   0, 0, 0, 0, 0, // DCT8 strategy
]

///|
let vardct_order : FixedArray[Int32] = [1, 0, 2]

///|
fn Bits::vardct_lf(
  self : Bits,
  cols : Int32,
  quant : FixedArray[Int32],
  coeffs : FixedArray[Int32],
) -> Unit {
  self.put(1, 1) // global MA tree
  let tree_counts = FixedArray::make(6, 0)
  for u in vardct_ma_tree {
    tree_counts[u] += 1
  }
  self.put(1, 0) // no LZ77
  self.put(3, 1) // all tree contexts share a prefix code
  self.put(1, 1)
  self.put(4, 15) // direct symbols
  self.alphabet(6)
  let tree = self.write_code(tree_counts, 6)
  for u in vardct_ma_tree {
    self.put(tree.depth[u], tree.bits[u])
  }
  let n = quant.length()
  let dc = Array(capacity=3 * n)
  let counts = FixedArray::makei(4, _ => FixedArray::make(48, 0))
  counts[0][0] = 1 // all fixed fields use symbol zero
  for c in vardct_order {
    let cluster = if c == 1 { 2 } else { 1 }
    let count = counts[cluster]
    for i in 0..<n {
      let j = 192 * i + 64 * c
      let above = j - 192 * cols
      let prediction = if i == 0 {
        0
      } else if i % cols == 0 {
        coeffs[above]
      } else if i < cols {
        coeffs[j - 192]
      } else {
        let w = coeffs[j - 192]
        let north = coeffs[above]
        (w + north - coeffs[above - 192]).clamp(
          min=w.min(north),
          max=w.max(north),
        )
      }
      let u = pack_signed(coeffs[j] - prediction)
      count[hybrid_token(u)] += 1
      dc.push((u << 9) | cluster)
    }
  }
  // Strategy 0 is directly above the first quant entry. The remaining
  // entries use the previous multiplier, even across block-row boundaries.
  let field = Array(capacity=n)
  for i in 0..<n {
    let u = pack_signed(quant[i] - (if i == 0 { 1 } else { quant[i - 1] }))
    counts[3][hybrid_token(u)] += 1
    field.push(u << 9)
  }
  let codes = self.ans_codes([0, 1, 2, 0, 3, 0], counts)
  self.put(2, 0) // no extra LF precision
  self.put(4, 3) // global tree, default weighted predictor, no transform
  self.ans_data(codes, [0, 1, 2], dc)
  self.put(32 - (n - 1).clz(), n - 1) // one transform per 8x8 block
  self.put(4, 3)
  self.ans_data(codes, [3], field)
}

///|
// Natural order into libjxl's transposed DCT8 coefficient storage.
let vardct_scan : FixedArray[Int32] = [
  0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48,
  41, 34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15,
  23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62,
  63,
]

///|
let vardct_freq : FixedArray[Int32] = [
  0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 15, 16, 16, 17, 17, 18,
  18, 19, 19, 20, 20, 21, 21, 22, 22, 23, 23, 23, 23, 24, 24, 24, 24, 25, 25, 25,
  25, 26, 26, 26, 26, 27, 27, 27, 27, 28, 28, 28, 28, 29, 29, 29, 29, 30, 30, 30,
  30,
]

///|
let vardct_nz : FixedArray[Int32] = [
  0, 0, 31, 62, 62, 93, 93, 93, 93, 123, 123, 123, 123, 152, 152, 152, 152, 152,
  152, 152, 152, 180, 180, 180, 180, 180, 180, 180, 180, 180, 180, 180, 180, 206,
  206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206,
  206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206,
]

///|
// A single block context suffices for the three DCT8 planes. Its 495
// contexts cover 37 nonzero predictions and 458 coefficient densities.
#inline
fn vardct_ac_tokens(
  cols : Int32,
  coeffs : FixedArray[Int32],
  visit : (Int32, Int32) -> Unit,
) -> Unit {
  let row = FixedArray::make(3 * cols, 0)
  for i in 0..<(coeffs.length() / 192) {
    let x = i % cols
    for c in vardct_order {
      let base = 192 * i + 64 * c
      let p = c * cols + x
      let predicted = if i == 0 {
        32
      } else if x == 0 {
        row[p]
      } else if i < cols {
        row[p - 1]
      } else {
        (row[p] + row[p - 1] + 1) >> 1
      }
      let mut left = 0
      for k in 1..<64 {
        if coeffs[base + k] != 0 {
          left += 1
        }
      }
      row[p] = left
      visit(if predicted < 8 { predicted } else { 4 + (predicted >> 1) }, left)
      let mut prev = if left <= 4 { 1 } else { 0 }
      for k = 1; left > 0; k = k + 1 {
        let v = coeffs[base + vardct_scan[k]]
        let ctx = 37 + 2 * (vardct_nz[left] + vardct_freq[k]) + prev
        visit(ctx, pack_signed(v))
        prev = if v == 0 { 0 } else { 1 }
        left -= prev
      }
    }
  }
}

///|
fn Bits::vardct_hf(
  self : Bits,
  cols : Int32,
  coeffs : FixedArray[Int32],
) -> Unit {
  self.put(1, 1) // default quant matrices, single preset
  self.put(2, 2) // natural order
  let hist = FixedArray::makei(495, _ => FixedArray::make(48, 0))
  let events = Array(capacity=coeffs.length() / 8)
  vardct_ac_tokens(cols, coeffs, (ctx, u) => {
    hist[ctx][hybrid_token(u)] += 1
    events.push((u << 9) | ctx)
  })
  // Split the nonzero predictions by magnitude, and the coefficient
  // contexts by their average hybrid token. Only used clusters have IDs.
  // Empty contexts repeat the previous ID for a zero move-to-front rank.
  let counts : Array[FixedArray[Int32]] = []
  let remap = FixedArray::make(16, -1)
  let map = FixedArray::make(495, 0)
  for ctx, h in hist {
    let mut total = 0
    let mut sum = 0
    for i, n in h {
      total += n
      sum += i * n
    }
    if total == 0 {
      if ctx > 0 {
        map[ctx] = map[ctx - 1]
      }
      continue
    }
    let cluster = if coeffs.length() < 192 * 48 || h[0] == total {
      // Small tiles cannot repay the cost of transmitting a larger map.
      0
    } else if ctx < 37 {
      if ctx == 0 {
        1
      } else if ctx < 4 {
        2
      } else if ctx < 10 {
        3
      } else {
        4
      }
    } else if 2 * sum < total {
      5
    } else if sum < total {
      6
    } else {
      7 + (sum / (2 * total)).min(8)
    }
    if remap[cluster] == -1 {
      remap[cluster] = counts.length()
      counts.push(h)
    } else {
      let count = counts[remap[cluster]]
      for i, n in h {
        count[i] += n
      }
    }
    map[ctx] = remap[cluster]
  }
  let codes = self.ans_codes(map, FixedArray::from_array(counts))
  self.ans_data(codes, map, events)
}

///|
fn vardct_stream(
  width : Int32,
  height : Int32,
  planes : Int32,
  global_scale : Int32,
  quant_dc : Int32,
  x_qm_scale : Int32,
  quant : FixedArray[Int32],
  coeffs : FixedArray[Int32],
  b_qm_scale~ : Int32 = 2,
) -> Bytes {
  let g = Bits::new()
  g.put(1, 1) // default LF dequantization
  if global_scale < 2049 {
    g.put(2, 0)
    g.put(11, global_scale - 1)
  } else if global_scale < 4097 {
    g.put(2, 1)
    g.put(11, global_scale - 2049)
  } else if global_scale < 8193 {
    g.put(2, 2)
    g.put(12, global_scale - 4097)
  } else {
    g.put(2, 3)
    g.put(16, global_scale - 8193)
  }
  if quant_dc == 16 {
    g.put(2, 0)
  } else if quant_dc <= 32 {
    g.put(2, 1)
    g.put(5, quant_dc - 1)
  } else if quant_dc <= 256 {
    g.put(2, 2)
    g.put(8, quant_dc - 1)
  } else {
    g.put(2, 3)
    g.put(16, quant_dc - 1)
  }
  g.put(17, 0) // explicit block context map, no DC or quant thresholds
  g.put(3, 1) // all 39 block types share a context
  g.put(1, 1) // default colour correlation: X, Y and B - Y
  g.vardct_lf(width / 8, quant, coeffs)
  g.vardct_hf(width / 8, coeffs)
  g.align()

  let b = Bits::new()
  b.image_header(width, height, planes, 16, false, xyb=true)
  b.put(4, 0) // regular VarDCT frame
  if planes == 1 {
    b.put(2, 2)
    b.put(8, 111) // flag 128: skip adaptive LF smoothing
  } else {
    b.put(2, 0) // smooth LF across adjacent colour blocks
  }
  b.put(2, 0) // upsampling 1
  b.put(3, x_qm_scale)
  b.put(3, b_qm_scale)
  b.finish_frame(g.out.to_bytes())
}
