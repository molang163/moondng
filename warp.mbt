// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// WarpRectilinear in OpcodeList3 (DNG 1.7.1 pp. 106–108). The first plane
// may describe the whole image, or each channel may have its own geometry.
priv struct Warp {
  center : OpticalCenter
  curves : Array[FixedArray[Double]]
  low : Double
  high : Double
  required : Bool
}

///|
fn Tiff::warp(
  self : Tiff,
  pos : Int32,
  size : Int32,
  active : Rect,
  required : Bool,
) -> Warp? raise DngError {
  guard size >= 4 else { raise Invalid("truncated WarpRectilinear") }
  let n = self.word(pos)
  guard (n == 1 || n == 3) && size == 20 + 48 * n else {
    raise Invalid("invalid WarpRectilinear size or planes")
  }
  let center = self.optical_center(pos + 4 + 48 * n, active)
  let curves = []
  let mut low = 1.0e10
  let mut high = 0.0
  for c in 0..<n {
    let start = pos + 4 + 48 * c
    let k = FixedArray::makei(6, i => self.opcode_double(start + 8 * i))
    // A sufficient test for strictly increasing radius: the Bernstein
    // coefficients of d(r*f(r²))/dr are all positive on 0 <= r² <= 1.
    let a = k[0]
    let b = k[1]
    let d = k[2]
    let e = k[3]
    guard k[4] == 0.0 &&
      k[5] == 0.0 &&
      a > 0.0 &&
      a + b > 0.0 &&
      a + 2.0 * b + 5.0 * d / 3.0 > 0.0 &&
      a + 3.0 * b + 5.0 * d + 7.0 * e > 0.0 else {
      if !required {
        return None
      }
      raise Unsupported("non-radial or unverified WarpRectilinear curve")
    }
    // The Bernstein convex hull also bounds the source rows we will
    // need simultaneously. Guard the bound before converting to Int32.
    for v in [a, a + b / 3.0, a + (2.0 * b + d) / 3.0, a + b + d + e] {
      guard v > 0.0 && v <= 16.0 else {
        if !required {
          return None
        }
        raise Unsupported("extreme WarpRectilinear scale")
      }
      low = low.min(v)
      high = high.max(v)
    }
    curves.push(k)
  }
  Some({ center, curves, low, high, required, })
}

///|
fn Warp::position(
  self : Warp,
  x : Int32,
  y : Int32,
  channel : Int32,
) -> (Double, Double) {
  let center = self.center
  let dx = x.to_double() - center.cx
  let dy = y.to_double() - center.cy
  let q = (dx * dx + dy * dy) * center.scale
  let k = self.curves[if self.curves.length() == 1 { 0 } else { channel }]
  let f = k[0] + q * (k[1] + q * (k[2] + q * k[3]))
  (center.cx + dx * f, center.cy + dy * f)
}

///|
/// Resolve a display pixel to a stored sensor site. For a warped RGB image
/// this is the nearest site to the green channel's sampling position.
/// The other channels can be at different, fractional source positions.
pub fn RawImage::source_position(
  self : RawImage,
  x : Int32,
  y : Int32,
  orientation? : Int32,
  stage~ : Stage = SRGB,
  lens~ : Bool = true,
) -> (Int32, Int32)? {
  let meta = self.meta
  guard meta.crop.sensor_position(x, y, orientation.unwrap_or(meta.orientation))
    is Some((sx, sy)) else {
    return None
  }
  guard stage != Sensor && self.lens.warp is Some(op) && (lens || op.required) else {
    return Some((sx, sy))
  }
  let a = meta.active
  let (u, v) = op.position(sx - a.x, sy - a.y, 1)
  Some(
    (
      a.x + (u + 0.5).to_int().clamp(min=0, max=a.width - 1),
      a.y + (v + 0.5).to_int().clamp(min=0, max=a.height - 1),
    ),
  )
}

///|
// Keep only the span of reconstructed scanlines touched by one output row.
// The two row bounds are monotone because both scale bounds are positive.
priv struct WarpRows {
  op : Warp
  width : Int32
  height : Int32
  rows : FixedArray[FixedArray[Double]]
  mut next : Int32
}

///|
fn WarpRows::new(op : Warp, w : Int32, h : Int32) -> WarpRows raise DngError {
  let cy = op.center.cy
  let span = (op.high - op.low) * cy.max((h - 1).to_double() - cy)
  let n = (span.to_int() + 7).min(h)
  guard n <= 12_000_000 / w else {
    raise Unsupported("WarpRectilinear needs too many buffered scanlines")
  }
  let rows = FixedArray::makei(n, _ => FixedArray::make(3 * w, 0.0))
  { op, width: w, height: h, rows, next: 0, }
}

///|
fn WarpRows::prepare(
  self : WarpRows,
  source : Reconstruction,
  y : Int32,
  before : Array[RgbCorrection],
  gains : Array[Double],
) -> Unit {
  let cy = self.op.center.cy
  let dy = y.to_double() - cy
  let a = cy + dy * self.op.low
  let b = cy + dy * self.op.high
  let last = self.height - 1
  // One guard row on each side covers roundoff at integral coordinates.
  let first = (a.min(b).to_int().clamp(min=0, max=last) - 2).max(0)
  let end = (a.max(b).to_int().clamp(min=0, max=last) + 4).min(self.height)
  for row in self.next.max(first)..<end {
    source.prepare(row)
    let dst = self.rows[row % self.rows.length()]
    for x in 0..<self.width {
      let (r, g, b) = source.pixel(x, row)
      let (r, g, b) = if !before.is_empty() {
        correct_rgb(before, x, row, self.width, self.height, gains, r, g, b)
      } else {
        (r, g, b)
      }
      dst[3 * x] = r
      dst[3 * x + 1] = g
      dst[3 * x + 2] = b
    }
  }
  self.next = end
}

///|
// Separable Catmull-Rom interpolation. Replicate boundary pixels.
fn cubic(a : Double, b : Double, c : Double, d : Double, t : Double) -> Double {
  b +
  0.5 *
  t *
  (c - a + t * (2.0 * a - 5.0 * b + 4.0 * c - d + t * (d - a + 3.0 * (b - c))))
}

///|
fn WarpRows::sample(self : WarpRows, x : Int32, y : Int32, c : Int32) -> Double {
  let (u, v) = self.op.position(x, y, c)
  let sx = u.clamp(min=0.0, max=(self.width - 1).to_double())
  let sy = v.clamp(min=0.0, max=(self.height - 1).to_double())
  let i = sx.to_int()
  let j = sy.to_int()
  let t = sx - i.to_double()
  let x0 = (i - 1).max(0) * 3 + c
  let x1 = i * 3 + c
  let x2 = (i + 1).min(self.width - 1) * 3 + c
  let x3 = (i + 2).min(self.width - 1) * 3 + c
  fn line(k : Int32) -> Double {
    let row = self.rows[k % self.rows.length()]
    cubic(row[x0], row[x1], row[x2], row[x3], t)
  }
  cubic(
    line((j - 1).max(0)),
    line(j),
    line((j + 1).min(self.height - 1)),
    line((j + 2).min(self.height - 1)),
    sy - j.to_double(),
  )
}
