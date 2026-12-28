// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv enum BadSite {
  Point
  Repeated
  Block
  Line(Rect, Bool) // true for a row, false for a column
}

///|
// Looking up the padded strip in the site map avoids a pairwise search
// over rectangles. A point is repaired before the rectangular regions.
fn Rect::isolated(
  self : Rect,
  sites : Map[Int32, BadSite],
  w : Int32,
  h : Int32,
) -> Bool {
  for y in (self.y - 4).max(0)..<(self.y + self.height + 4).min(h) {
    for x in (self.x - 4).max(0)..<(self.x + self.width + 4).min(w) {
      match sites.get(y * w + x) {
        Some(Block) => return false
        Some(Line(other, _)) if other != self => return false
        _ => ()
      }
    }
  }
  true
}

///|
// Distinct offsets up to reflection and rotation, in increasing squared
// distance. A point searches only the first three groups. Unlike a marker
// repair, the cluster search excludes off-image coordinates.
let mono_rings : Array[(Int32, Int32)] = [
  (1, 1),
  (2, 0),
  (2, 2),
  (3, 1),
  (4, 0),
  (3, 3),
  (4, 2),
  (4, 4),
]

///|
fn mono_cluster(
  x : Int32,
  y : Int32,
  w : Int32,
  h : Int32,
  diagonal : Bool,
  block : Bool,
  read : (Int32) -> Int32,
  fallback : Int32,
) -> Int32 {
  for (a, b) in mono_rings {
    if !block && a > 2 {
      break
    }
    if !diagonal && (a & 1) != 0 {
      continue
    }
    let mut total = 0
    let mut n = 0
    fn add(dx : Int32, dy : Int32) -> Unit {
      let col = x + dx
      let row = y + dy
      if col >= 0 && col < w && row >= 0 && row < h {
        let code = read(row * w + col)
        if code >= 0 {
          total += code
          n += 1
        }
      }
    }
    fn rotate(u : Int32, v : Int32) -> Unit {
      add(u, v)
      add(-v, u)
      add(-u, -v)
      add(v, -u)
    }
    rotate(a, b)
    if a != b && b != 0 {
      rotate(b, a)
    }
    if n != 0 {
      return (total + n / 2) / n
    }
  }
  fallback
}

///|
fn BadPixels::mono_list(
  self : BadPixels,
  x : Int32,
  y : Int32,
  w : Int32,
  h : Int32,
  even : Bool,
  code : (Int32) -> Int32,
  valid : ((Int32) -> Bool)?,
) -> Int32 {
  fn diagonal(col : Int32, row : Int32) -> Bool {
    (((col + row) & 1) == 0) == even
  }
  fn usable(i : Int32) -> Bool {
    valid.map_or(true, defined => defined(i))
  }
  fn original(i : Int32) -> Int32 {
    if self.sites.contains(i) || !usable(i) {
      -1
    } else {
      code(i)
    }
  }
  fn point(i : Int32) -> Int32 {
    let col = i % w
    let row = i / w
    let diag = diagonal(col, row)
    if col >= 2 &&
      row >= 2 &&
      col < w - 2 &&
      row < h - 2 &&
      self.sites.get(i) is Some(Point) {
      let mut isolated = true
      for dy in -2..<3 {
        for dx in -2..<3 {
          if (dx != 0 || dy != 0) && original(i + dy * w + dx) < 0 {
            isolated = false
          }
        }
      }
      if isolated {
        return mono_point_estimate(diag, (dx, dy) => code(i + dy * w + dx))
      }
    }
    mono_cluster(col, row, w, h, diag, false, original, code(i))
  }
  // Resolve points needed by a rectangle on demand, including points
  // outside ActiveArea. Never propagate a repair from another rectangle.
  fn donor(i : Int32) -> Int32 {
    if !usable(i) {
      return -1
    }
    match self.sites.get(i) {
      Some(Point | Repeated) => point(i)
      Some(_) => -1
      None => code(i)
    }
  }
  let i = y * w + x
  match self.sites.get(i) {
    Some(Point | Repeated) => return point(i)
    Some(Line(_, row)) => {
      let mut missing = false
      let estimate = mono_line_estimate(diagonal(x, y), (dx, dy) => {
        let col = mono_edge(x + (if row { dy } else { dx }), w)
        let r = mono_edge(y + (if row { dx } else { dy }), h)
        let v = donor(r * w + col)
        if v < 0 {
          missing = true
        }
        v
      })
      if !missing {
        return estimate
      }
    }
    _ => ()
  }
  mono_cluster(x, y, w, h, diagonal(x, y), true, donor, code(i))
}
