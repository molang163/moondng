// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// J.1. Filter parameters are stored in X,Y,B order, while the
// reconstruction keeps the luma plane first.
priv struct Restoration {
  gabor : FixedArray[Float]
  iterations : Int32
  sharp : FixedArray[Float]
  distance : FixedArray[Float]
  quant : Float
  sigma : Float
  first : Float
  last : Float
  border : Float
}

///|
let default_filter : Restoration = {
  gabor: FixedArray::makei(6, i => {
    if i % 2 == 0 {
      0.115169525F
    } else {
      0.061248592F
    }
  }),
  iterations: 2,
  sharp: FixedArray::makei(8, i => Float::from_int(i) / 7.0F),
  distance: [40.0F, 5.0F, 3.5F],
  quant: 0.46F,
  sigma: 1.0F,
  first: 0.9F,
  last: 6.5F,
  border: 2.0F / 3.0F,
}

///|
fn Reader::restoration(
  r : Reader,
  modular : Bool,
) -> Restoration raise DecodeError {
  let d = default_filter
  if r.flag() {
    return d
  }
  let gabor : FixedArray[Float] = if !r.flag() {
    []
  } else if !r.flag() {
    d.gabor
  } else {
    let weights = FixedArray::makei(6, _ => r.half())
    for c in 0..<3 {
      guard (1.0F + 4.0F * (weights[2 * c] + weights[2 * c + 1])).abs() >
        0.00001F else {
        raise Unsupported("singular Gabor filter")
      }
    }
    weights
  }
  let iterations = r.take(2)
  let sharp = if !modular && iterations > 0 && r.flag() {
    FixedArray::makei(8, _ => r.half())
  } else {
    d.sharp
  }
  let distance = if iterations > 0 && r.flag() {
    let scales = FixedArray::makei(3, _ => r.half())
    ignore(r.take(32))
    scales
  } else {
    d.distance
  }
  let filter = if iterations > 0 && r.flag() {
    {
      gabor,
      iterations,
      sharp,
      distance,
      sigma: 1.0F,
      quant: if modular {
        d.quant
      } else {
        r.half()
      },
      first: r.half(),
      last: r.half(),
      border: r.half(),
    }
  } else {
    { ..d, gabor, iterations, sharp, distance, }
  }
  let sigma = if modular && iterations > 0 { r.half() } else { 1.0F }
  r.skip_extensions()
  { ..filter, sigma, }
}

///|
// Convolve in place. A completed row can replace the preceding one
// after its last read, so only two rows of temporary storage are needed.
fn Planes::gabor(
  self : Planes,
  fast : Bool,
  weights : FixedArray[Float],
) -> Unit {
  let w = self.w
  let h = self.h
  let ring = FixedArray::make(2 * w, 0.0F)
  if self.gray() && (weights[2] != weights[4] || weights[3] != weights[5]) {
    self.add_chroma()
  }
  for plane, p in self.data {
    if p.is_empty() {
      continue
    }
    let k = if plane == 0 { 2 } else if plane == 1 { 0 } else { 4 }
    let m = 1.0F / (1.0F + 4.0F * (weights[k] + weights[k + 1]))
    let side = weights[k] * m
    let edge = weights[k + 1] * m
    for y in 0..<h {
      let a = (y - 1).max(0) * w
      let b = y * w
      let c = (y + 1).min(h - 1) * w
      let at = (y & 1) * w
      // The center rows and their neighbours are clamped at the
      // visible edge. Each plane contains at least w*h samples.
      let mut last = p.unsafe_get(b)
      let mut center = last
      let mut left = p.unsafe_get(a) + p.unsafe_get(c)
      let mut mid = left
      let end = if fast { (w - 1) & -4 } else { 0 }
      for j = 0; j < end; j = j + 4 {
        let i = j + 1
        let n0 = p.unsafe_get(b + i)
        let n1 = p.unsafe_get(b + i + 1)
        let n2 = p.unsafe_get(b + i + 2)
        let n3 = p.unsafe_get(b + i + 3)
        let r0 = p.unsafe_get(a + i) + p.unsafe_get(c + i)
        let r1 = p.unsafe_get(a + i + 1) + p.unsafe_get(c + i + 1)
        let r2 = p.unsafe_get(a + i + 2) + p.unsafe_get(c + i + 2)
        let r3 = p.unsafe_get(a + i + 3) + p.unsafe_get(c + i + 3)
        ring.unsafe_set(
          at + j,
          (left + r0) * edge + ((last + n0 + mid) * side + center * m),
        )
        ring.unsafe_set(
          at + j + 1,
          (mid + r1) * edge + ((center + n1 + r0) * side + n0 * m),
        )
        ring.unsafe_set(
          at + j + 2,
          (r0 + r2) * edge + ((n0 + n2 + r1) * side + n1 * m),
        )
        ring.unsafe_set(
          at + j + 3,
          (r1 + r3) * edge + ((n1 + n3 + r2) * side + n2 * m),
        )
        last = n2
        center = n3
        left = r2
        mid = r3
      }
      for x in end..<(w - 1) {
        let next = p.unsafe_get(b + x + 1)
        let right = p.unsafe_get(a + x + 1) + p.unsafe_get(c + x + 1)
        ring.unsafe_set(
          at + x,
          if fast {
            (left + right) * edge + ((last + next + mid) * side + center * m)
          } else {
            mul_add(
              left + right,
              edge,
              mul_add(last + next + mid, side, center * m),
            )
          },
        )
        last = center
        center = next
        left = mid
        mid = right
      }
      ring.unsafe_set(
        at + w - 1,
        mul_add(
          left + mid,
          edge,
          mul_add(last + center + mid, side, center * m),
        ),
      )
      if y > 0 {
        ring.blit_to(p, src_offset=w - at, dst_offset=a, len=w)
      }
      if y == h - 1 {
        ring.blit_to(p, src_offset=at, dst_offset=b, len=w)
      }
    }
  }
}

///|
// Each sharpness value belongs to an 8x8 cell, even when several
// cells share a transform and hence the same quantization interval.
fn VImage::sharpness(wrk : VImage) -> FixedArray[Float] raise DecodeError {
  let (stride, rows) = wrk.frame.grid()
  let count = (stride + 255) >> 8
  let sigma = FixedArray::make(stride * rows, 0.0F)
  for j, region in wrk.regions {
    let base = 256 * (j % count + j / count * stride)
    let w = region.field.width
    let sharp = region.field.meta[3]
    for i, entry in region.cells {
      if entry < 0 {
        continue
      }
      let s = shapes[entry & 31]
      let at = base + i / w * stride + i % w
      let scale = wrk.frame.filter.quant *
        wrk.quant.gain /
        Float::from_int(entry >> 5)
      for y in 0..<s.h {
        for x in 0..<s.w {
          let t = sharp[i + y * w + x]
          guard t >= 0 && t <= 7 else { raise Invalid("sharpness index") }
          let width = scale * wrk.frame.filter.sharp[t]
          if width >= 0.3F {
            sigma[at + y * stride + x] = 1.0F / width
          }
        }
      }
    }
  }
  let w = (wrk.frame.width + 7) >> 3
  let h = (wrk.frame.height + 7) >> 3
  if w == stride && h == rows {
    sigma
  } else {
    FixedArray::makei(w * h, i => sigma[i / w * stride + i % w])
  }
}

///|
#inline
fn mirrored(i : Int32, size : Int32) -> Int32 {
  let x = (if i < 0 { -i - 1 } else { i }) % (2 * size)
  if x >= size {
    2 * size - x - 1
  } else {
    x
  }
}

///|
// A reflected three-pixel border suffices for all passes, including
// the twelve-neighbour pass with radius-one patches at distance two.
fn Planes::border(self : Planes, temp : Planes) -> Unit {
  let w = self.w
  let sw = temp.w
  for c in 0..<(if self.gray() { 1 } else { 3 }) {
    let p = self.data[c]
    let a = temp.data[c]
    for i in 0..<temp.h {
      let src = mirrored(i - 3, self.h) * w
      let dst = i * sw + 3
      p.blit_to(a, src_offset=src, dst_offset=dst, len=w)
      for j in 0..<3 {
        a[dst - j - 1] = p[src + mirrored(j, w)]
        a[dst + w + j] = p[src + mirrored(w + j, w)]
      }
    }
  }
}

///|
#inline
fn cross_distance(
  p : FixedArray[Float],
  i : Int32,
  j : Int32,
  step : Int32,
) -> Float {
  (p[i] - p[j]).abs() +
  (p[i - step] - p[j - step]).abs() +
  (p[i - 1] - p[j - 1]).abs() +
  (p[i + 1] - p[j + 1]).abs() +
  (p[i + step] - p[j + step]).abs()
}

///|
fn Planes::restore(
  self : Planes,
  filter : Restoration,
  scale : FixedArray[Float],
) -> Unit {
  let it = filter.iterations
  let w = self.w
  let mut active = false
  for t in scale {
    if t > 0 {
      active = true
      break
    }
  }
  if !active {
    return
  }
  let s = w + 6
  let gray = self.gray()
  let pad = Planes::new(s, self.h + 6, gray~)
  let dx = filter.distance[0]
  let dy = filter.distance[1]
  let db = filter.distance[2]
  let ds : FixedArray[Int32] = [
    -s,
    -1,
    1,
    s,
    -2 * s,
    -s - 1,
    1 - s,
    -2,
    2,
    s - 1,
    s + 1,
    2 * s,
  ]
  for phase in 0..<3 {
    if (phase == 0 && it < 3) || (phase == 2 && it < 2) {
      continue
    }
    self.border(pad)
    let l = pad.data[0]
    let a = pad.data[1]
    let b = pad.data[2]
    let factor = 1.65F *
      1.171572875F *
      (if phase == 0 {
        filter.first
      } else if phase == 1 {
        1.0F
      } else {
        filter.last
      })
    for tile, inv in scale {
      if inv == 0 {
        continue
      }
      let col = 8 * (tile % ((w + 7) >> 3))
      let row = 8 * (tile / ((w + 7) >> 3))
      for y in row..<(row + 8).min(self.h) {
        for x in col..<(col + 8).min(w) {
          let border = (x & 7) == 0 ||
            (x & 7) == 7 ||
            (y & 7) == 0 ||
            (y & 7) == 7
          let m = inv * factor * (if border { filter.border } else { 1.0F })
          let i = (y + 3) * s + 3 + x
          let mut sum = 1.0F
          let mut y0 = l[i]
          if gray {
            for k in 0..<(if phase == 0 { 12 } else { 4 }) {
              let j = i + ds[k]
              let d = if phase == 2 {
                (l[i] - l[j]).abs()
              } else {
                cross_distance(l, i, j, s)
              }
              let coeff = 1.0F - (dy * d + db * d) * m
              if coeff > 0 {
                sum += coeff
                y0 += coeff * l[j]
              }
            }
            self.data[0][y * w + x] = y0 * (1.0F / sum)
            continue
          }
          let mut x0 = a[i]
          let mut b0 = b[i]
          for k in 0..<(if phase == 0 { 12 } else { 4 }) {
            let j = i + ds[k]
            let d = if phase == 2 {
              dx * (a[i] - a[j]).abs() +
              dy * (l[i] - l[j]).abs() +
              db * (b[i] - b[j]).abs()
            } else {
              dx * cross_distance(a, i, j, s) +
              dy * cross_distance(l, i, j, s) +
              db * cross_distance(b, i, j, s)
            }
            let coeff = 1.0F - d * m
            if coeff > 0 {
              sum += coeff
              y0 += coeff * l[j]
              x0 += coeff * a[j]
              b0 += coeff * b[j]
            }
          }
          let norm = 1.0F / sum
          let pos = y * w + x
          self.data[0][pos] = y0 * norm
          self.data[1][pos] = x0 * norm
          self.data[2][pos] = b0 * norm
        }
      }
    }
  }
}

///|
// The last transform may extend past the image. Filters reflect at
// the visible edge, never at the end of a padded DCT block.
fn Planes::visible(self : Planes, width : Int32, height : Int32) -> Planes {
  if width < self.w {
    for p in self.data {
      if p.is_empty() {
        continue
      }
      for y in 1..<height {
        for x in 0..<width {
          p[width * y + x] = p[self.w * y + x]
        }
      }
    }
  }
  { w: width, h: height, data: self.data, }
}
