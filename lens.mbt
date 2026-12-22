// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DNG 1.7.1, ch. 7. The Bayer plane receives OpcodeList2 after normalization.
// OpcodeList3 operates on reconstructed RGB, still in ActiveArea coordinates.
priv struct Lens {
  bad : BadPixels?
  maps : Array[GainMap]
  radial : Array[Vignette]
}

///|
priv struct BadPixels {
  marker : Int32
  required : Bool
}

///|
// OpcodeList1 precedes LinearizationTable. Always read the untouched plane
// so adjacent defects cannot inherit values repaired earlier in scan order.
// Search matching Bayer sites, including the same of the two green phases.
fn RawImage::repair(
  self : RawImage,
  x : Int32,
  y : Int32,
  bad : BadPixels,
) -> UInt16 raise DngError {
  let w = self.meta.width
  let h = self.meta.height
  for radius = 2; radius <= 8; radius = radius + 2 {
    let mut sum = 0
    let mut count = 0
    for dy = -radius; dy <= radius; dy = dy + 2 {
      let row = y + dy
      if row < 0 || row >= h {
        continue
      }
      for dx = -radius; dx <= radius; dx = dx + 2 {
        let col = x + dx
        if col < 0 || col >= w || (dx.abs() != radius && dy.abs() != radius) {
          continue
        }
        let v = self.samples[row * w + col].to_int()
        if v != bad.marker {
          sum += v
          count += 1
        }
      }
    }
    if count > 0 {
      return ((sum + count / 2) / count).to_uint16()
    }
  }
  if bad.required {
    raise Unsupported("no valid same-phase neighbor for bad pixel")
  }
  bad.marker.to_uint16()
}

///|
priv struct GainMap {
  top : Int32
  left : Int32
  bottom : Int32
  right : Int32
  rows : Int32
  cols : Int32
  row_pitch : Int32
  col_pitch : Int32
  origin_y : Double
  origin_x : Double
  spacing_y : Double
  spacing_x : Double
  gains : FixedArray[Double]
  required : Bool
}

///|
priv struct Vignette {
  k : FixedArray[Double]
  cx : Double
  cy : Double
  scale : Double
  required : Bool
}

///|
// Opcode headers and payloads use network order, independent of TIFF order.
fn Tiff::opcode_double(self : Tiff, pos : Int32) -> Double raise DngError {
  let hi = self.word(pos).reinterpret_as_uint().to_uint64()
  let lo = self.word(pos + 4).reinterpret_as_uint().to_uint64()
  let v = ((hi << 32) | lo).reinterpret_as_double()
  guard v.is_finite() else { raise Invalid("non-finite lens parameter") }
  v
}

///|
fn Tiff::gain_map(
  self : Tiff,
  pos : Int32,
  n : Int32,
  required : Bool,
) -> GainMap raise DngError {
  guard n >= 76 else { raise Invalid("truncated GainMap") }
  let top = self.word(pos)
  let left = self.word(pos + 4)
  let bottom = self.word(pos + 8)
  let right = self.word(pos + 12)
  let plane = self.word(pos + 16)
  let planes = self.word(pos + 20)
  let row_pitch = self.word(pos + 24)
  let col_pitch = self.word(pos + 28)
  let rows = self.word(pos + 32)
  let cols = self.word(pos + 36)
  let spacing_y = self.opcode_double(pos + 40)
  let spacing_x = self.opcode_double(pos + 48)
  let origin_y = self.opcode_double(pos + 56)
  let origin_x = self.opcode_double(pos + 64)
  let channels = self.word(pos + 72)
  guard plane == 0 && planes == 1 && channels >= 1 else {
    raise Invalid("invalid GainMap planes for Bayer data")
  }
  guard left >= 0 &&
    top >= 0 &&
    right > left &&
    bottom > top &&
    row_pitch > 0 &&
    row_pitch <= 100000 &&
    col_pitch > 0 &&
    col_pitch <= 100000 else {
    raise Invalid("invalid GainMap area or pitch")
  }
  guard spacing_x > 0.0 && spacing_y > 0.0 else {
    raise Invalid("invalid GainMap spacing")
  }
  guard rows > 0 &&
    cols > 0 &&
    rows <= (n - 76) / 4 / channels / cols &&
    rows * cols * channels * 4 == n - 76 else {
    raise Invalid("invalid GainMap dimensions")
  }
  // A Bayer plane uses only the first gain at each grid position.
  let gains = FixedArray::make(rows * cols, 0.0)
  for i in 0..<gains.length() {
    let v = Float::reinterpret_from_int(self.word(pos + 76 + 4 * i * channels)).to_double()
    guard v.is_finite() && v >= 0.0 else {
      raise Invalid("invalid GainMap gain")
    }
    gains[i] = v
  }
  {
    top,
    left,
    bottom,
    right,
    rows,
    cols,
    row_pitch,
    col_pitch,
    origin_y,
    origin_x,
    spacing_y,
    spacing_x,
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
    let v = self.opcode_double(pos + 8 * i)
    guard v.abs() <= 1.0e6 else {
      raise Unsupported("extreme vignette coefficient")
    }
    k[i] = v
  }
  let x = self.opcode_double(pos + 40)
  let y = self.opcode_double(pos + 48)
  guard x >= 0.0 && x <= 1.0 && y >= 0.0 && y <= 1.0 else {
    raise Invalid("invalid FixVignetteRadial center")
  }
  let w = (active.width - 1).to_double()
  let h = (active.height - 1).to_double()
  let cx = x * w
  let cy = y * h
  let mx = cx.max(w - cx)
  let my = cy.max(h - cy)
  let norm = mx * mx + my * my
  let scale = if norm > 0.0 { 1.0 / norm } else { 0.0 }
  { k, cx, cy, scale, required, }
}

///|
fn Ifd::lens(self : Ifd, active : Rect) -> Lens raise DngError {
  let be = Tiff::{ data: self.file.data, le: false, }
  let mut bad : BadPixels? = None
  let maps = []
  let radial = []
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
      if version <= 0x01070100U && tag == 51008 && kind == 4 && bad is None {
        guard length == 8 else {
          raise Invalid("invalid FixBadPixelsConstant size")
        }
        let marker = be.word(pos)
        let phase = be.word(pos + 4)
        guard marker >= 0 && marker <= 65535 && phase >= 0 && phase <= 3 else {
          raise Invalid("invalid FixBadPixelsConstant parameters")
        }
        bad = Some({ marker, required, })
      } else if version <= 0x01070100U && tag == 51009 && kind == 9 {
        guard maps.length() < 32 && n <= 16 * 1024 * 1024 else {
          raise Unsupported("GainMap list too large")
        }
        maps.push(be.gain_map(pos, length, required))
      } else if version <= 0x01070100U && tag == 51022 && kind == 3 {
        guard radial.length() < 8 else {
          raise Unsupported("too many radial corrections")
        }
        radial.push(be.vignette(pos, length, active, required))
      } else if required {
        raise Unsupported("required DNG opcode \{kind} in tag \{tag}")
      }
      pos += length
    }
    guard pos == end else { raise Invalid("invalid opcode list length") }
  }
  { bad, maps, radial, }
}

///|
// Use each pixel center in the active image. Clamp grid indices at the map
// edges. A clipped map can extend beyond a cropped sensor readout.
fn GainMap::apply(
  self : GainMap,
  values : FixedArray[Double],
  w : Int32,
  h : Int32,
) -> Unit {
  let right = self.right.min(w)
  let bottom = self.bottom.min(h)
  if self.left >= right || self.top >= bottom {
    return
  }
  let cols = self.cols
  let grid = self.gains
  let ix = FixedArray::make(right, 0)
  let fx = FixedArray::make(right, 0.0)
  for x = self.left; x < right; x = x + self.col_pitch {
    let u = ((x.to_double() + 0.5) / w.to_double() - self.origin_x) /
      self.spacing_x
    let a = u.clamp(min=0.0, max=(cols - 1).to_double())
    ix[x] = a.to_int()
    fx[x] = a - ix[x].to_double()
  }
  for y = self.top; y < bottom; y = y + self.row_pitch {
    let v = ((y.to_double() + 0.5) / h.to_double() - self.origin_y) /
      self.spacing_y
    let b = v.clamp(min=0.0, max=(self.rows - 1).to_double())
    let row = b.to_int()
    let fy = b - row.to_double()
    let top = row * cols
    let low = (row + 1).min(self.rows - 1) * cols
    for x = self.left; x < right; x = x + self.col_pitch {
      let x0 = ix[x]
      let x1 = (x0 + 1).min(cols - 1)
      let f = fx[x]
      let a = grid[top + x0] * (1.0 - f) + grid[top + x1] * f
      let b = grid[low + x0] * (1.0 - f) + grid[low + x1] * f
      let gain = a * (1.0 - fy) + b * fy
      let i = y * w + x
      values[i] = (values[i] * gain).min(1.0)
    }
  }
}

///|
// DNG 1.7.1 p. 111. Normalize squared distance by the farthest corner.
fn Vignette::gain(self : Vignette, x : Int32, y : Int32) -> Double {
  let dx = x.to_double() - self.cx
  let dy = y.to_double() - self.cy
  let t = (dx * dx + dy * dy) * self.scale
  let k = self.k
  1.0 + t * (k[0] + t * (k[1] + t * (k[2] + t * (k[3] + t * k[4]))))
}
