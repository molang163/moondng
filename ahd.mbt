// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Adaptive homogeneity-directed demosaicing, after Hirakawa and Parks
// (IEEE TIP 2005, doi:10.1109/TIP.2004.838691). Each candidate carries
// G, R-G and B-G in linear camera space. This keeps directional selection
// independent of a camera profile, including for the unbalanced RAW stage.
priv struct AhdRow {
  green : FixedArray[Double]
  red : FixedArray[Double]
  blue : FixedArray[Double]
}

///|
// Four scanlines per ring. While generating green row k, we still need
// both candidates at k-3 for direction selection. Total 272 bytes/column.
priv struct Ahd {
  plane : Mosaic
  horizontal : FixedArray[AhdRow]
  vertical : FixedArray[AhdRow]
  votes : FixedArray[FixedArray[Int32]]
  red : FixedArray[FixedArray[Double]]
  blue : FixedArray[FixedArray[Double]]
  mut next : Int32
}

///|
fn Ahd::new(plane : Mosaic) -> Ahd {
  let w = plane.width
  fn rows() -> FixedArray[AhdRow] {
    FixedArray::makei(4, _ => {
      green: FixedArray::make(w, 0.0),
      red: FixedArray::make(w, 0.0),
      blue: FixedArray::make(w, 0.0),
    })
  }
  {
    plane,
    horizontal: rows(),
    vertical: rows(),
    votes: FixedArray::makei(4, _ => FixedArray::make(w, 0)),
    red: FixedArray::makei(4, _ => FixedArray::make(w, 0.0)),
    blue: FixedArray::makei(4, _ => FixedArray::make(w, 0.0)),
    next: 0,
  }
}

///|
// Eq. (6) with the five-tap filter in VI.A. Both directions share the
// measured samples. Limit ringing to the range of the two green neighbors.
fn Ahd::green(self : Ahd, y : Int32) -> Unit {
  let w = self.plane.width
  let p = self.plane.values
  let h = self.horizontal[y & 3].green
  let v = self.vertical[y & 3].green
  for x in 2..<(w - 2) {
    let i = y * w + x
    let c = p[i]
    if self.plane.bayer.channel(x, y) == 1 {
      h[x] = c
      v[x] = c
    } else {
      let gh = 0.5 * (p[i - 1] + p[i + 1]) +
        0.25 * (2.0 * c - (p[i - 2] + p[i + 2]))
      let gv = 0.5 * (p[i - w] + p[i + w]) +
        0.25 * (2.0 * c - (p[i - 2 * w] + p[i + 2 * w]))
      h[x] = gh.clamp(min=p[i - 1].min(p[i + 1]), max=p[i - 1].max(p[i + 1]))
      v[x] = gv.clamp(min=p[i - w].min(p[i + w]), max=p[i - w].max(p[i + w]))
    }
  }
}

///|
// Eq. (10). Interpolate differences at the actual red and blue sites.
fn ahd_chroma(rows : FixedArray[AhdRow], plane : Mosaic, y : Int32) -> Unit {
  let w = plane.width
  let p = plane.values
  let up = rows[(y - 1) & 3].green
  let row = rows[y & 3]
  let down = rows[(y + 1) & 3].green
  let g = row.green
  for x in 3..<(w - 3) {
    let i = y * w + x
    let channel = plane.bayer.channel(x, y)
    if channel == 1 {
      let h = (p[i - 1] - g[x - 1] + (p[i + 1] - g[x + 1])) * 0.5
      let v = (p[i - w] - up[x] + (p[i + w] - down[x])) * 0.5
      if plane.bayer.channel(x - 1, y) == 0 {
        row.red[x] = h
        row.blue[x] = v
      } else {
        row.red[x] = v
        row.blue[x] = h
      }
    } else {
      let own = p[i] - g[x]
      let nw = p[i - w - 1] - up[x - 1]
      let ne = p[i - w + 1] - up[x + 1]
      let sw = p[i + w - 1] - down[x - 1]
      let se = p[i + w + 1] - down[x + 1]
      let other = (nw + se + (ne + sw)) * 0.25
      if channel == 0 {
        row.red[x] = own
        row.blue[x] = other
      } else {
        row.red[x] = other
        row.blue[x] = own
      }
    }
  }
}

///|
// G is a brightness proxy. Use squared chroma distances throughout to
// avoid square roots. Keep the eight temporary pairs per pixel unboxed.
#valtype
priv struct AhdDistance {
  light : Double
  color : Double
}

///|
fn AhdRow::contrast(
  self : AhdRow,
  x : Int32,
  row : AhdRow,
  u : Int32,
) -> AhdDistance {
  let dr = self.red[x] - row.red[u]
  let db = self.blue[x] - row.blue[u]
  { light: (self.green[x] - row.green[u]).abs(), color: dr * dr + db * db, }
}

///|
fn AhdDistance::vote(self : AhdDistance, limit : AhdDistance) -> Int32 {
  if self.light <= limit.light && self.color <= limit.color {
    1
  } else {
    0
  }
}

///|
// Eqs. (13) and (16)-(18), radius 1 (VI.B). The two reconstructions use
// the same thresholds, learned independently for brightness and chroma.
fn Ahd::score(self : Ahd, y : Int32) -> Unit {
  let h = self.horizontal[y & 3]
  let v = self.vertical[y & 3]
  let hu = self.horizontal[(y - 1) & 3]
  let hd = self.horizontal[(y + 1) & 3]
  let vu = self.vertical[(y - 1) & 3]
  let vd = self.vertical[(y + 1) & 3]
  let votes = self.votes[y & 3]
  for x in 4..<(self.plane.width - 4) {
    let left = h.contrast(x, h, x - 1)
    let right = h.contrast(x, h, x + 1)
    let up = v.contrast(x, vu, x)
    let down = v.contrast(x, vd, x)
    let light = left.light.max(right.light).min(up.light.max(down.light))
    let color = left.color.max(right.color).min(up.color.max(down.color))
    // Keep mathematically equal neighbors tied across equivalent raw scales.
    // The absolute floor also covers cancellation in nearly equal differences.
    let limit : AhdDistance = {
      light: light + 1.0e-14 * (1.0 + light),
      color: color + 1.0e-14 * (1.0 + color),
    }
    let hs = left.vote(limit) +
      right.vote(limit) +
      h.contrast(x, hu, x).vote(limit) +
      h.contrast(x, hd, x).vote(limit)
    let vs = up.vote(limit) +
      down.vote(limit) +
      v.contrast(x, v, x - 1).vote(limit) +
      v.contrast(x, v, x + 1).vote(limit)
    votes[x] = hs - vs
  }
}

///|
// Adapt Eq. (15) with a soft decision on a 3x3 box sum of signed votes.
// Only the two differences are needed from here on.
fn Ahd::choose(self : Ahd, y : Int32) -> Unit {
  let up = self.votes[(y - 1) & 3]
  let mid = self.votes[y & 3]
  let down = self.votes[(y + 1) & 3]
  let h = self.horizontal[y & 3]
  let v = self.vertical[y & 3]
  let red = self.red[y & 3]
  let blue = self.blue[y & 3]
  for x in 5..<(self.plane.width - 5) {
    let score = up[x - 1] +
      up[x] +
      up[x + 1] +
      (mid[x - 1] + mid[x] + mid[x + 1]) +
      (down[x - 1] + down[x] + down[x + 1])
    // Blend uncertain directions. A one-neighbor mean advantage picks
    // that direction alone. The central form is symmetric under transpose.
    let delta = score.clamp(min=-9, max=9).to_double() / 18.0
    red[x] = 0.5 * (h.red[x] + v.red[x]) + delta * (h.red[x] - v.red[x])
    blue[x] = 0.5 * (h.blue[x] + v.blue[x]) + delta * (h.blue[x] - v.blue[x])
  }
}

///|
// Pipeline in ActiveArea coordinates. Row y needs the four preceding and
// following green rows. Prime at the crop, reuse overlapping rows when
// advancing (including skipped scanlines), and re-prime on a backward seek.
fn Ahd::prepare(self : Ahd, y : Int32) -> Unit {
  if y < 6 || y >= self.plane.height - 6 || self.plane.width < 13 {
    return
  }
  let start = if self.next > y + 5 { y - 4 } else { self.next.max(y - 4) }
  for k in start..<(y + 5) {
    self.green(k)
    if k >= y - 2 {
      ahd_chroma(self.horizontal, self.plane, k - 1)
      ahd_chroma(self.vertical, self.plane, k - 1)
    }
    if k >= y {
      self.score(k - 2)
    }
    if k >= y + 2 {
      self.choose(k - 3)
    }
  }
  self.next = y + 5
}

///|
// One cross-shaped median of each color difference (adapted from IV).
fn ahd_median(
  rows : FixedArray[FixedArray[Double]],
  x : Int32,
  y : Int32,
) -> Double {
  let row = rows[y & 3]
  let a = row[x - 1]
  let b = row[x + 1]
  let c = rows[(y - 1) & 3][x]
  let d = rows[(y + 1) & 3][x]
  // Discard the smallest and largest of these four, then include the center.
  let lo = a.min(b).max(c.min(d))
  let hi = a.max(b).min(c.max(d))
  row[x].clamp(min=lo.min(hi), max=lo.max(hi))
}

///|
// Anchor the filtered differences at the measured component. The outer
// six pixels lack a complete stencil and use MHC with its bilinear border.
fn Ahd::pixel(self : Ahd, x : Int32, y : Int32) -> (Double, Double, Double) {
  let plane = self.plane
  if x < 6 || x >= plane.width - 6 || y < 6 || y >= plane.height - 6 {
    return plane.mhc(x, y)
  }
  let dr = ahd_median(self.red, x, y)
  let db = ahd_median(self.blue, x, y)
  let c = plane.values[y * plane.width + x]
  match plane.bayer.channel(x, y) {
    0 => (c, c - dr, c - dr + db)
    1 => (c + dr, c, c + db)
    _ => (c - db + dr, c - db, c)
  }
}
