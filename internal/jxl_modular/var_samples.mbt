// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Y, X and B use separate planes so a filter can read adjacent samples
// without walking through the other two colors.
priv struct Planes {
  w : Int32
  h : Int32
  data : FixedArray[FixedArray[Float]]
}

///|
fn Planes::new(
  w : Int32,
  h : Int32,
  gray~ : Bool = false,
  reuse? : FixedArray[FixedArray[Float]],
) -> Planes {
  {
    w,
    h,
    data: FixedArray::makei(3, c => {
      if gray && c != 0 {
        []
      } else if reuse is Some(cache) && cache.length() == 3 {
        if cache[c].length() != w * h {
          cache[c] = FixedArray::make(w * h, 0.0F)
        }
        cache[c]
      } else {
        FixedArray::make(w * h, 0.0F)
      }
    }),
  }
}

///|
fn Planes::gray(self : Planes) -> Bool {
  self.data[1].is_empty()
}

///|
fn Planes::add_chroma(self : Planes) -> Unit {
  self.data[1] = FixedArray::make(self.w * self.h, 0.0F)
  self.data[2] = self.data[0].copy()
}

///|
fn Planes::neutral(self : Planes) -> Bool {
  for i in 0..<(self.w * self.h) {
    if self.data[1][i] != 0 || self.data[0][i] != self.data[2][i] {
      return false
    }
  }
  true
}

///|
fn VImage::low_planes(self : VImage) -> Planes {
  if self.frame.base is Some(base) {
    return base
  }
  let (w, h) = self.frame.grid()
  let low = Planes::new(w, h)
  let full = self.frame.sampling == 0
  let kx = if full { self.quant.bias_x } else { 0.0F }
  let kb = if full { self.quant.bias_b } else { 0.0F }
  let q = self.quant
  let stride = (low.w + 255) >> 8
  for j, region in self.regions {
    let f = region.field
    let base = 256 * (j % stride + low.w * (j / stride))
    let p = 1.0F / Float::from_int(1 << f.precision)
    let yunit = p * q.unit[1]
    let xunit = p * q.unit[0]
    let bunit = p * q.unit[2]
    for y in 0..<f.height {
      let row = base + y * low.w
      for x in 0..<f.width {
        let i = y * f.width + x
        let luma = Float::from_int(f.low[0][i]) * yunit
        low.data[0][row + x] = luma
        low.data[1][row + x] = mul_add(
          kx,
          luma,
          Float::from_int(f.low[1][i]) * xunit,
        )
        low.data[2][row + x] = mul_add(
          kb,
          luma,
          Float::from_int(f.low[2][i]) * bunit,
        )
      }
    }
  }
  if full && self.frame.smooth {
    low.smooth(q.unit)
  }
  low
}

///|
// The largest DC change (expressed in quantizer steps) governs all
// three channels. Defer one row so all taps read the original image.
fn Planes::smooth(self : Planes, unit : FixedArray[Float]) -> Unit {
  let w = self.w
  if w < 3 || self.h < 3 {
    return
  }
  let row = FixedArray::makei(3, _ => FixedArray::make(w * 2, 0.0F))
  let delta = FixedArray::make(3, 0.0F)
  // I.5: preserve the unit DC gain in the precision of the stored
  // taps. Rounding the centre weight independently changes the gap.
  let side_weight = 0.2034513976F
  let corner_weight = 0.0334829186F
  let center_weight = 1.0F - 4.0F * (side_weight + corner_weight)
  let gain : FixedArray[Float] = [
    1.0F / unit[1],
    1.0F / unit[0],
    1.0F / unit[2],
  ]
  for y in 1..<(self.h - 1) {
    let start = (y & 1) * w
    for x in 1..<(w - 1) {
      let i = y * w + x
      let mut gap = 0.5F
      for c in 0..<3 {
        let a = self.data[c]
        let side = a[i - 1] + a[i + 1] + (a[i - w] + a[i + w])
        let diag = a[i - w - 1] + a[i - w + 1] + (a[i + w - 1] + a[i + w + 1])
        let wa = mul_add(
          diag,
          corner_weight,
          mul_add(side, side_weight, a[i] * center_weight),
        )
        let d = wa - a[i]
        delta[c] = d
        gap = gap.max(d.abs() * gain[c])
      }
      let factor = (3.0F - 4.0F * gap).max(0.0F)
      for c in 0..<3 {
        row[c][start + x] = mul_add(factor, delta[c], self.data[c][i])
      }
    }
    for c in 0..<3 {
      let a = self.data[c]
      if y > 1 {
        for x in 1..<(w - 1) {
          a[(y - 1) * w + x] = row[c][w - start + x]
        }
      }
      if y == self.h - 2 {
        for x in 1..<(w - 1) {
          a[y * w + x] = row[c][start + x]
        }
      }
    }
  }
}

///|
priv struct Synthesis {
  low : Planes
  precise : Bool
  neutral : Bool
  linear : Bool
  out : Planes
  weights : FixedArray[FixedArray[Float]]
  values : FixedArray[FixedArray[Float]]
  tmp : FixedArray[Float]
  part : FixedArray[Float]
  sparse : FixedArray[Int32]
  scales : FixedArray[Float]
}

///|
let one_step : FixedArray[Float] = [0.92994547F, 0.945349926F, 0.950064896F]

///|
fn Synthesis::new(
  image : VImage,
  reuse : FixedArray[FixedArray[Float]]?,
) -> Synthesis {
  let low = image.low_planes()
  let size = 3 * image.largest
  let f = image.frame
  let neutral = !f.ycbcr && f.profile.channels == 1 && low.neutral()
  {
    low,
    precise: f.profile.floating,
    neutral,
    linear: f.profile.transfer == 8 && !f.profile.floating,
    out: Planes::new(low.w * 8, low.h * 8, gray=neutral, reuse?),
    weights: image.weights,
    values: FixedArray::makei(3, _ => FixedArray::make(size, 0.0F)),
    tmp: FixedArray::make(size, 0.0F),
    part: FixedArray::make(32, 0.0F),
    sparse: FixedArray::make(12, 0),
    scales: [
      1.0F,
      @math.powf(0.8F, Float::from_int(f.x_scale - 2)),
      @math.powf(0.8F, Float::from_int(f.b_scale - 2)),
    ],
  }
}

///|
// A neutral gray frame often has no X or B residuals. The syntax still
// contains all three channels. If any transform introduces color, expand
// the pixels already written under X=0 and B=Y before decoding that block.
fn Synthesis::transform(
  self : Synthesis,
  present : Int32,
  kind : Int32,
  x : Int32,
  y : Int32,
  kx : Float,
  kb : Float,
) -> Unit {
  let rect = shapes[kind]
  let count = 64 * rect.w * rect.h
  let luma = self.values[0]
  let y_ac = (present & 1) != 0
  let plain = self.neutral && present <= 1 && (!y_ac || (kx == 0 && kb == 1))
  if !plain && self.out.gray() {
    self.out.add_chroma()
  }
  let end = if plain { 1 } else { 3 }
  let dc = y * self.low.w + x
  let offset = 8 * (y * self.out.w + x)
  let mut dc_only = 0
  for c in 0..<end {
    let a = self.values[c]
    let k = if !y_ac || c == 0 { 0.0F } else if c == 1 { kx } else { kb }
    let empty = (present & (1 << c)) == 0
    if (empty || self.sparse[4 * c] != 0) &&
      count > 64 &&
      rect.w <= 4 &&
      rect.h <= 4 &&
      self.linear {
      dc_only = dc_only | (1 << c)
      continue
    }
    if k != 0 {
      if empty {
        for i in 0..<count {
          a[i] = k * luma[i]
        }
      } else {
        for i in 0..<count {
          a[i] = mul_add(k, luma[i], a[i])
        }
      }
    } else if empty {
      if count == 64 {
        let value = self.low.data[c][dc]
        let dst = self.out.data[c]
        for j in 0..<8 {
          let p = offset + j * self.out.w
          for i in p..<(p + 8) {
            dst[i] = value
          }
        }
        continue
      }
      for i in 0..<count {
        a[i] = 0.0F
      }
    }
  }
  for c in 0..<end {
    let a = self.values[c]
    if count == 64 &&
      (present & (1 << c)) == 0 &&
      (!y_ac || (if c == 1 { kx } else { kb }) == 0) {
      continue
    }
    if (dc_only & (1 << c)) != 0 {
      let luma = if !y_ac || c == 0 { 0.0F } else if c == 1 { kx } else { kb }
      self.expand_low(c, dc, rect, offset, luma)
      continue
    }
    dc_frequencies(
      self.low.data[c],
      dc,
      self.low.w,
      rect.w,
      rect.h,
      a,
      self.tmp,
    )
    let pixels = self.out.data[c]
    if rect.order == 1 {
      split_transform(kind, a, self.part, self.tmp, pixels, offset, self.out.w)
    } else {
      idct_rect(
        a,
        self.tmp,
        8 * rect.w,
        8 * rect.h,
        pixels,
        offset,
        self.out.w,
        precise=self.precise,
      )
    }
  }
  if plain && !self.out.gray() {
    let y0 = self.out.data[0]
    let b = self.out.data[2]
    for j in 0..<(8 * rect.h) {
      let p = offset + j * self.out.w
      for i in p..<(p + 8 * rect.w) {
        b[i] = y0[i]
      }
    }
  }
}

///|
// With no residual to add to the DC grid, the two cosine transforms
// collapse into one short filter. The chroma predictor uses the same
// transform as luma. Reuse the transformed luma and subtract its low
// frequencies here to avoid counting them twice.
let low_filter : FixedArray[FixedArray[Float]] = FixedArray::makei(3, log => {
  let n = 1 << log
  let basis = dc_basis[log]
  FixedArray::makei(8 * n * n, i => {
    let t = 3.141592653589793 *
      ((i / n).to_double() + 0.5) /
      (8 * n).to_double()
    let mut a = basis[i % n].to_double()
    for k in 1..<n {
      a += 1.4142135623730951 *
        @math.cos(t * k.to_double()) *
        basis[k * n + i % n].to_double()
    }
    Float::from_double(a)
  })
})

///|
fn Synthesis::expand_low(
  self : Synthesis,
  c : Int32,
  dc : Int32,
  rect : Shape,
  offset : Int32,
  mul : Float,
) -> Unit {
  let a = self.low.data[c]
  let l = self.low.data[0]
  let src = self.out.data[0]
  let dst = self.out.data[c]
  let w = rect.w
  let h = rect.h
  let mx = low_filter[w.ctz()]
  let my = low_filter[h.ctz()]
  let tmp = self.tmp
  // The LF tile spans h rows of 8*w horizontal values. Check the
  // destination once before expanding a complete 8*w by 8*h block.
  let last = offset + (8 * h - 1) * self.out.w + 8 * w
  guard offset >= 0 &&
    last <= src.length() &&
    last <= dst.length() &&
    tmp.length() >= 8 * w * h else {
    abort("internal expansion extent")
  }
  for y in 0..<h {
    let i = dc + y * self.low.w
    for x in 0..<w {
      self.part[x] = a[i + x] - mul * l[i + x]
    }
    if w == 4 {
      let a0 = self.part[0]
      let a1 = self.part[1]
      let a2 = self.part[2]
      let a3 = self.part[3]
      for x in 0..<32 {
        tmp.unsafe_set(
          y * 32 + x,
          a0 * mx.unsafe_get(4 * x) +
          a1 * mx.unsafe_get(4 * x + 1) +
          a2 * mx.unsafe_get(4 * x + 2) +
          a3 * mx.unsafe_get(4 * x + 3),
        )
      }
    } else if w == 2 {
      let a0 = self.part[0]
      let a1 = self.part[1]
      for x in 0..<16 {
        tmp.unsafe_set(
          y * 16 + x,
          a0 * mx.unsafe_get(2 * x) + a1 * mx.unsafe_get(2 * x + 1),
        )
      }
    } else {
      for x in 0..<8 {
        tmp.unsafe_set(y * 8 + x, self.part[0])
      }
    }
  }
  for y in 0..<(8 * h) {
    let row = offset + y * self.out.w
    let j = y * h
    let stride = 8 * w
    let a0 = my[j]
    if h == 4 {
      let a1 = my[j + 1]
      let a2 = my[j + 2]
      let a3 = my[j + 3]
      for x = 0; x < stride; x = x + 4 {
        dst.unsafe_set(
          row + x,
          tmp.unsafe_get(x) * a0 +
          tmp.unsafe_get(stride + x) * a1 +
          (
            tmp.unsafe_get(2 * stride + x) * a2 +
            tmp.unsafe_get(3 * stride + x) * a3
          ) +
          mul * src.unsafe_get(row + x),
        )
        dst.unsafe_set(
          row + x + 1,
          tmp.unsafe_get(x + 1) * a0 +
          tmp.unsafe_get(stride + x + 1) * a1 +
          (
            tmp.unsafe_get(2 * stride + x + 1) * a2 +
            tmp.unsafe_get(3 * stride + x + 1) * a3
          ) +
          mul * src.unsafe_get(row + x + 1),
        )
        dst.unsafe_set(
          row + x + 2,
          tmp.unsafe_get(x + 2) * a0 +
          tmp.unsafe_get(stride + x + 2) * a1 +
          (
            tmp.unsafe_get(2 * stride + x + 2) * a2 +
            tmp.unsafe_get(3 * stride + x + 2) * a3
          ) +
          mul * src.unsafe_get(row + x + 2),
        )
        dst.unsafe_set(
          row + x + 3,
          tmp.unsafe_get(x + 3) * a0 +
          tmp.unsafe_get(stride + x + 3) * a1 +
          (
            tmp.unsafe_get(2 * stride + x + 3) * a2 +
            tmp.unsafe_get(3 * stride + x + 3) * a3
          ) +
          mul * src.unsafe_get(row + x + 3),
        )
      }
    } else {
      for x in 0..<stride {
        let mut v = tmp.unsafe_get(x) * a0
        if h == 2 {
          v += tmp.unsafe_get(stride + x) * my[j + 1]
        }
        dst.unsafe_set(row + x, v + mul * src.unsafe_get(row + x))
      }
    }
  }

  let nx = 8 * w
  let ny = 8 * h
  let vx = spatial[w.ctz()]
  let vy = spatial[h.ctz()]
  for j in 0..<self.sparse[4 * c] {
    let pos = self.sparse[4 * c + j + 1]
    let x0 = if nx > ny { pos % nx } else { pos / ny }
    let y0 = if nx > ny { pos / nx } else { pos % ny }
    let coef = self.values[c][pos]
    guard pos >= 0 && pos < nx * ny else { abort("internal frequency extent") }
    for y in 0..<ny {
      let row = offset + y * self.out.w
      let v = coef * vy[y0 * ny + y]
      for x in 0..<nx {
        dst.unsafe_set(
          row + x,
          dst.unsafe_get(row + x) + v * vx.unsafe_get(x0 * nx + x),
        )
      }
    }
  }
}

///|
// Each residual adds an outer product of two one-dimensional bases.
let spatial : FixedArray[FixedArray[Float]] = FixedArray::makei(3, log => {
  let n = 8 << log
  FixedArray::makei(n * n, i => {
    if i < n {
      return 1.0F
    }
    Float::from_double(
      1.4142135623730951 *
      @math.cos(
        3.141592653589793 *
        (i / n).to_double() *
        ((i % n).to_double() + 0.5) /
        n.to_double(),
      ),
    )
  })
})
