// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Units are half a sensor pitch. CFALayout labels rows and columns
// starting at one, so its even rows/columns have odd array indices.
fn site_shift(layout : Int32, x : Int32, y : Int32) -> (Int32, Int32) {
  let col = x & 1
  let row = y & 1
  match layout {
    2 => (0, col)
    3 => (0, -col)
    4 => (row, 0)
    5 => (-row, 0)
    6 => (-col, -row)
    7 => (col, -row)
    8 => (-col, row)
    9 => (col, row)
    _ => (0, 0)
  }
}

///|
priv struct Tap {
  dx : Int32
  dy : Int32
  offset : Int32
  u : Int32
  v : Int32
  distance2 : Int32
  weight : Double
}

///|
priv struct Kernel {
  taps : Array[Tap]
  margin : Int32
}

///|
// Fit f(u,v) = a + bu + cv in physical sensor coordinates. Store only
// the coefficients for the intercept a. Inverse fourth-power weights
// favor measured neighbors. The kernel reproduces a constant and both
// linear ramps; a collinear neighborhood falls back to a weighted mean.
fn fit_taps(taps : Array[Tap]) -> Array[Tap] {
  let mut sum = 0.0
  let mut x = 0.0
  let mut y = 0.0
  let mut xx = 0.0
  let mut xy = 0.0
  let mut yy = 0.0
  for t in taps {
    let w = t.weight
    let u = t.u.to_double()
    let v = t.v.to_double()
    sum += w
    x += w * u
    y += w * v
    xx += w * u * u
    xy += w * u * v
    yy += w * v * v
  }
  let a = xx * yy - xy * xy
  let b = y * xy - x * yy
  let c = x * xy - y * xx
  let det = sum * a + x * b + y * c
  taps.map(t => {
    let w = if det > 1.0e-10 * sum * xx * yy {
      (a + b * t.u.to_double() + c * t.v.to_double()) / det
    } else {
      1.0 / sum
    }
    { ..t, weight: t.weight * w, }
  })
}

///|
fn make_kernel(
  meta : Metadata,
  pattern : Array[Int32],
  x : Int32,
  y : Int32,
  channel : Int32,
) -> Kernel {
  let rows = meta.cfa_repeat_dim[0]
  let cols = meta.cfa_repeat_dim[1]
  let width = meta.active.width
  let taps : Array[Tap] = []
  // Visit successively larger rings. One complete period suffices even
  // when the requested color occurs only once per repeated tile.
  let limit = rows.max(cols).max(3)
  for radius in 0..<=limit {
    for dy in -radius..<=radius {
      let row = (y + dy % rows + rows) % rows * cols
      let step = if dy.abs() == radius { 1 } else { 2 * radius }
      for dx = -radius; dx <= radius; dx = dx + step {
        if pattern[row + (x + dx % cols + cols) % cols] != channel {
          continue
        }
        let (sx, sy) = site_shift(meta.cfa_layout, x + dx, y + dy)
        let u = 2 * dx + sx
        let v = 2 * dy + sy
        let distance2 = u * u + v * v
        let offset = dy * width + dx
        if distance2 == 0 {
          return {
            taps: [{ dx, dy, offset, u, v, distance2, weight: 1.0, }],
            margin: 0,
          }
        }
        let d = distance2.to_double()
        taps.push({ dx, dy, offset, u, v, distance2, weight: 1.0 / (d * d), })
      }
    }
    if taps.length() >= 8 {
      break
    }
  }
  taps.sort_by_key(t => t.distance2)
  let cutoff = taps[(taps.length() - 1).min(7)].distance2
  let near = taps.filter(t => t.distance2 <= cutoff)
  let margin = near.fold(init=0, (d, t) => d.max(t.dx.abs()).max(t.dy.abs()))
  { taps: fit_taps(near), margin, }
}

///|
priv struct PatternSource {
  mosaic : Mosaic
  pattern : Array[Int32]
  layout : Int32
  rows : Int32
  cols : Int32
  channels : Int32
  kernels : Array[Kernel]
  gains : Array[Double]
}

///|
fn PatternSource::new(
  meta : Metadata,
  mosaic : Mosaic,
  gains : Array[Double],
) -> PatternSource raise DngError {
  let pattern = meta.plane_pattern()
  let h = meta.cfa_repeat_dim[0]
  let w = meta.cfa_repeat_dim[1]
  // Odd periods and a two-site stagger repeat together only after
  // two tiles. Reuse the same coefficients for all sites of each phase.
  let rows = if meta.cfa_layout != 1 && h % 2 != 0 { h * 2 } else { h }
  let cols = if meta.cfa_layout != 1 && w % 2 != 0 { w * 2 } else { w }
  let channels = meta.color_planes
  let phases = Array::makei(rows * cols, i => {
    pattern[i / cols % h * w + i % cols % w]
  })
  for c in 0..<channels {
    let mut found = false
    for i, code in pattern {
      if code == c && i / w < mosaic.height && i % w < mosaic.width {
        found = true
        break
      }
    }
    guard found else { raise Invalid("CFA color missing from active area") }
  }
  let kernels = Array::makei(rows * cols * channels, i => {
    let phase = i / channels
    make_kernel(meta, pattern, phase % cols, phase / cols, i % channels)
  })
  let source : PatternSource = {
    mosaic,
    pattern: phases,
    layout: meta.cfa_layout,
    rows,
    cols,
    channels,
    kernels,
    gains,
  }
  if mosaic.bayer == XTrans {
    // Interpolate red-green and blue-green differences instead of blurring
    // each color independently. Only change non-green sites, so every
    // subsequent green estimate still uses the original measurements.
    for y in 0..<mosaic.height {
      for x in 0..<mosaic.width {
        let phase = y % rows * cols + x % cols
        if phases[phase] != 1 {
          mosaic.values[y * mosaic.width + x] -= source.interpolate(
            x, y, phase, 1,
          )
        }
      }
    }
  }
  source
}

///|
// At a boundary use only real sites. If an unusually sparse color has
// no visible tap in the local stencil, find its nearest visible repeat.
fn PatternSource::boundary(
  self : PatternSource,
  x : Int32,
  y : Int32,
  c : Int32,
  kernel : Kernel,
) -> Double {
  let w = self.mosaic.width
  let h = self.mosaic.height
  let mut sum = 0.0
  let mut weight = 0.0
  for t in kernel.taps {
    if x + t.dx >= 0 && x + t.dx < w && y + t.dy >= 0 && y + t.dy < h {
      let d = t.distance2.to_double()
      let a = 1.0 / (d * d)
      sum += a * self.mosaic.values[y * w + x + t.offset]
      weight += a
    }
  }
  if weight > 0.0 {
    return sum / weight
  }
  let mut best = 0x7fff_ffff
  let mut index = 0
  for i, code in self.pattern {
    let row = i / self.cols
    let col = i % self.cols
    if code != c || row >= h || col >= w {
      continue
    }
    // The combined repeat includes the stagger period. Offset the
    // origin before rounding to the closest repeat in half-site units.
    let (sx, sy) = site_shift(self.layout, col, row)
    let xx = col +
      ((2 * (x - col) - sx + self.cols) / (2 * self.cols))
      .max(0)
      .min((w - 1 - col) / self.cols) *
      self.cols
    let yy = row +
      ((2 * (y - row) - sy + self.rows) / (2 * self.rows))
      .max(0)
      .min((h - 1 - row) / self.rows) *
      self.rows
    let u = 2 * (xx - x) + sx
    let v = 2 * (yy - y) + sy
    let d = u * u + v * v
    if d < best {
      best = d
      index = yy * w + xx
    }
  }
  self.mosaic.values[index]
}

///|
fn PatternSource::interpolate(
  self : PatternSource,
  x : Int32,
  y : Int32,
  phase : Int32,
  channel : Int32,
) -> Double {
  let kernel = self.kernels[phase * self.channels + channel]
  let d = kernel.margin
  let w = self.mosaic.width
  let i = y * w + x
  if d == 0 {
    return self.mosaic.values[i]
  }
  if x < d || x >= w - d || y < d || y >= self.mosaic.height - d {
    return self.boundary(x, y, channel, kernel)
  }
  let mut sum = 0.0
  for t in kernel.taps {
    sum += t.weight * self.mosaic.values[i + t.offset]
  }
  sum
}

///|
fn PatternSource::pixel(
  self : PatternSource,
  x : Int32,
  y : Int32,
) -> (Double, Double, Double) {
  let phase = y % self.rows * self.cols + x % self.cols
  let g = self.interpolate(x, y, phase, 1)
  let base = if self.mosaic.bayer == XTrans { g } else { 0.0 }
  let r = self.interpolate(x, y, phase, 0) + base
  let b = self.interpolate(x, y, phase, 2) + base
  (
    r.clamp(min=0.0, max=self.gains[0]),
    g.clamp(min=0.0, max=self.gains[1]),
    b.clamp(min=0.0, max=self.gains[2]),
  )
}
