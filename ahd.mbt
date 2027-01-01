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
  // A ring slot always has the same Bayer phase. These alias red and
  // blue in the order needed by the interpolation along/across the row.
  sampled : FixedArray[Double]
  other : FixedArray[Double]
  sampled_x : Int32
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
    FixedArray::makei(4, y => {
      let sampled_x = if plane.bayer.channel(0, y) == 1 { 1 } else { 0 }
      let red = FixedArray::make(w, 0.0)
      let blue = FixedArray::make(w, 0.0)
      let red_row = plane.bayer.channel(sampled_x, y) == 0
      {
        green: FixedArray::make(w, 0.0),
        red,
        blue,
        sampled: if red_row {
          red
        } else {
          blue
        },
        other: if red_row {
          blue
        } else {
          red
        },
        sampled_x,
      }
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
// The endpoints need ordering only when the filter overshoots them.
#inline
fn ahd_between(value : Double, a : Double, b : Double) -> Double {
  if value < a && value < b {
    a.min(b)
  } else if value > a && value > b {
    a.max(b)
  } else {
    value
  }
}

///|
// Eq. (6) with the five-tap filter in VI.A. Both directions share the
// measured samples. Limit ringing to the range of the two green neighbors.
fn Ahd::green(self : Ahd, y : Int32) -> Unit {
  let w = self.plane.width
  let p = self.plane.values
  let h = self.horizontal[y & 3]
  let v = self.vertical[y & 3]
  for x in 2..<(w - 2) {
    let i = y * w + x
    let c = p[i]
    if (x & 1) != h.sampled_x {
      h.green[x] = c
      v.green[x] = c
    } else {
      let left = p[i - 1]
      let right = p[i + 1]
      let up = p[i - w]
      let down = p[i + w]
      let gh = 0.5 * (left + right) + 0.25 * (2.0 * c - (p[i - 2] + p[i + 2]))
      let gv = 0.5 * (up + down) +
        0.25 * (2.0 * c - (p[i - 2 * w] + p[i + 2 * w]))
      let hg = ahd_between(gh, left, right)
      let vg = ahd_between(gv, up, down)
      h.green[x] = hg
      v.green[x] = vg
      h.sampled[x] = c - hg
      v.sampled[x] = c - vg
    }
  }
}

///|
// Eq. (10). The green pass has already computed the difference at each
// measured red/blue site. Only read those sites, including on adjacent rows.
fn ahd_chroma(rows : FixedArray[AhdRow], y : Int32) -> Unit {
  let up = rows[(y - 1) & 3].sampled
  let row = rows[y & 3]
  let down = rows[(y + 1) & 3].sampled
  let along = row.sampled
  for x in 3..<(along.length() - 3) {
    if (x & 1) != row.sampled_x {
      along[x] = (along[x - 1] + along[x + 1]) * 0.5
      row.other[x] = (up[x] + down[x]) * 0.5
    } else {
      row.other[x] = (up[x - 1] + down[x + 1] + (up[x + 1] + down[x - 1])) *
        0.25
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
#inline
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
// Take the smaller of the two directional maxima. Distances are already
// non-negative. Keep equal neighbors tied across equivalent raw scales,
// including an absolute floor for differences near zero.
#inline
fn ahd_limit(a : Double, b : Double, c : Double, d : Double) -> Double {
  let h = if a > b { a } else { b }
  let v = if c > d { c } else { d }
  let limit = if h < v { h } else { v }
  limit + 1.0e-14 * (1.0 + limit)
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
  // Both distances are symmetric. Reuse the gap on the right as the
  // next pixel's left gap.
  let mut left = h.contrast(4, h, 3)
  let mut vleft = v.contrast(4, v, 3)
  for x in 4..<(self.plane.width - 4) {
    let right = h.contrast(x, h, x + 1)
    let vright = v.contrast(x, v, x + 1)
    let up = v.contrast(x, vu, x)
    let down = v.contrast(x, vd, x)
    let limit : AhdDistance = {
      light: ahd_limit(left.light, right.light, up.light, down.light),
      color: ahd_limit(left.color, right.color, up.color, down.color),
    }
    let hs = left.vote(limit) +
      right.vote(limit) +
      h.contrast(x, hu, x).vote(limit) +
      h.contrast(x, hd, x).vote(limit)
    let vs = up.vote(limit) +
      down.vote(limit) +
      vleft.vote(limit) +
      vright.vote(limit)
    votes[x] = hs - vs
    left = right
    vleft = vright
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
  let mut left = up[4] + mid[4] + down[4]
  let mut center = up[5] + mid[5] + down[5]
  for x in 5..<(self.plane.width - 5) {
    let right = up[x + 1] + mid[x + 1] + down[x + 1]
    let score = left + center + right
    left = center
    center = right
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
      ahd_chroma(self.horizontal, k - 1)
      ahd_chroma(self.vertical, k - 1)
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
#inline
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
  ahd_between(row[x], lo, hi)
}

///|
// Anchor the filtered differences at the measured component. The outer
// six pixels lack a complete stencil and use MHC with its bilinear border.
fn Ahd::pixel(self : Ahd, x : Int32, y : Int32) -> RGB {
  let plane = self.plane
  if x < 6 || x >= plane.width - 6 || y < 6 || y >= plane.height - 6 {
    return plane.mhc(x, y)
  }
  let dr = ahd_median(self.red, x, y)
  let db = ahd_median(self.blue, x, y)
  let c = plane.values[y * plane.width + x]
  match plane.bayer.channel(x, y) {
    0 => RGB(c, c - dr, c - dr + db)
    1 => RGB(c + dr, c, c + db)
    _ => RGB(c - db + dr, c - db, c)
  }
}
