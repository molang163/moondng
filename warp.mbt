// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DNG 1.7.1 pp. 106–110, 120–121. Each curve describes either the
// whole image or a single image plane. Only streaming curves use low/high.
priv struct Warp {
  center : OpticalCenter
  curves : Array[FixedArray[Double]]
  kind : Int32
  reciprocal : Bool
  streaming : Bool
  low : Double
  high : Double
}

///|
// Bound both the scale f and the derivative of r*f on a box. For the
// division model, the derivative is (f-r*f') / f². Fisheye uses atan(r)
// instead of r, so only the sign of its angular derivative matters.
fn valid_warp_curve(
  k : FixedArray[Double],
  kind : Int32,
  reciprocal : Bool,
  center : OpticalCenter,
  active : Rect,
) -> Bool {
  let degree = if kind == 14 { 14 } else { 3 }
  let (ty, tx) = if kind == 2 {
    (0.0, 0.0)
  } else {
    (k[degree + 1], k[degree + 2])
  }
  let side = active.width.max(active.height).to_double()
  // Leave room for powers and pixel offsets, including fractional probes
  // just outside the first and last pixel centers.
  guard k.all(v => (v * side * 256.0).is_finite()) else { return false }
  // Bound the cost of a degenerate or numerically ambiguous curve.
  let mut budget = 4096
  fn check(
    x0 : Double,
    x1 : Double,
    y0 : Double,
    y1 : Double,
    depth : Int32,
  ) -> Bool {
    budget -= 1
    guard budget >= 0 else { return false }
    let x = 0.0.clamp(min=x0, max=x1)
    let y = 0.0.clamp(min=y0, max=y1)
    let near = x * x + y * y
    let far = (x0 * x0).max(x1 * x1) + (y0 * y0).max(y1 * y1)
    let (lo, hi) = if kind == 14 {
      (
        near.sqrt().clamp(min=k[17], max=k[18]),
        far.sqrt().clamp(min=k[17], max=k[18]),
      )
    } else {
      (near, far)
    }
    // Interval Horner evaluation on nonnegative radii. Subdivide only
    // when the bounds cannot certify the whole region at once.
    let mut f = 0.0
    let mut upper = 0.0
    let mut d = 0.0
    let mut slope = 0.0
    for i = degree; i >= 0; i = i - 1 {
      let power = if kind == 14 { i } else { 2 * i }
      let factor = if reciprocal { 1 - power } else { 1 + power }
      f = k[i] + f * (if f < 0.0 { hi } else { lo })
      upper = k[i] + upper * (if upper < 0.0 { lo } else { hi })
      // Write D(z) = D(lo) + (z-lo)*slope(z) to keep the bound
      // tight near a shallow minimum of the radial derivative.
      slope = d + slope * (if slope < 0.0 { hi } else { lo })
      d = factor.to_double() * k[i] + d * lo
    }
    d += (hi - lo) * slope.min(0.0)
    if f > 0.0 && d > 0.0 && (!reciprocal || (2.0 * side / f).is_finite()) {
      if tx == 0.0 && ty == 0.0 {
        return true
      }
      if reciprocal {
        f = 1.0 / upper
        d = d / upper / upper
      }
      // In the radial and perpendicular basis, the symmetric Jacobian
      // has diagonal (d+6p, f+2p) and off-diagonal 2q. Positive definiteness
      // throughout the image implies injectivity and increasing axes.
      let p = (tx * x0).min(tx * x1) + (ty * y0).min(ty * y1)
      let q = ((ty * x0).min(ty * x1) - (tx * y0).max(tx * y1))
        .abs()
        .max(((ty * x0).max(ty * x1) - (tx * y0).min(tx * y1)).abs())
      // Outside the valid range, r*f(clamp(r)) has derivative f.
      if kind == 14 && (near.sqrt() < k[17] || far.sqrt() > k[18]) {
        d = d.min(f)
      }
      let a = d + 6.0 * p
      let b = f + 2.0 * p
      if a > 0.0 && b > 0.0 && a.sqrt() * b.sqrt() > 2.0 * q {
        return true
      }
    }
    guard depth > 0 else { return false }
    if x1 - x0 >= y1 - y0 {
      let mid = (x0 + x1) * 0.5
      check(x0, mid, y0, y1, depth - 1) && check(mid, x1, y0, y1, depth - 1)
    } else {
      let mid = (y0 + y1) * 0.5
      check(x0, x1, y0, mid, depth - 1) && check(x0, x1, mid, y1, depth - 1)
    }
  }
  if tx == 0.0 && ty == 0.0 {
    let far = if kind == 2 { @math.atan(1.0) } else { 1.0 }
    return check(0.0, far, 0.0, 0.0, 48)
  }
  let scale = center.scale.sqrt()
  check(
    -center.cx * scale,
    ((active.width - 1).to_double() - center.cx) * scale,
    -center.cy * scale,
    ((active.height - 1).to_double() - center.cy) * scale,
    48,
  )
}

///|
fn Tiff::warp(
  self : Tiff,
  pos : Int32,
  size : Int32,
  active : Rect,
  required : Bool,
  channels : Int32,
  kind~ : Int32 = 1,
) -> Warp? raise DngError {
  let count = match kind {
    1 => 6
    2 => 4
    14 => 19
    _ => raise Unsupported("unknown warp opcode")
  }
  guard size >= 4 else { raise Invalid("truncated warp") }
  let n = self.word(pos)
  let stride = 8 * count
  let extra = if kind == 14 { 24 } else { 20 }
  guard n > 0 && (n == 1 || n == channels) && size == extra + stride * n else {
    raise Invalid("invalid warp size or planes")
  }
  let end = pos + 4 + stride * n
  let center = self.optical_center(end, active)
  let reciprocal = kind == 14 && self.word(end + 16) != 0
  let curves = []
  let mut streaming = kind == 1
  let mut low = 16.0
  let mut high = 0.0
  for c in 0..<n {
    let start = pos + 4 + stride * c
    let k = FixedArray::makei(count, i => self.real64(start + 8 * i))
    guard kind != 14 || (k[17] >= 0.0 && k[17] < k[18] && k[18] <= 1.0) else {
      raise Invalid("invalid WarpRectilinear2 radius range")
    }
    guard valid_warp_curve(k, kind, reciprocal, center, active) else {
      if !required {
        return None
      }
      raise Unsupported("non-increasing or unbounded warp curve")
    }
    // The Bernstein convex hull bounds the scanlines needed for each
    // output row. Wider or tangential curves use the full image instead.
    if streaming {
      let a = k[0]
      let b = k[1]
      let d = k[2]
      streaming = k[4] == 0.0 && k[5] == 0.0
      for v in [a, a + b / 3.0, a + (2.0 * b + d) / 3.0, a + b + d + k[3]] {
        low = low.min(v)
        high = high.max(v)
      }
      streaming = streaming && low > 0.0 && high <= 16.0
    }
    curves.push(k)
  }
  Some({ center, curves, kind, reciprocal, streaming, low, high, })
}

///|
#valtype
priv struct WarpPoint {
  u : Double
  v : Double
}

///|
fn Warp::position(
  self : Warp,
  x : Int32,
  y : Int32,
  channel : Int32,
) -> WarpPoint {
  self.position_at(x.to_double(), y.to_double(), channel)
}

///|
fn Warp::position_at(
  self : Warp,
  x : Double,
  y : Double,
  channel : Int32,
) -> WarpPoint {
  let center = self.center
  let dx = x - center.cx
  let dy = y - center.cy
  let q = (dx * dx + dy * dy) * center.scale
  let k = self.curves[if self.curves.length() == 1 { 0 } else { channel }]
  if self.kind == 2 {
    if q == 0.0 {
      return { u: center.cx, v: center.cy, }
    }
    let r = q.sqrt()
    let theta = @math.atan(r)
    let t = theta * theta
    let f = theta / r * (k[0] + t * (k[1] + t * (k[2] + t * k[3])))
    return { u: center.cx + dx * f, v: center.cy + dy * f, }
  }
  let f = if self.kind == 14 {
    let r = q.sqrt().clamp(min=k[17], max=k[18])
    let mut f = k[14]
    for i = 13; i >= 0; i = i - 1 {
      f = k[i] + r * f
    }
    if self.reciprocal {
      1.0 / f
    } else {
      f
    }
  } else {
    k[0] + q * (k[1] + q * (k[2] + q * k[3]))
  }
  let i = if self.kind == 14 { 15 } else { 4 }
  let u = center.cx + dx * f
  let v = center.cy + dy * f
  if self.streaming || (k[i] == 0.0 && k[i + 1] == 0.0) {
    return { u, v, }
  }
  // With offsets in pixels, the quadratic terms only need one factor 1/m.
  let scale = center.scale.sqrt()
  let xy = scale * (2.0 * dx * dy)
  let xx = scale * (dx * dx)
  let yy = scale * (dy * dy)
  {
    u: u + (k[i] * xy + k[i + 1] * (3.0 * xx + yy)),
    v: v + (k[i + 1] * xy + k[i] * (xx + 3.0 * yy)),
  }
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
  best_quality~ : Bool = false,
  lens~ : Bool = true,
  sample~ : Int32 = 0,
) -> (Int32, Int32)? {
  let meta = self.meta
  guard sample >= 0 &&
    sample < meta.samples_per_pixel &&
    meta.render_geometry(best_quality, lens~) is Some(g) &&
    g.bounds.sensor_position(x, y, orientation.unwrap_or(meta.orientation))
    is Some((sx, sy)) else {
    return None
  }
  let a = meta.active
  let fx = footprint(
    g.x - a.x.to_double(),
    g.width,
    g.bounds.width,
    a.width,
    sx,
  )
  let fy = footprint(
    g.y - a.y.to_double(),
    g.height,
    g.bounds.height,
    a.height,
    sy,
  )
  let dx = (fx.left + fx.right - 1.0) * 0.5
  let dy = (fy.left + fy.right - 1.0) * 0.5
  let plan = self.lens.select(lens, sensor=stage == Sensor) catch {
    _ => return None
  }
  let point = WarpPoint::{ u: dx, v: dy, }
  let rgb = if stage == Sensor {
    WarpPoint::{
      u: dx + (plan.bounds.x - plan.sensor.x).to_double(),
      v: dy + (plan.bounds.y - plan.sensor.y).to_double(),
    }
  } else {
    point.backwards(plan.rgb, meta.opcode_plane(1))
  }
  let c = if meta.bayer == NoCFA {
    (meta.samples_per_pixel - 1).min(1)
  } else {
    sample
  }
  Some(rgb.stored_site(meta, plan, c))
}

///|
fn WarpPoint::stored_site(
  self : WarpPoint,
  meta : Metadata,
  plan : OpcodePlan,
  c : Int32,
) -> (Int32, Int32) {
  let site = self.stored_point(meta, plan, c)
  (
    site.u.round().clamp(min=0.0, max=(meta.width - 1).to_double()).to_int(),
    site.v.round().clamp(min=0.0, max=(meta.height - 1).to_double()).to_int(),
  )
}

///|
fn WarpPoint::stored_point(
  self : WarpPoint,
  meta : Metadata,
  plan : OpcodePlan,
  c : Int32,
) -> WarpPoint {
  let a = meta.active
  let linear = self.backwards(plan.linear, c)
  let stored = WarpPoint::{
    u: linear.u + a.x.to_double(),
    v: linear.v + a.y.to_double(),
  }
  stored.backwards(plan.stored, c)
}

///|
fn WarpPoint::backwards(
  self : WarpPoint,
  ops : Array[Correction],
  c : Int32,
) -> WarpPoint {
  let mut point = self
  for i = ops.length() - 1; i >= 0; i = i - 1 {
    if ops[i] is Trim(t) {
      point = { u: point.u + t.x.to_double(), v: point.v + t.y.to_double(), }
    } else if ops[i] is Deform(w, bounds) {
      let src = w.position_at(point.u, point.v, c)
      point = {
        u: src.u.clamp(
          min=bounds.x.to_double(),
          max=(bounds.x + bounds.width - 1).to_double(),
        ),
        v: src.v.clamp(
          min=bounds.y.to_double(),
          max=(bounds.y + bounds.height - 1).to_double(),
        ),
      }
    }
  }
  point
}

///|
// valid_warp_curve proves that u increases along x and v along y.
// Scan the four edges, since a radial polynomial need not reach its
// extrema at the corners. The cubic kernel uses [-1,2] around floor,
// with one extra site on either side for rounding near an integer.
fn Warp::source_span(self : Warp, area : Rect, w : Int32, h : Int32) -> Rect {
  let right = area.x + area.width - 1
  let bottom = area.y + area.height - 1
  let mut x0 = (w - 1).to_double()
  let mut y0 = (h - 1).to_double()
  let mut x1 = 0.0
  let mut y1 = 0.0
  for c in 0..<self.curves.length() {
    for y in area.y..<=bottom {
      x0 = x0.min(self.position(area.x, y, c).u)
      x1 = x1.max(self.position(right, y, c).u)
    }
    for x in area.x..<=right {
      y0 = y0.min(self.position(x, area.y, c).v)
      y1 = y1.max(self.position(x, bottom, c).v)
    }
  }
  let x = (x0.max(0.0).to_int() - 2).max(0)
  let y = (y0.max(0.0).to_int() - 2).max(0)
  {
    x,
    y,
    width: (x1.min((w - 1).to_double()).to_int() + 4).min(w) - x,
    height: (y1.min((h - 1).to_double()).to_int() + 4).min(h) - y,
  }
}

///|
// A shared geometric map reads the same 4x4 neighborhood in all three
// channels. Store these triples together. Independent color warps, extra
// camera planes and premultiplied alpha retain the scalar layout.
priv enum WarpBuffer {
  Triplets(FixedArray[RGB])
  Components(FixedArray[Double])
}

///|
// Keep only the span of reconstructed scanlines touched by one output row.
// The two row bounds are monotone because both scale bounds are positive.
priv struct WarpRows {
  op : Warp
  shared : Bool
  channels : Int32
  stride : Int32
  opacity : Opacity?
  bounds : Rect
  region : Rect
  capacity : Int32
  pitch : Int32
  rows : WarpBuffer
  mut next : Int32
}

///|
fn WarpRows::new(
  op : Warp,
  w : Int32,
  h : Int32,
  channels~ : Int32 = 3,
  opacity? : Opacity,
  region? : Rect,
) -> WarpRows raise DngError {
  let bounds : Rect = { x: 0, y: 0, width: w, height: h, }
  let region = region.unwrap_or(bounds)
  let cy = op.center.cy
  let span = (op.high - op.low) * cy.max((h - 1).to_double() - cy)
  let n = (span.to_int() + 7).min(region.height)
  let stride = if opacity is Some(_) { channels + 1 } else { channels }
  guard n <= 36_000_000 / stride / region.width else {
    raise Unsupported("WarpRectilinear needs too many buffered scanlines")
  }
  // A single ring lets all channels share the same four row offsets.
  // Reading a cubic neighborhood never takes ownership of a scanline.
  // Some cameras store three identical curves. Keep all three in metadata.
  let k = op.curves
  let shared = k.all(curve => curve == k[0])
  let packed = shared && channels == 3 && opacity is None
  let stride = if packed { 1 } else { stride }
  let pitch = stride * region.width
  let rows = if packed {
    WarpBuffer::Triplets(FixedArray::make(n * pitch, RGB(0.0, 0.0, 0.0)))
  } else {
    WarpBuffer::Components(FixedArray::make(n * pitch, 0.0))
  }
  let opacity = opacity.map(a => { ..a, sensor: true, })
  {
    op,
    shared,
    channels,
    stride,
    opacity,
    bounds,
    region,
    capacity: n,
    pitch,
    rows,
    next: 0,
  }
}

///|
fn WarpRows::prepare(
  self : WarpRows,
  source : Reconstruction,
  y : Int32,
  before : Array[Correction],
  gains : Array[Double],
) -> Unit {
  let cy = self.op.center.cy
  let dy = y.to_double() - cy
  let a = cy + dy * self.op.low
  let b = cy + dy * self.op.high
  let last = self.bounds.height - 1
  // One guard row on each side covers roundoff at integral coordinates.
  let first = (a.min(b).to_int().clamp(min=0, max=last) - 2).max(0)
  let end = (a.max(b).to_int().clamp(min=0, max=last) + 4).min(
    self.bounds.height,
  )
  let area = self.region
  let end = end.min(area.y + area.height)
  for row in self.next.max(first).max(area.y)..<end {
    source.prepare(row - area.y)
    let base = row % self.capacity * self.pitch
    if self.rows is Triplets(dst) && before.is_empty() {
      let y = row - area.y
      let j = source.local_y(y)
      if source is Average(m, _) && j > 0 && j + 1 < m.height && area.width > 2 {
        let y = j
        let site = m.bayer.phase(0, y)
        let first = y * m.width
        let right = area.width - 1
        dst[base] = m.edge(0, y)
        for x in 1..<right {
          dst[base + x] = m.interior(first + x, site ^ (x & 1))
        }
        dst[base + right] = m.edge(right, y)
        continue
      }
      for x in 0..<area.width {
        dst[base + x] = source.pixel(x, y)
      }
      continue
    }
    for x in area.x..<(area.x + area.width) {
      let i = base + (x - area.x) * self.stride
      if self.channels == 3 {
        let RGB(r, g, b) = source.pixel(x - area.x, row - area.y)
        let pixel = if !before.is_empty() {
          correct_rgb(
            before,
            x,
            row,
            self.bounds.width,
            self.bounds.height,
            gains,
            r,
            g,
            b,
          )
        } else {
          RGB(r, g, b)
        }
        match self.rows {
          Triplets(dst) => dst[i] = pixel
          Components(dst) => {
            dst[i] = pixel.0
            dst[i + 1] = pixel.1
            dst[i + 2] = pixel.2
          }
        }
      } else if self.rows is Components(dst) {
        for c in 0..<self.channels {
          dst[i + c] = correct_channel(
            before,
            x,
            row,
            self.bounds.width,
            self.bounds.height,
            c,
            gains[c],
            source.channel(x - area.x, row - area.y, c),
          )
        }
      }
      if self.opacity is Some(a) && self.rows is Components(dst) {
        let weight = a.at(x, row)
        for c in 0..<self.channels {
          dst[i + c] *= weight
        }
        dst[i + self.channels] = weight
      }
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
// The four rows and columns of a separable filter. Unboxed so that the
// inner loop needs neither a tuple allocation nor a closure for each channel.
#valtype
priv struct WarpFilter {
  x0 : Int32
  x1 : Int32
  x2 : Int32
  x3 : Int32
  y0 : Int32
  y1 : Int32
  y2 : Int32
  y3 : Int32
  tx : Double
  ty : Double
}

///|
fn WarpRows::filter(
  self : WarpRows,
  x : Int32,
  y : Int32,
  c : Int32,
) -> WarpFilter {
  self.op
  .position(x, y, c)
  .filter(self.bounds, self.stride, self.capacity, left=self.region.x)
}

///|
fn WarpPoint::filter(
  self : WarpPoint,
  b : Rect,
  channels : Int32,
  n : Int32,
  left~ : Int32 = 0,
) -> WarpFilter {
  let right = b.x + b.width - 1
  let bottom = b.y + b.height - 1
  let sx = self.u.clamp(min=b.x.to_double(), max=right.to_double())
  let sy = self.v.clamp(min=b.y.to_double(), max=bottom.to_double())
  let i = sx.to_int()
  let j = sy.to_int()
  // Step within the ring, replicating the image edges before wrapping.
  let y1 = j % n
  let y0 = if j == b.y { y1 } else if y1 == 0 { n - 1 } else { y1 - 1 }
  let y2 = if j == bottom { y1 } else if y1 + 1 == n { 0 } else { y1 + 1 }
  let y3 = if j + 1 >= bottom { y2 } else if y2 + 1 == n { 0 } else { y2 + 1 }
  {
    x0: ((i - 1).max(b.x) - left) * channels,
    x1: (i - left) * channels,
    x2: ((i + 1).min(right) - left) * channels,
    x3: ((i + 2).min(right) - left) * channels,
    y0,
    y1,
    y2,
    y3,
    tx: sx - i.to_double(),
    ty: sy - j.to_double(),
  }
}

///|
fn WarpFilter::plane(
  self : WarpFilter,
  values : FixedArray[Double],
  width : Int32,
  offset~ : Int32 = 0,
) -> Double {
  cubic(
    self.line(values, self.y0 * width + offset),
    self.line(values, self.y1 * width + offset),
    self.line(values, self.y2 * width + offset),
    self.line(values, self.y3 * width + offset),
    self.ty,
  )
}

///|
#inline
fn WarpFilter::line(
  self : WarpFilter,
  row : FixedArray[Double],
  c : Int32,
) -> Double {
  cubic(
    row[self.x0 + c],
    row[self.x1 + c],
    row[self.x2 + c],
    row[self.x3 + c],
    self.tx,
  )
}

///|
fn WarpRows::sample(self : WarpRows, f : WarpFilter, c : Int32) -> Double {
  match self.rows {
    Triplets(rows) => {
      let pixel = f.rgb(rows, self.pitch)
      if c == 0 {
        pixel.0
      } else if c == 1 {
        pixel.1
      } else {
        pixel.2
      }
    }
    Components(rows) => {
      let v = f.plane(rows, self.pitch, offset=c)
      if self.opacity is Some(_) {
        unpremultiply(v, f.plane(rows, self.pitch, offset=self.channels))
      } else {
        v
      }
    }
  }
}

///|
fn cubic_rgb(a : RGB, b : RGB, c : RGB, d : RGB, t : Double) -> RGB {
  RGB(
    cubic(a.0, b.0, c.0, d.0, t),
    cubic(a.1, b.1, c.1, d.1, t),
    cubic(a.2, b.2, c.2, d.2, t),
  )
}

///|
fn WarpFilter::triplets(
  self : WarpFilter,
  rows : FixedArray[RGB],
  base : Int32,
) -> RGB {
  cubic_rgb(
    rows[base + self.x0],
    rows[base + self.x1],
    rows[base + self.x2],
    rows[base + self.x3],
    self.tx,
  )
}

///|
fn WarpFilter::rgb(
  self : WarpFilter,
  rows : FixedArray[RGB],
  pitch : Int32,
) -> RGB {
  cubic_rgb(
    self.triplets(rows, self.y0 * pitch),
    self.triplets(rows, self.y1 * pitch),
    self.triplets(rows, self.y2 * pitch),
    self.triplets(rows, self.y3 * pitch),
    self.ty,
  )
}

///|
// For interior pixels the four cubic taps are always consecutive. With
// no ring wrap, the next triplet row starts exactly one pitch later.
#inline
fn cubic_strip(rows : FixedArray[RGB], i : Int32, t : Double) -> RGB {
  cubic_rgb(rows[i], rows[i + 1], rows[i + 2], rows[i + 3], t)
}

///|
fn WarpRows::pixel(self : WarpRows, x : Int32, y : Int32) -> RGB {
  if self.rows is Triplets(rows) {
    let site = self.op.position(x, y, 0)
    let pitch = self.pitch
    let ix = site.u.to_int()
    let iy = site.v.to_int()
    let col = ix - self.region.x
    let slot = iy % self.capacity
    if ix > self.region.x &&
      col < pitch - 2 &&
      iy > 0 &&
      iy < self.bounds.height - 2 &&
      slot > 0 &&
      slot < self.capacity - 2 {
      let p = (slot - 1) * pitch + col - 1
      let t = site.u - ix.to_double()
      return cubic_rgb(
        cubic_strip(rows, p, t),
        cubic_strip(rows, p + pitch, t),
        cubic_strip(rows, p + 2 * pitch, t),
        cubic_strip(rows, p + 3 * pitch, t),
        site.v - iy.to_double(),
      )
    }
    let f = site.filter(self.bounds, 1, self.capacity, left=self.region.x)
    return f.rgb(rows, pitch)
  }
  let red = self.filter(x, y, 0)
  let green = if self.shared { red } else { self.filter(x, y, 1) }
  let blue = if self.shared { red } else { self.filter(x, y, 2) }
  RGB(self.sample(red, 0), self.sample(green, 1), self.sample(blue, 2))
}
