// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Offset from the reference into another frame, in full sensor pixels.
#derive(Debug, Eq, ToJson)
pub struct Motion {
  dx : Double
  dy : Double
}

///|
/// A rejected frame never contributes, even where individual pixels match.
pub struct Alignment {
  usable : Bool
  global : Motion
  priv field : Grid
}

///|
// One sample per Bayer cell gives a comparable brightness signal without
// demosaicing or confusing a green site for red after an odd translation.
priv struct Gray {
  w : Int32
  h : Int32
  pixels : FixedArray[Int32]
}

///|
fn Frame::pyramid(self : Frame, gain~ : Double = 1.0) -> Array[Gray] {
  let w = self.w / 2
  let h = self.h / 2
  let pixels = FixedArray::make(w * h, 0)
  // Match a brighter exposure against the short frame amplified to the
  // same scale. Clamp before reducing, so clipped areas agree at all levels.
  let s = self.scale * 16384.0 * gain
  for y in 0..<h {
    let row = self.origin + 2 * y * self.pitch
    for x in 0..<w {
      let i = row + x * 2
      let j = i + self.pitch
      let sum = self.above_black(i, 0) +
        self.above_black(i + 1, 1) +
        self.above_black(j, 2) +
        self.above_black(j + 1, 3)
      pixels[y * w + x] = (sum * s).clamp(min=-65535.0, max=65535.0).to_int()
    }
  }
  let result : Array[Gray] = [{ w, h, pixels, }]
  while result.length() < 5 {
    let prev = result[result.length() - 1]
    if prev.w.min(prev.h) < 64 {
      break
    }
    let w = prev.w / 2
    let h = prev.h / 2
    let a = prev.pixels
    let pixels = FixedArray::make(w * h, 0)
    for y in 0..<h {
      for x in 0..<w {
        let i = 2 * (y * prev.w + x)
        let j = i + prev.w
        pixels[y * w + x] = (a[i] + a[i + 1] + a[j] + a[j + 1] + 2) >> 2
      }
    }
    result.push({ w, h, pixels, })
  }
  result
}

///|
// A small scene signature excludes an unrelated sharp photo. Subtract
// expected noise energy before ranking detail in the remaining candidates.
fn Frame::signature(self : Frame) -> (Array[Double], Double) {
  let cells = Array::make(64, 0.0)
  let counts = FixedArray::make(64, 0)
  let mut score = 0.0
  let stride = (self.w.max(self.h) / 144).max(2) & -2
  for y = 0; y + 1 < self.h; y = y + stride {
    for x = 0; x + 1 < self.w; x = x + stride {
      let k = y * 8 / self.h * 8 + x * 8 / self.w
      let i = self.origin + y * self.pitch + x
      let j = i + self.pitch
      let v = (
          self.signal(i, 0) +
          self.signal(i + 1, 1) +
          self.signal(j, 2) +
          self.signal(j + 1, 3)
        ) *
        0.25
      cells[k] += v
      counts[k] += 1
      if x + 3 < self.w && y + 3 < self.h {
        // The first phase alone can be dark or saturated. Use all
        // four filters, always taking a derivative within one phase.
        for phase in 0..<4 {
          let p = i + (phase >> 1) * self.pitch + (phase & 1)
          let a = self.signal(p, phase)
          let gx = self.signal(p + 2, phase) - a
          let gy = self.signal(p + 2 * self.pitch, phase) - a
          score += (gx * gx + gy * gy - 4.0 * self.noise[phase].variance(a)).clamp(
            min=-0.01,
            max=0.04,
          )
        }
      }
    }
  }
  for k in 0..<64 {
    cells[k] /= counts[k].max(1).to_double()
  }
  (cells, score)
}

///|
fn choose(frames : Array[Frame]) -> Int32 {
  let stats = frames.map(f => f.signature())
  let distances = stats.map(item => {
    let d = stats.map(other => {
      let mut sum = 0.0
      for k in 0..<64 {
        sum += (item.0[k] - other.0[k]).abs()
      }
      sum / 64.0
    })
    d.sort()
    d[d.length() / 2]
  })
  let limit = 0.005 + 2.0 * distances.fold(init=1.0, (x, y) => x.min(y))
  let mut best = -1
  for i, d in distances {
    if d <= limit && (best < 0 || stats[i].1 > stats[best].1) {
      best = i
    }
  }
  // A bad linearization table can put every distance above the cutoff.
  // Only then prefer the signature closest to the black-to-white range.
  if best < 0 {
    let mut least = 0.0
    for i, (cells, _) in stats {
      let mut excess = 0.0
      for v in cells {
        excess += (v - v.clamp(min=0.0, max=1.0)).abs()
      }
      if i == 0 || excess < least {
        best = i
        least = excess
      }
    }
  }
  best
}

///|
// The search windows are clipped to the overlap. Both the reference and
// candidate must still cover at least half the patch on each axis.
priv struct Patch {
  x0 : Int32
  x1 : Int32
  y0 : Int32
  y1 : Int32
  step : Int32
}

///|
fn Patch::cost(
  self : Patch,
  a : Gray,
  b : Gray,
  dx : Int32,
  dy : Int32,
) -> Double {
  let x0 = self.x0.max(-dx)
  let y0 = self.y0.max(-dy)
  let x1 = self.x1.min(a.w - dx)
  let y1 = self.y1.min(a.h - dy)
  if 2 * (x1 - x0) < self.x1 - self.x0 || 2 * (y1 - y0) < self.y1 - self.y0 {
    return 1.0e12
  }
  let s = self.step
  let offset = dy * a.w + dx
  // Both pyramids have the same geometry. The patch lies inside a and
  // the clipped limits above keep every shifted sample inside b.
  let left = a.pixels
  let right = b.pixels
  let mut sum = 0.0
  for y = y0; y < y1; y = y + s {
    let row = y * a.w
    let mut line = 0
    for x = row + x0; x < row + x1; x = x + s {
      line += (left.unsafe_get(x) - right.unsafe_get(x + offset)).abs()
    }
    sum += line.to_double()
  }
  let count = (x1 - x0 + s - 1) / s * ((y1 - y0 + s - 1) / s)
  sum / count.to_double()
}

///|
fn refine(left : Double, center : Double, right : Double) -> Double {
  let curve = left + right - 2.0 * center
  if curve <= 0.0 || left >= 1.0e12 || right >= 1.0e12 {
    return 0.0
  }
  let sub = (left - right) * 0.5 / curve
  // Avoid resampling perfectly registered noisy images.
  if sub.abs() < 0.1 {
    0.0
  } else {
    sub.clamp(min=-0.5, max=0.5)
  }
}

///|
// At the finest level, fit both components together. Symmetric gradients
// keep independent reference noise from pulling the fit toward either
// image. Discard large changes unsupported by a local edge.
fn Patch::flow(
  self : Patch,
  a : Gray,
  b : Gray,
  bx : Int32,
  by : Int32,
  sigma : Double,
) -> Motion? {
  let w = a.w
  let x0 = self.x0.max(1 - bx.min(0))
  let y0 = self.y0.max(1 - by.min(0))
  let x1 = self.x1.min(w - 1 - bx.max(0))
  let y1 = self.y1.min(a.h - 1 - by.max(0))
  let mut xx = 0.0
  let mut yy = 0.0
  let mut xy = 0.0
  let mut xt = 0.0
  let mut yt = 0.0
  let mut count = 0
  let left = a.pixels
  let right = b.pixels
  for y = y0; y < y1; y = y + self.step {
    for x = x0; x < x1; x = x + self.step {
      let i = y * w + x
      let j = i + by * w + bx
      let gx = (left[i + 1] - left[i - 1] + right[j + 1] - right[j - 1]).to_double() *
        0.25
      let gy = (left[i + w] - left[i - w] + right[j + w] - right[j - w]).to_double() *
        0.25
      let t = (left[i] - right[j]).to_double()
      if t.abs() > gx.abs() + gy.abs() + sigma * 3.5 {
        continue
      }
      xx += gx * gx
      yy += gy * gy
      xy += gx * gy
      xt += gx * t
      yt += gy * t
      count += 1
    }
  }
  let det = xx * yy - xy * xy
  if count < 12 ||
    det <= 0.01 * (xx + yy) * (xx + yy) ||
    det <= (xx + yy) * count.to_double() * sigma * sigma * 0.18 {
    return None
  }
  let dx = (xt * yy - yt * xy) / det
  let dy = (yt * xx - xt * xy) / det
  if dx.abs() > 0.95 || dy.abs() > 0.95 {
    return None
  }
  let dx = if dx.abs() < 0.055 { 0.0 } else { dx }
  let dy = if dy.abs() < 0.055 { 0.0 } else { dy }
  Some({ dx: (bx.to_double() + dx) * 2.0, dy: (by.to_double() + dy) * 2.0, })
}

///|
fn Patch::search(
  self : Patch,
  a : Gray,
  b : Gray,
  guess : Motion,
  radius : Int32,
  scale : Int32,
  prior : Double,
) -> Motion {
  let s = scale.to_double()
  let cx = (guess.dx / s).round().to_int()
  let cy = (guess.dy / s).round().to_int()
  let mut bx = cx
  let mut by = cy
  let initial = self.cost(a, b, cx, cy)
  let mut best = initial
  for dy in (cy - radius)..<=(cy + radius) {
    for dx in (cx - radius)..<=(cx + radius) {
      if dx == cx && dy == cy {
        continue
      }
      let cost = self.cost(a, b, dx, dy)
      if cost < best {
        bx = dx
        by = dy
        best = cost
      }
    }
  }
  if best >= 1.0e12 {
    return guess
  }
  if scale == 2 &&
    prior == 0.0 &&
    self.flow(a, b, bx, by, best.max(10.0)) is Some(motion) {
    return motion
  }
  if prior > 0.0 && initial <= best * 1.05 + prior {
    return guess
  }
  let x = refine(self.cost(a, b, bx - 1, by), best, self.cost(a, b, bx + 1, by))
  let y = refine(self.cost(a, b, bx, by - 1), best, self.cost(a, b, bx, by + 1))
  { dx: (bx.to_double() + x) * s, dy: (by.to_double() + y) * s, }
}

///|
priv struct Grid {
  cols : Int32
  rows : Int32
  step : Int32
  offsets : FixedArray[Motion]
}

///|
fn Grid::get(self : Grid, x : Int32, y : Int32) -> Motion {
  let col = (x / self.step).clamp(min=0, max=self.cols - 1)
  let row = (y / self.step).clamp(min=0, max=self.rows - 1)
  self.offsets[row * self.cols + col]
}

///|
/// Translation for a site relative to ActiveArea. The nearest block is
/// returned for coordinates outside the image.
pub fn Alignment::at(self : Alignment, x : Int32, y : Int32) -> Motion {
  self.field.get(x, y)
}

///|
let zero : Motion = { dx: 0.0, dy: 0.0, }

///|
fn constant(m : Motion, usable : Bool) -> Alignment {
  { usable, global: m, field: { cols: 1, rows: 1, step: 1, offsets: [m], }, }
}

///|
// At low resolution a camera translation should explain most of the
// large-scale contrast. Allow for the noise left after box filtering.
fn matches(
  a : Gray,
  b : Gray,
  m : Motion,
  scale : Int32,
  noise : Noise,
) -> Bool {
  let s = scale.to_double()
  let dx = (m.dx / s).round().to_int()
  let dy = (m.dy / s).round().to_int()
  let mut mean = 0.0
  for v in a.pixels {
    mean += v.to_double()
  }
  mean /= a.pixels.length().to_double()
  let mut spread = 0.0
  for v in a.pixels {
    spread += (v.to_double() - mean).abs()
  }
  spread /= a.pixels.length().to_double()
  let patch = Patch::{ x0: 0, y0: 0, x1: a.w, y1: a.h, step: 1, }
  let residual = patch.cost(a, b, dx, dy)
  let sigma = noise.variance(mean / 65536.0).sqrt() * 65536.0 / s
  residual < 0.85 * spread + 3.0 * sigma + 50.0
}

///|
fn align(
  a : Array[Gray],
  b : Array[Gray],
  noise : Noise,
  top : Int32,
  end : Int32,
) -> Alignment {
  let last = a.length() - 1
  let mut global = zero
  for k = last; k >= 0; k = k - 1 {
    let gray = a[k]
    let patch = Patch::{
      x0: 0,
      x1: gray.w,
      y0: 0,
      y1: gray.h,
      step: (gray.w.max(gray.h) / 96).max(1),
    }
    global = patch.search(
      gray,
      b[k],
      global,
      if k == last {
        6
      } else {
        2
      },
      2 << k,
      0.0,
    )
  }
  if !matches(a[last], b[last], global, 2 << last, noise) {
    return constant(global, false)
  }
  let mut field = constant(global, true).field
  for k = last.min(2); k >= 0; k = k - 1 {
    let gray = a[k]
    let scale = 2 << k
    let step = 16 * scale
    let cols = (gray.w + 15) / 16
    let rows = (gray.h + 15) / 16
    let offsets = FixedArray::make(cols * rows, global)
    let prior = 65536.0 / scale.to_double() * noise.variance(0.08).sqrt() * 0.08 +
      0.5
    for row in 0..<rows {
      // Each pyramid level rounds down to complete cells. The last
      // matching row also supplies every leftover sensor row below it.
      if (row + 1 < rows && (row + 1) * step <= top) || row * step >= end {
        continue
      }
      for col in 0..<cols {
        let x = col * 16 + 8
        let y = row * 16 + 8
        let guess = field.get(x * scale, y * scale)
        let patch = Patch::{
          x0: (x - 12).max(0),
          x1: (x + 12).min(gray.w),
          y0: (y - 12).max(0),
          y1: (y + 12).min(gray.h),
          step: if k == 0 {
            2
          } else {
            1
          },
        }
        offsets[row * cols + col] = patch.search(
          gray,
          b[k],
          guess,
          if k == 0 {
            1
          } else {
            2
          },
          scale,
          prior,
        )
      }
    }
    field = { cols, rows, step, offsets, }
  }
  { usable: true, global, field, }
}
