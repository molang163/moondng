// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DNG 1.7.1, ch. 7. OpcodeList2 acts on normalized values before white balance.
// OpcodeList3 operates on reconstructed RGB, still in ActiveArea coordinates.
priv struct Lens {
  bad : BadPixels?
  linear : Array[LinearCorrection]
  warp : Warp?
  warp_at : Int32
  rgb : Array[RgbCorrection]
}

///|
priv enum LinearCorrection {
  Spatial(GainMap)
  Curve(MapPolynomial)
}

///|
fn LinearCorrection::required(self : LinearCorrection) -> Bool {
  match self {
    Spatial(m) => m.required
    Curve(p) => p.required
  }
}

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
  required : Bool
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
  required : Bool
}

///|
priv enum RgbCorrection {
  Radial(Vignette)
  Multiply(GainMap)
}

///|
fn RgbCorrection::required(self : RgbCorrection) -> Bool {
  match self {
    Radial(v) => v.required
    Multiply(m) => m.required
  }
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
  required : Bool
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
  let planes = self.word(pos + 20)
  let row_pitch = self.word(pos + 24)
  let col_pitch = self.word(pos + 28)
  guard plane >= 0 && planes > 0 && plane <= image_planes - planes else {
    raise Invalid("invalid opcode planes")
  }
  guard left >= 0 &&
    top >= 0 &&
    right > left &&
    bottom > top &&
    row_pitch > 0 &&
    row_pitch <= 100000 &&
    col_pitch > 0 &&
    col_pitch <= 100000 else {
    raise Invalid("invalid opcode area or pitch")
  }
  { top, left, bottom, right, plane, planes, row_pitch, col_pitch, }
}

///|
// DNG 1.7.1 p. 114. Coefficients start with the constant term.
fn Tiff::polynomial(
  self : Tiff,
  pos : Int32,
  n : Int32,
  required : Bool,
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
  { area, coeffs, required, }
}

///|
fn MapPolynomial::eval(self : MapPolynomial, x : Double) -> Double {
  let c = self.coeffs
  let mut value = c[c.length() - 1]
  for i = c.length() - 2; i >= 0; i = i - 1 {
    value = value * x + c[i]
  }
  value.clamp(min=0.0, max=1.0)
}

///|
fn Tiff::gain_map(
  self : Tiff,
  pos : Int32,
  n : Int32,
  required : Bool,
  image_planes : Int32,
) -> GainMap raise DngError {
  guard n >= 76 else { raise Invalid("truncated GainMap") }
  let area = self.op_area(pos, image_planes)
  let rows = self.word(pos + 32)
  let cols = self.word(pos + 36)
  let spacing_y = self.real64(pos + 40)
  let spacing_x = self.real64(pos + 48)
  let origin_y = self.real64(pos + 56)
  let origin_x = self.real64(pos + 64)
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
    guard v.is_finite() && v >= 0.0 else {
      raise Invalid("invalid GainMap gain")
    }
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
    required,
  }
}

///|
fn Tiff::vignette(
  self : Tiff,
  pos : Int32,
  n : Int32,
  active : Rect,
  required : Bool,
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
  { k, center: self.optical_center(pos + 40, active), required, }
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
fn Ifd::lens(
  self : Ifd,
  active : Rect,
  width : Int32,
  height : Int32,
  planes~ : Int32,
  bayer~ : Bool,
  color_planes~ : Int32,
) -> Lens raise DngError {
  let be = Tiff::{ data: self.file.data, le: false, }
  let mut bad : BadPixels? = None
  let linear : Array[LinearCorrection] = []
  let mut warp : Warp? = None
  let mut warp_at = 0
  let rgb : Array[RgbCorrection] = []
  for tag in [51008, 51009, 51022] {
    if !self.entries.contains(tag) {
      continue
    }
    // Some Android writers declare the opaque payload BYTE instead of UNDEFINED.
    let (_, n, start) = self.field(tag, [7, 1])
    guard n >= 4 else { raise Invalid("truncated opcode list") }
    let count = be.word(start)
    guard count >= 0 && count <= (n - 4) / 16 else {
      raise Invalid("invalid opcode count")
    }
    guard count <= 1024 else { raise Unsupported("too many opcodes") }
    let end = start + n
    let mut pos = start + 4
    for _ in 0..<count {
      guard pos <= end - 16 else { raise Invalid("truncated opcode") }
      let kind = be.word(pos)
      let version = be.word(pos + 4).reinterpret_as_uint()
      let required = (be.word(pos + 8) & 1) == 0
      let length = be.word(pos + 12)
      pos += 16
      guard length >= 0 && length <= end - pos else {
        raise Invalid("invalid opcode length")
      }
      if bayer &&
        planes == 1 &&
        version <= 0x01070100U &&
        tag == 51008 &&
        (kind == 4 || kind == 5) {
        // Support one repair pass. An optional opcode must not displace a
        // required one. Never merge separate lists into a single operation.
        if bad is None || (required && bad is Some(op) && !op.required) {
          bad = Some(
            if kind == 4 {
              be.bad_pixels_constant(pos, length, required)
            } else {
              be.bad_pixels_list(pos, length, width, height, required)
            },
          )
        } else if required {
          raise Unsupported("multiple required bad pixel opcodes")
        }
      } else if version <= 0x01070100U &&
        tag == 51009 &&
        (kind == 8 || kind == 9) {
        guard linear.length() < 32 && n <= 16 * 1024 * 1024 else {
          raise Unsupported("linear correction list too large")
        }
        if kind == 8 {
          linear.push(Curve(be.polynomial(pos, length, required, planes)))
        } else {
          linear.push(Spatial(be.gain_map(pos, length, required, planes)))
        }
      } else if version <= 0x01070100U &&
        tag == 51022 &&
        kind == 1 &&
        warp is None {
        warp = be.warp(pos, length, active, required, color_planes)
        warp_at = rgb.length()
      } else if version <= 0x01070100U &&
        tag == 51022 &&
        (kind == 3 || kind == 9) {
        guard rgb.length() < 32 && n <= 16 * 1024 * 1024 else {
          raise Unsupported("RGB correction list too large")
        }
        if kind == 3 {
          rgb.push(Radial(be.vignette(pos, length, active, required)))
        } else {
          rgb.push(Multiply(be.gain_map(pos, length, required, color_planes)))
        }
      } else if required {
        raise Unsupported("required DNG opcode \{kind} in tag \{tag}")
      }
      pos += length
    }
    guard pos == end else { raise Invalid("invalid opcode list length") }
  }
  { bad, linear, warp, warp_at, rgb, }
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
) -> Unit {
  let channel = sample - self.area.plane
  if channel < 0 || channel >= self.area.planes {
    return
  }
  let right = self.area.right.min(w)
  let bottom = self.area.bottom.min(h)
  if self.area.left >= right || self.area.top >= bottom {
    return
  }
  let cols = self.cols
  let ix = FixedArray::make(right, 0)
  let fx = FixedArray::make(right, 0.0)
  for x = self.area.left; x < right; x = x + self.area.col_pitch {
    let u = ((x.to_double() + 0.5) / w.to_double() - self.origin_x) /
      self.spacing_x
    let a = u.clamp(min=0.0, max=(cols - 1).to_double())
    ix[x] = a.to_int()
    fx[x] = a - ix[x].to_double()
  }
  for y = self.area.top; y < bottom; y = y + self.area.row_pitch {
    let v = ((y.to_double() + 0.5) / h.to_double() - self.origin_y) /
      self.spacing_y
    let b = v.clamp(min=0.0, max=(self.rows - 1).to_double())
    let row = b.to_int()
    let fy = b - row.to_double()
    let top = row * cols
    let low = (row + 1).min(self.rows - 1) * cols
    for x = self.area.left; x < right; x = x + self.area.col_pitch {
      let x0 = ix[x]
      let x1 = (x0 + 1).min(cols - 1)
      let f = fx[x]
      let gain = self.interpolate(top, low, x0, x1, f, fy, channel)
      let i = y * w + x
      values[i] = (values[i] * gain).min(1.0)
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
// DNG 1.7.1 pp. 115-116. If the map has fewer channels than the
// affected region, reuse its last channel for the remaining planes.
fn GainMap::interpolate(
  self : GainMap,
  top : Int32,
  low : Int32,
  x0 : Int32,
  x1 : Int32,
  fx : Double,
  fy : Double,
  channel : Int32,
) -> Double {
  let grid = self.gains
  let n = self.channels
  let i = channel.min(n - 1)
  let a = grid[(top + x0) * n + i] * (1.0 - fx) + grid[(top + x1) * n + i] * fx
  let b = grid[(low + x0) * n + i] * (1.0 - fx) + grid[(low + x1) * n + i] * fx
  a * (1.0 - fy) + b * fy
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
) -> (Double, Double, Double) {
  guard self.area.contains(x, y) else { return (r, g, b) }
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
  fn correct(value : Double, c : Int32) -> Double {
    let i = c - self.area.plane
    if i < 0 || i >= self.area.planes {
      return value
    }
    let scale = self.interpolate(top, low, x0, x1, fx, fy, i)
    (value * scale).clamp(min=0.0, max=gains[c])
  }
  (correct(r, 0), correct(g, 1), correct(b, 2))
}

///|
// Evaluate pointwise operations on the side of the warp where they
// occur in the file. DNG requires clipping after each operation.
fn correct_rgb(
  corrections : Array[RgbCorrection],
  x : Int32,
  y : Int32,
  width : Int32,
  height : Int32,
  gains : Array[Double],
  r : Double,
  g : Double,
  b : Double,
) -> (Double, Double, Double) {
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
        let (rr, gg, bb) = m.apply_rgb(x, y, width, height, r, g, b, gains)
        r = rr
        g = gg
        b = bb
      }
    }
  }
  (r, g, b)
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
  let channel = c - self.area.plane
  if channel < 0 || channel >= self.area.planes || !self.area.contains(x, y) {
    return 1.0
  }
  let u = (((x.to_double() + 0.5) / w.to_double() - self.origin_x) /
  self.spacing_x).clamp(min=0.0, max=(self.cols - 1).to_double())
  let v = (((y.to_double() + 0.5) / h.to_double() - self.origin_y) /
  self.spacing_y).clamp(min=0.0, max=(self.rows - 1).to_double())
  let x0 = u.to_int()
  let y0 = v.to_int()
  self.interpolate(
    y0 * self.cols,
    (y0 + 1).min(self.rows - 1) * self.cols,
    x0,
    (x0 + 1).min(self.cols - 1),
    u - x0.to_double(),
    v - y0.to_double(),
    channel,
  )
}

///|
fn correct_channel(
  corrections : Array[RgbCorrection],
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
    let f = match op {
      Radial(r) => r.gain(x, y)
      Multiply(m) => m.factor(x, y, width, height, c)
    }
    v = (v * f).clamp(min=0.0, max=maximum)
  }
  v
}
