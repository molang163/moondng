// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Single-precision reciprocal estimates for 1, 3, ..., 181 in units of
// 2^-20, measured with RCPSS. Scaling by a power of two is exact. An
// sRGB toe can amplify the rounding difference to several output codes.
// Store reciprocals so the same table covers every quantization bias.
let odd_reciprocal : FixedArray[Int32] = [
  1048320, 349504, 209664, 149760, 116480, 95312, 80656, 69888, 61664, 55176, 49928,
  45584, 41936, 38832, 36152, 33824, 31772, 29956, 28336, 26884, 25572, 24384, 23300,
  22308, 21400, 20560, 19784, 19064, 18392, 17772, 17188, 16644, 16130, 15650, 15194,
  14768, 14362, 13980, 13616, 13272, 12944, 12632, 12336, 12052, 11780, 11522, 11274,
  11038, 10810, 10592, 10382, 10180, 9986, 9800, 9620, 9446, 9278, 9118, 8962, 8812,
  8664, 8524, 8388, 8256, 8127, 8003, 7883, 7767, 7652, 7543, 7436, 7332, 7230, 7132,
  7037, 6944, 6852, 6764, 6678, 6594, 6512, 6432, 6354, 6278, 6204, 6132, 6061, 5992,
  5924, 5858, 5793,
]

///|
// The sparsity band and frequency band use different breakpoints.
// Precompute their offsets including the extra bit for the last symbol.
let remaining_band : FixedArray[Int32] = FixedArray::makei(64, i => {
  2 *
  (if i <= 1 {
    0
  } else if i == 2 {
    31
  } else if i <= 4 {
    62
  } else if i <= 8 {
    93
  } else if i <= 12 {
    123
  } else if i <= 20 {
    152
  } else if i <= 32 {
    180
  } else {
    206
  })
})

///|
let frequency_band : FixedArray[Int32] = FixedArray::makei(64, k => {
  2 *
  (if k == 0 {
    0
  } else if k < 16 {
    k - 1
  } else if k < 32 {
    7 + (k >> 1)
  } else {
    15 + (k >> 2)
  })
})

///|
fn bucket(v : Int32, limits : FixedArray[Int32]) -> Int32 {
  let mut i = 0
  for t in limits {
    if v > t {
      i += 1
    }
  }
  i
}

///|
fn BlockClasses::key(
  self : BlockClasses,
  q : Int32,
  low : FixedArray[FixedArray[Int32]],
  at : Int32,
) -> (Int32, Int32) {
  let dc = self.dc
  let stride = (1 + dc[0].length()) *
    (1 + dc[1].length()) *
    (1 + dc[2].length())
  // G.2. With a separate LF frame, every LF threshold bucket is zero.
  let k = if low.is_empty() {
    0
  } else {
    let x = bucket(low[1][at], dc[0])
    let b = bucket(low[2][at], dc[2])
    let y = bucket(low[0][at], dc[1])
    (x * (1 + dc[2].length()) + b) * (1 + dc[1].length()) + y
  }
  (stride * bucket(q, self.q) + k, stride * (1 + self.q.length()))
}

///|
priv struct TileBits {
  stream : Symbols
  bias : QuantBias
  base : Int32
  classes : BlockClasses
  scans : FixedArray[FixedArray[Int32]]
  direct : Int32
  density : FixedArray[Int32]
}

///|
fn Pass::start(
  self : Pass,
  r : Reader,
  q : VQuant,
  bias : QuantBias,
) -> TileBits raise DecodeError {
  let preset = r.take(32 - (self.presets - 1).clz())
  guard preset < self.presets else { raise Invalid("HF preset") }
  let base = preset * 495 * q.classes.count
  let stream = self.entropy.start(r, size=3 * 65536)

  {
    stream,
    bias,
    base,
    classes: q.classes,
    scans: self.scans,
    direct: self.direct,
    density: FixedArray::make(3072, 0),
  }
}

///|
#inline
fn dequantize(
  v : Int32,
  bias : Float,
  numerator : Float,
  recon : FixedArray[Float],
) -> Float {
  let f = Float::from_int(v)
  if v >= -1 && v <= 1 {
    bias * f
  } else if v > -182 && v < 182 {
    if v < 0 {
      -recon[-v]
    } else {
      recon[v]
    }
  } else {
    f - numerator / f
  }
}

///|
// Small coefficient magnitudes recur across many different quantizers.
// Use the unsigned token as index to fold sign and bias into one lookup.
priv struct QuantBias {
  unit : FixedArray[Float]
  numerator : Float
  recon : FixedArray[Float]
  first : FixedArray[FixedArray[Float]]
}

///|
fn QuantBias::new(unit : FixedArray[Float], numerator : Float) -> QuantBias {
  let recon = FixedArray::makei(182, i => {
    if i < 2 {
      return 0.0F
    }
    let shift = i.ctz()
    let scaled = odd_reciprocal[i >> shift >> 1] >> shift
    Float::from_double(
      i.to_double() - numerator.to_double() * scaled.to_double() / 1048576.0,
    )
  })
  let first = FixedArray::makei(3, c => {
    FixedArray::makei(64, i => {
      dequantize(unpack_signed(i), unit[c], numerator, recon)
    })
  })
  { unit, numerator, recon, first, }
}

///|
let default_bias : QuantBias = QuantBias::new(one_step, 0.145F)

///|
fn TileBits::coefficients(
  self : TileBits,
  rect : Shape,
  x : Int32,
  y : Int32,
  channel : Int32,
  class_id : Int32,
  values : FixedArray[Float],
  weight : FixedArray[Float],
  scale : Float,
  acc : FixedArray[Int32],
  shift : Int32,
  sparse : FixedArray[Int32],
  use_sparse : Bool,
) -> Int32 raise DecodeError {
  let n = rect.w * rect.h
  let log = 31 - n.clz()
  let cell = y * 32 + x + 1024 * channel
  let density = self.density
  let pred = if y == 0 {
    if x == 0 {
      32
    } else {
      density[cell - 1]
    }
  } else if x == 0 {
    density[cell - 32]
  } else {
    (1 + density[cell - 32] + density[cell - 1]) >> 1
  }
  let nc = self.classes.count
  let ctx = self.base +
    class_id +
    nc * (if pred >= 8 { 4 + (pred >> 1) } else { pred })
  let stream = self.stream
  let count = stream.read(ctx)
  guard count <= 63 * n else { raise Invalid("coefficient count") }
  let avg = (count + n - 1) >> log
  if n == 1 {
    density[cell] = avg
  } else {
    for row in 0..<rect.h {
      let start = cell + row * 32
      for i in start..<(start + rect.w) {
        density[i] = avg
      }
    }
  }
  if count == 0 {
    return 0
  }
  let size = 64 * n
  let short = use_sparse && channel > 0 && n > 1 && count <= 3
  if short {
    sparse[4 * channel] = count
  }
  if acc.is_empty() && !short {
    for j in 0..<size {
      values[j] = 0.0F
    }
  }
  let bias = self.bias.unit[channel]
  let quick = self.bias.first[channel]
  let order = self.scans[rect.order * 3 + channel]
  let mut left = count
  let mut flag = if count > 4 * n { 0 } else { 1 }
  let base = self.base + 37 * nc + class_id * 458
  // In a literal-only ANS stream, keep the state in the inner loop.
  // Zero coefficients dominate the tail and never need extra bits.
  let code = stream.code
  let plain = code.min_run == 0 && !code.ans.is_empty()
  let r = stream.r
  let direct = self.direct
  let mut state = stream.state
  let limit = self.base + 495 * nc
  // The scans are permutations of size entries. Each position
  // indexes the matching quantization table and coefficient buffer.
  guard order.length() == size &&
    weight.length() >= size &&
    values.length() >= size else {
    raise Invalid("coefficient buffers")
  }
  // k < 64*n and 0 < left <= count <= 63*n.
  let mut coarse = base + remaining_band[avg]

  for k = n; k < size && left > 0; k = k + 1 {
    let hist = coarse + frequency_band.unsafe_get(k >> log) + flag
    guard hist < limit else { raise Invalid("coefficient context") }
    let value = if plain {
      // hist is below this preset's end. The model parser checked
      // every cluster index and built exactly 4096 slots per ANS table.
      let cluster = code.contexts.unsafe_get(hist)
      let slot = code.ans.unsafe_get(cluster).unsafe_get(state & 4095)
      let next = ans_step(state, slot)
      if next.reinterpret_as_uint() < 65536U {
        guard r.bit + 16 <= r.bit_limit else { raise Truncated("ANS word") }
        state = (next << 16) | (r.window() & 65535)
        r.bit += 16
      } else {
        state = next
      }
      let token = slot & 255
      if token < direct {
        token
      } else {
        code.configs[cluster].expand(r, token)
      }
    } else {
      stream.read(hist)
    }
    if value == 0 {
      flag = 0
      continue
    }
    flag = 1
    let at = order.unsafe_get(k)
    let v = unpack_signed(value)
    if short {
      sparse[4 * channel + left] = at
    }
    if acc.is_empty() {
      let coeff = if value < 64 {
        quick.unsafe_get(value)
      } else {
        dequantize(v, bias, self.bias.numerator, self.bias.recon)
      }
      values.unsafe_set(at, coeff * (scale * weight.unsafe_get(at)))
    } else {
      let value = acc[at].to_int64() + (v.to_int64() << shift)
      guard value >= -2147483648L && value <= 2147483647L else {
        raise Invalid("AC overflow")
      }
      acc[at] = value.to_int()
    }
    left -= 1
    coarse = base + remaining_band.unsafe_get((left + n - 1) >> log)
  }
  if plain {
    stream.state = state
  }
  guard left == 0 else { raise Invalid("missing coefficients") }
  1 << channel
}

///|
priv struct Region {
  field : VRegion
  cells : FixedArray[Int32]
}

///|
priv struct VImage {
  grain : FixedArray[Float]
  extra : Extras?
  frame : VFrame
  quant : VQuant
  regions : Array[Region]
  weights : FixedArray[FixedArray[Float]]
  passes : Array[Pass]
  largest : Int32
}

///|
fn VFrame::read_grain(frame : VFrame) -> FixedArray[Float] raise DecodeError {
  let r = frame.parts[0]
  if frame.grain {
    let a = FixedArray::make(8, 0.0F)
    for i in 0..<8 {
      a[i] = Float::from_int(r.take(10)) / 1024.0F
    }
    a
  } else {
    []
  }
}

///|
fn VImage::open(frame : VFrame) -> VImage raise DecodeError {
  let r = frame.parts[0]
  let grain = frame.read_grain()
  let quant = r.v_quant()
  let extra = frame.read_extras(r, quant.model)
  if frame.parts.length() > 1 {
    r.end_section()
  }
  let regions = []
  let mut mask = 0
  let mut largest = 64
  for i in 0..<frame.low_groups {
    let field = frame.region(quant, i, extra)
    let (cells, m) = field.index()
    regions.push({ field, cells, })
    mask = mask | m
  }
  for s in shapes {
    if (mask & (1 << s.order)) != 0 {
      largest = largest.max(64 * s.w * s.h)
    }
  }
  let mut used = 0
  for region in regions {
    for entry in region.cells {
      if entry > 0 {
        used = used | (1 << shapes[entry & 31].matrix)
      }
    }
  }
  let (passes, weights) = frame.passes(quant, mask, used)
  { grain, extra, frame, quant, regions, passes, largest, weights, }
}

///|
fn VImage::reconstruct(
  self : VImage,
  reuse : FixedArray[FixedArray[Float]]?,
) -> Planes raise DecodeError {
  let f = self.frame
  let work = Synthesis::new(self, reuse)
  let q = self.quant
  let bias = match f.profile.opsin {
    Some(opsin) => QuantBias::new(opsin.weights, opsin.numerator)
    None => default_bias
  }
  let (sx, sy) = f.chroma_shift()
  let across = (f.width + 255) >> 8
  let progressive = self.passes.length() > 1
  let acc : FixedArray[Int32] = if progressive {
    FixedArray::make(self.largest, 0)
  } else {
    []
  }
  for group in 0..<f.groups {
    // Each pass has its own density history, frequency order and coder.
    // Walk them together so only one block of signed symbols is buffered.
    let tiles = []
    for p, pass in self.passes {
      let i = if f.parts.length() == 1 {
        0
      } else {
        group + f.low_groups + 2 + p * f.groups
      }
      tiles.push(pass.start(f.parts[i], q, bias))
    }
    let tile = tiles[0]
    let gx = group % across
    let gy = group / across
    let region = self.regions[(gy >> 3) * ((across + 7) >> 3) + (gx >> 3)]
    let w = region.field.width
    let begin = (gx & 7) * 32
    let top = (gy & 7) * 32
    let last = (w - begin).min(32)
    let rows = (region.field.height - top).min(32)
    for y in 0..<rows {
      let row = (y + top) * w + begin
      for x in 0..<last {
        let i = row + x
        let entry = region.cells[i]
        if entry < 0 {
          continue
        }
        let kind = entry & 31
        let rect = shapes[kind]
        let mul = entry >> 5
        // Class thresholds are in stored BlockInfo units, before the +1 gain.
        let (key, stride) = q.classes.key(mul - 1, region.field.low, i)
        let gain = q.gain / Float::from_int(mul)
        let mut mask = 0
        work.sparse[4] = 0
        work.sparse[8] = 0
        if f.sampling != 0 && kind != 0 {
          raise Unsupported("subsampled variable transform")
        }
        for c in 0..<3 {
          let chroma = c != 0 && f.sampling != 0
          if chroma && ((x & sx) | (y & sy)) != 0 {
            continue
          }
          let cx = if chroma { x >> sx } else { x }
          let cy = if chroma { y >> sy } else { y }
          let context = q.classes.map[(13 * c + rect.order) * stride + key]
          let weights = work.weights[rect.matrix * 3 + c]
          let value = work.values[c]
          let scale = gain * work.scales[c]
          if !progressive {
            mask = mask |
              tile.coefficients(
                rect,
                cx,
                cy,
                c,
                context,
                value,
                weights,
                scale,
                acc,
                0,
                work.sparse,
                work.linear && rect.w <= 4 && rect.h <= 4,
              )
          } else {
            let n = 64 * rect.w * rect.h
            for k in 0..<n {
              acc[k] = 0
            }
            let mut nonzero = 0
            for p, pass in tiles {
              nonzero = nonzero |
                pass.coefficients(
                  rect,
                  cx,
                  cy,
                  c,
                  context,
                  value,
                  weights,
                  scale,
                  acc,
                  f.shifts[p],
                  work.sparse,
                  false,
                )
            }
            if nonzero != 0 {
              mask = mask | nonzero
              for k in 0..<n {
                value[k] = if acc[k] == 0 {
                  0.0F
                } else {
                  dequantize(acc[k], bias.unit[c], bias.numerator, bias.recon) *
                  (scale * weights[k])
                }
              }
            }
          }
        }
        if f.sampling != 0 {
          work.transform(mask, kind, 32 * gx + x, 32 * gy + y, 0.0F, 0.0F)
          continue
        }
        let cf = ((top + y) >> 3) * ((w + 7) >> 3) + ((begin + x) >> 3)
        let kx = q.base_x + Float::from_int(region.field.meta[0][cf]) / q.factor
        let kb = q.base_b + Float::from_int(region.field.meta[1][cf]) / q.factor
        work.transform(mask, kind, 32 * gx + x, 32 * gy + y, kx, kb)
      }
    }
    for pass, state in tiles {
      state.stream.finish()
      if self.extra is Some(extra) {
        extra.read_group(state.stream.r, f, q.model, group, pass)
      }
      state.stream.r.end_section()
    }
  }
  if self.extra is Some(extra) && extra.grid is Some(grid) {
    let (w, h) = f.extra_size()
    let data = grid.restore(w, h, extra.spots.length())
    extra.main.expand(data, w, h)
    extra.store(data, w, 0, 0, w, h)
  }
  if f.sampling != 0 {
    work.out.interpolate(f)
  }
  let visible = work.out.visible(f.width, f.height)
  if !f.filter.gabor.is_empty() {
    visible.gabor(work.linear, f.filter.gabor)
  }
  if f.filter.iterations > 0 {
    visible.restore(f.filter, self.sharpness())
  }
  visible
}
