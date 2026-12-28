// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv struct OpArea {
  top : Int32
  left : Int32
  bottom : Int32
  right : Int32
  row_pitch : Int32
  col_pitch : Int32
  plane : Int32
  planes : Int32
}

///|
fn OpArea::contains(self : OpArea, x : Int32, y : Int32) -> Bool {
  x >= self.left &&
  x < self.right &&
  y >= self.top &&
  y < self.bottom &&
  (x - self.left) % self.col_pitch == 0 &&
  (y - self.top) % self.row_pitch == 0
}

///|
priv struct MapPolynomial {
  area : OpArea
  coeffs : FixedArray[Double]
}

///|
priv struct GainMap {
  area : OpArea
  rows : Int32
  cols : Int32
  origin_y : Double
  origin_x : Double
  spacing_y : Double
  spacing_x : Double
  channels : Int32
  gains : FixedArray[Double]
}

///|
priv struct OpticalCenter {
  cx : Double
  cy : Double
  scale : Double
}

///|
priv struct Vignette {
  k : FixedArray[Double]
  center : OpticalCenter
}

///|
fn Tiff::op_area(
  self : Tiff,
  pos : Int32,
  image_planes : Int32,
) -> OpArea raise DngError {
  let top = self.word(pos)
  let left = self.word(pos + 4)
  let bottom = self.word(pos + 8)
  let right = self.word(pos + 12)
  let plane = self.word(pos + 16)
  let count = self.word(pos + 20).reinterpret_as_uint()
  let row = self.word(pos + 24).reinterpret_as_uint()
  let col = self.word(pos + 28).reinterpret_as_uint()
  guard plane >= 0 && plane < image_planes && count != 0U else {
    raise Invalid("invalid opcode planes")
  }
  // As with the spatial bounds, intersect the requested range with
  // the actual image before computing its end.
  let planes = count
    .min((image_planes - plane).reinterpret_as_uint())
    .reinterpret_as_int()
  guard left >= 0 &&
    top >= 0 &&
    right > left &&
    bottom > top &&
    row != 0U &&
    col != 0U else {
    raise Invalid("invalid opcode area or pitch")
  }
  // Pitches are unsigned LONGs. A step spanning the entire area
  // selects only its first site, even if the field exceeds Int32.
  let row_pitch = row
    .min((bottom - top).reinterpret_as_uint())
    .reinterpret_as_int()
  let col_pitch = col
    .min((right - left).reinterpret_as_uint())
    .reinterpret_as_int()
  { top, left, bottom, right, plane, planes, row_pitch, col_pitch, }
}

///|
// DNG 1.7.1 p. 114. Coefficients start with the constant term.
fn Tiff::polynomial(
  self : Tiff,
  pos : Int32,
  n : Int32,
  image_planes : Int32,
) -> MapPolynomial raise DngError {
  guard n >= 36 else { raise Invalid("truncated MapPolynomial") }
  let degree = self.word(pos + 32)
  guard degree >= 0 && degree <= 8 && n == 36 + (degree + 1) * 8 else {
    raise Invalid("invalid MapPolynomial degree or length")
  }
  let area = self.op_area(pos, image_planes)
  let coeffs = FixedArray::make(degree + 1, 0.0)
  for i in 0..<=degree {
    coeffs[i] = self.real64(pos + 36 + 8 * i)
  }
  { area, coeffs, }
}

///|
fn MapPolynomial::eval(
  self : MapPolynomial,
  x : Double,
  maximum~ : Double = 1.0,
) -> Double {
  let c = self.coeffs
  let mut value = c[c.length() - 1]
  for i = c.length() - 2; i >= 0; i = i - 1 {
    value = value * x + c[i]
  }
  value.clamp(min=0.0, max=maximum)
}

///|
fn Tiff::gain_map(
  self : Tiff,
  pos : Int32,
  n : Int32,
  image_planes : Int32,
) -> GainMap raise DngError {
  guard n >= 76 else { raise Invalid("truncated GainMap") }
  let area = self.op_area(pos, image_planes)
  let rows = self.word(pos + 32)
  let cols = self.word(pos + 36)
  // A single point spans the whole axis. Match dng_gain_map::GetStream
  // and normalize the unused geometry before validating any coordinates.
  let (spacing_y, origin_y) = if rows == 1 {
    (1.0, 0.0)
  } else {
    (self.real64(pos + 40), self.real64(pos + 56))
  }
  let (spacing_x, origin_x) = if cols == 1 {
    (1.0, 0.0)
  } else {
    (self.real64(pos + 48), self.real64(pos + 64))
  }
  let channels = self.word(pos + 72)
  guard channels >= 1 else { raise Invalid("invalid GainMap channels") }
  guard spacing_x > 0.0 && spacing_y > 0.0 else {
    raise Invalid("invalid GainMap spacing")
  }
  guard rows > 0 &&
    cols > 0 &&
    rows <= (n - 76) / 4 / channels / cols &&
    rows * cols * channels * 4 == n - 76 else {
    raise Invalid("invalid GainMap dimensions")
  }
  let gains = FixedArray::make(rows * cols * channels, 0.0)
  for i in 0..<gains.length() {
    let v = Float::reinterpret_from_int(self.word(pos + 76 + 4 * i)).to_double()
    guard v.is_finite() else { raise Invalid("invalid GainMap gain") }
    gains[i] = v
  }
  {
    area,
    rows,
    cols,
    origin_y,
    origin_x,
    spacing_y,
    spacing_x,
    channels,
    gains,
  }
}

///|
fn Tiff::vignette(
  self : Tiff,
  pos : Int32,
  n : Int32,
  active : Rect,
) -> Vignette raise DngError {
  guard n == 56 else { raise Invalid("invalid FixVignetteRadial size") }
  let k = FixedArray::make(5, 0.0)
  for i in 0..<5 {
    let v = self.real64(pos + 8 * i)
    guard v.abs() <= 1.0e6 else {
      raise Unsupported("extreme vignette coefficient")
    }
    k[i] = v
  }
  { k, center: self.optical_center(pos + 40, active), }
}

///|
fn Tiff::optical_center(
  self : Tiff,
  pos : Int32,
  active : Rect,
) -> OpticalCenter raise DngError {
  let x = self.real64(pos)
  let y = self.real64(pos + 8)
  guard x >= 0.0 && x <= 1.0 && y >= 0.0 && y <= 1.0 else {
    raise Invalid("invalid optical center")
  }
  optical_center(x, y, active)
}

///|
fn optical_center(x : Double, y : Double, active : Rect) -> OpticalCenter {
  let w = (active.width - 1).to_double()
  let h = (active.height - 1).to_double()
  let cx = x * w
  let cy = y * h
  let mx = cx.max(w - cx)
  let my = cy.max(h - cy)
  let norm = mx * mx + my * my
  let scale = if norm > 0.0 { 1.0 / norm } else { 0.0 }
  { cx, cy, scale, }
}

///|
// Use each pixel center in the active image. Clamp grid indices at the map
// edges. A clipped map can extend beyond a cropped sensor readout.
fn GainMap::apply(
  self : GainMap,
  values : FixedArray[Double],
  w : Int32,
  h : Int32,
  sample~ : Int32 = 0,
  region? : Rect,
) -> Unit {
  let channel = sample - self.area.plane
  if channel < 0 || channel >= self.area.planes {
    return
  }
  let dst = region.unwrap_or({ x: 0, y: 0, width: w, height: h, })
  let right = self.area.right.min(dst.x + dst.width)
  let bottom = self.area.bottom.min(dst.y + dst.height)
  if self.area.left >= right || self.area.top >= bottom {
    return
  }
  // A cropped request still uses the opcode's original pitch and the
  // full sensor's pixel centers. Skip directly to the first affected site.
  fn first(start : Int32, edge : Int32, pitch : Int32) -> Int32 {
    if start >= edge {
      start
    } else {
      edge + (pitch - (edge - start) % pitch) % pitch
    }
  }
  // The declared area can extend beyond the raster. Limit increments
  // to one raster span so the final loop step cannot overflow.
  let dx = self.area.col_pitch.min(w)
  let dy = self.area.row_pitch.min(h)
  let left = first(self.area.left, dst.x, dx)
  let top_y = first(self.area.top, dst.y, dy)
  if left >= right || top_y >= bottom {
    return
  }
  let cols = self.cols
  let count = (right - left - 1) / dx + 1
  let ix = FixedArray::make(count, 0)
  let fx = FixedArray::make(count, 0.0)
  for j in 0..<count {
    let x = left + j * dx
    let u = ((x.to_double() + 0.5) / w.to_double() - self.origin_x) /
      self.spacing_x
    let a = u.clamp(min=0.0, max=(cols - 1).to_double())
    ix[j] = a.to_int()
    fx[j] = a - ix[j].to_double()
  }
  // A pair of grid rows usually spans many sensor rows. Expand the
  // horizontal weights once per pair, preserving the interpolation order.
  let upper = FixedArray::make(count, 0.0)
  let lower = FixedArray::make(count, 0.0)
  let mut previous = -1
  for y = top_y; y < bottom; y = y + dy {
    let v = ((y.to_double() + 0.5) / h.to_double() - self.origin_y) /
      self.spacing_y
    let b = v.clamp(min=0.0, max=(self.rows - 1).to_double())
    let row = b.to_int()
    let fy = b - row.to_double()
    if row != previous {
      let top = row * cols
      let low = (row + 1).min(self.rows - 1) * cols
      for j in 0..<count {
        let x0 = ix[j]
        let x1 = (x0 + 1).min(cols - 1)
        upper[j] = self.horizontal(top, x0, x1, fx[j], sample)
        lower[j] = self.horizontal(low, x0, x1, fx[j], sample)
      }
      previous = row
    }
    let offset = (y - dst.y) * dst.width + (left - dst.x)
    for j in 0..<count {
      let gain = upper[j] * (1.0 - fy) + lower[j] * fy
      let i = offset + j * dx
      values[i] = (values[i] * gain).clamp(min=0.0, max=1.0)
    }
  }
}

///|
// DNG 1.7.1 p. 111. Normalize squared distance by the farthest corner.
fn Vignette::gain(self : Vignette, x : Int32, y : Int32) -> Double {
  let dx = x.to_double() - self.center.cx
  let dy = y.to_double() - self.center.cy
  let t = (dx * dx + dy * dy) * self.center.scale
  let k = self.k
  1.0 + t * (k[0] + t * (k[1] + t * (k[2] + t * (k[3] + t * k[4]))))
}

///|
// DNG 1.7.1 pp. 115-116. The area selects the affected planes. As in
// dng_validate, address the map by absolute image plane and repeat its
// last channel for any higher plane.
#inline
fn GainMap::horizontal(
  self : GainMap,
  row : Int32,
  x0 : Int32,
  x1 : Int32,
  fx : Double,
  channel : Int32,
) -> Double {
  let grid = self.gains
  let n = self.channels
  let i = channel.min(n - 1)
  grid[(row + x0) * n + i] * (1.0 - fx) + grid[(row + x1) * n + i] * fx
}

///|
fn GainMap::apply_rgb(
  self : GainMap,
  x : Int32,
  y : Int32,
  w : Int32,
  h : Int32,
  r : Double,
  g : Double,
  b : Double,
  gains : Array[Double],
) -> RGB {
  guard self.area.contains(x, y) else {
    return RGB(
      r.clamp(min=0.0, max=gains[0]),
      g.clamp(min=0.0, max=gains[1]),
      b.clamp(min=0.0, max=gains[2]),
    )
  }
  let cell = self.cell(x, y, w, h)
  RGB(
    (r * self.cell_gain(cell, 0)).clamp(min=0.0, max=gains[0]),
    (g * self.cell_gain(cell, 1)).clamp(min=0.0, max=gains[1]),
    (b * self.cell_gain(cell, 2)).clamp(min=0.0, max=gains[2]),
  )
}

///|
// Evaluate pointwise operations on the side of the warp where they
// occur in the file. DNG requires clipping after each operation.
fn correct_rgb(
  corrections : Array[Correction],
  x : Int32,
  y : Int32,
  width : Int32,
  height : Int32,
  gains : Array[Double],
  r : Double,
  g : Double,
  b : Double,
) -> RGB {
  // OpcodeList3 operates before the camera matrix. Balance was
  // premultiplied, so 1 in each camera channel corresponds to its gain.
  let mut r = r
  let mut g = g
  let mut b = b
  for op in corrections {
    match op {
      Radial(v) => {
        let scale = v.gain(x, y)
        r = (r * scale).clamp(min=0.0, max=gains[0])
        g = (g * scale).clamp(min=0.0, max=gains[1])
        b = (b * scale).clamp(min=0.0, max=gains[2])
      }
      Multiply(m) => {
        let RGB(rr, gg, bb) = m.apply_rgb(x, y, width, height, r, g, b, gains)
        r = rr
        g = gg
        b = bb
      }
      _ => {
        r = op.value(x, y, width, height, 0, gains[0], r, false)
        g = op.value(x, y, width, height, 1, gains[1], g, false)
        b = op.value(x, y, width, height, 2, gains[2], b, false)
      }
    }
  }
  RGB(r, g, b)
}

///|
#valtype
priv struct GainCell {
  top : Int32
  low : Int32
  x0 : Int32
  x1 : Int32
  fx : Double
  fy : Double
}

///|
fn GainMap::cell(
  self : GainMap,
  x : Int32,
  y : Int32,
  w : Int32,
  h : Int32,
) -> GainCell {
  let u = (((x.to_double() + 0.5) / w.to_double() - self.origin_x) /
  self.spacing_x).clamp(min=0.0, max=(self.cols - 1).to_double())
  let v = (((y.to_double() + 0.5) / h.to_double() - self.origin_y) /
  self.spacing_y).clamp(min=0.0, max=(self.rows - 1).to_double())
  let x0 = u.to_int()
  let x1 = (x0 + 1).min(self.cols - 1)
  let y0 = v.to_int()
  let top = y0 * self.cols
  let low = (y0 + 1).min(self.rows - 1) * self.cols
  let fx = u - x0.to_double()
  let fy = v - y0.to_double()
  { top, low, x0, x1, fx, fy, }
}

///|
fn GainMap::cell_gain(self : GainMap, p : GainCell, c : Int32) -> Double {
  let i = c - self.area.plane
  if i < 0 || i >= self.area.planes {
    return 1.0
  }
  let a = self.horizontal(p.top, p.x0, p.x1, p.fx, c)
  let b = self.horizontal(p.low, p.x0, p.x1, p.fx, c)
  a * (1.0 - p.fy) + b * p.fy
}

///|
fn GainMap::factor(
  self : GainMap,
  x : Int32,
  y : Int32,
  w : Int32,
  h : Int32,
  c : Int32,
) -> Double {
  if !self.area.applies(x, y, c) {
    return 1.0
  }
  self.cell_gain(self.cell(x, y, w, h), c)
}

///|
fn correct_channel(
  corrections : Array[Correction],
  x : Int32,
  y : Int32,
  width : Int32,
  height : Int32,
  c : Int32,
  maximum : Double,
  value : Double,
) -> Double {
  let mut v = value
  for op in corrections {
    v = op.value(x, y, width, height, c, maximum, v, false)
  }
  v
}

///|
fn OpArea::applies(self : OpArea, x : Int32, y : Int32, c : Int32) -> Bool {
  c >= self.plane && c < self.plane + self.planes && self.contains(x, y)
}

///|
// In list 1 polynomial coefficients and offsets use sensor codes. In
// lists 2/3 they use linear light. Undo the premultiplied white balance for
// a nonlinear operation, then restore it before proceeding.
fn Correction::value(
  self : Correction,
  x : Int32,
  y : Int32,
  w : Int32,
  h : Int32,
  c : Int32,
  maximum : Double,
  value : Double,
  stored : Bool,
) -> Double {
  let v = match self {
    Radial(r) => value * r.gain(x, y)
    Multiply(m) => value * m.factor(x, y, w, h, c)
    Curve(p) if p.area.applies(x, y, c) =>
      if stored {
        p.eval(value, maximum~)
      } else {
        p.eval(value / maximum) * maximum
      }
    Lookup(a, table) if a.applies(x, y, c) => {
      // DNG 1.7.1 p. 113 specifies a 16-bit lookup. For wide integer
      // codes use the low word, matching dng_validate 1.7.1 (build 2835).
      let code = if stored {
        value - (value / 65536.0).floor() * 65536.0
      } else {
        value * (65535.0 / maximum)
      }
      let index = code
        .round()
        .clamp(min=0.0, max=(table.length() - 1).to_double())
        .to_int()
      let mapped = table[index].to_double()
      if stored {
        mapped
      } else {
        mapped / 65535.0 * maximum
      }
    }
    Axis(a, values, rows, scale) if a.applies(x, y, c) => {
      let i = if rows {
        (y - a.top) / a.row_pitch
      } else {
        (x - a.left) / a.col_pitch
      }
      let amount = values[i]
      if scale {
        value * amount
      } else if stored {
        value + amount
      } else {
        value + amount * maximum
      }
    }
    _ => value
  }
  v.clamp(min=0.0, max=maximum)
}
