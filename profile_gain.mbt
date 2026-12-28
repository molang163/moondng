// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// DNG 1.7.1 pp. 71–73, 86–88. Each spatial node stores a curve, unlike the
// per-channel scalar gains in an OpcodeList2 or OpcodeList3 GainMap.
priv struct ProfileGainTable {
  area : Rect
  version : Int32
  gamma : Double
  rows : Int32
  cols : Int32
  levels : Int32
  spacing_y : Double
  spacing_x : Double
  origin_y : Double
  origin_x : Double
  weights : FixedArray[Double]
  gains : FixedArray[Double]
}

///|
fn Ifd::profile_gain_table(
  self : Ifd,
  area : Rect,
  tag : Int32,
  report : (String) -> Unit,
) -> ProfileGainTable raise DngError {
  let v2 = tag == 52544
  let (_, n, p) = self.field(tag, [7])
  let header = if v2 { 80 } else { 64 }
  guard n >= header else { raise Invalid("truncated ProfileGainTableMap") }
  let f = self.file
  let kind = if v2 { f.word(p + 64) } else { 3 }
  let width = match kind {
    0 => 1
    1 | 2 => 2
    3 => 4
    _ => raise Invalid("invalid ProfileGainTableMap2 DataType")
  }
  let gamma = if v2 {
    Float::reinterpret_from_int(f.word(p + 68)).to_double()
  } else {
    1.0
  }
  guard gamma >= 0.25 && gamma <= 4.0 else {
    raise Invalid("invalid ProfileGainTableMap2 Gamma")
  }
  // Affine scaling commutes with linear interpolation along all three axes.
  let (low, span) = if kind < 2 {
    let a = Float::reinterpret_from_int(f.word(p + 72)).to_double()
    let b = Float::reinterpret_from_int(f.word(p + 76)).to_double()
    guard a >= 0.0 && b >= a && b.is_finite() else {
      raise Invalid("invalid ProfileGainTableMap2 gain range")
    }
    (a, b - a)
  } else {
    (0.0, 0.0)
  }
  let rows = f.word(p)
  let cols = f.word(p + 4)
  let levels = f.word(p + 40)
  guard rows > 0 &&
    cols > 0 &&
    levels > 0 &&
    rows <= (n - header) / width / cols / levels else {
    raise Invalid("invalid ProfileGainTableMap dimensions")
  }
  guard rows * cols * levels <= 4_194_304 else {
    raise Unsupported("ProfileGainTableMap exceeds 4194304 values")
  }
  let spacing_y = f.real64(p + 8)
  let spacing_x = f.real64(p + 16)
  guard spacing_y > 0.0 && spacing_x > 0.0 else {
    raise Invalid("invalid ProfileGainTableMap spacing")
  }
  let origin_y = f.real64(p + 24)
  let origin_x = f.real64(p + 32)
  let weights = FixedArray::make(5, 0.0)
  for i in 0..<5 {
    let v = Float::reinterpret_from_int(f.word(p + 44 + i * 4)).to_double()
    guard v.is_finite() else {
      raise Invalid("invalid ProfileGainTableMap weight")
    }
    weights[i] = v
  }
  let gains = FixedArray::make(rows * cols * levels, 0.0)
  for i in 0..<gains.length() {
    let at = p + header + i * width
    let v = match kind {
      0 => low + f.data[at].to_int().to_double() / 255.0 * span
      1 => low + f.short(at).to_double() / 65535.0 * span
      2 => expand_float(f.short(at), 16).to_double()
      _ => Float::reinterpret_from_int(f.word(at)).to_double()
    }
    guard v.is_finite() && v >= 0.0 else {
      raise Invalid("invalid ProfileGainTableMap gain")
    }
    gains[i] = v
  }
  let tail = n - header - gains.length() * width
  if tail > 0 {
    report("ignored \{tail} trailing bytes after the gain table")
  }
  {
    area,
    version: if v2 {
      2
    } else {
      1
    },
    gamma,
    rows,
    cols,
    levels,
    spacing_y,
    spacing_x,
    origin_y,
    origin_x,
    weights,
    gains,
  }
}

///|
fn ProfileGainTable::curve(
  self : ProfileGainTable,
  offset : Int32,
  next : Int32,
  fraction : Double,
) -> Double {
  let a = self.gains[offset]
  a + (self.gains[offset + next] - a) * fraction
}

///|
// x,y are centers in the post-warp sensor grid, before crop and orientation.
// RGB is linear RIMM with the profile's baseline exposure already applied.
fn ProfileGainTable::gain(
  self : ProfileGainTable,
  x : Double,
  y : Double,
  r : Double,
  g : Double,
  b : Double,
) -> Double {
  let area = self.area
  let u = (((x - area.x.to_double()) / area.width.to_double() - self.origin_x) /
  self.spacing_x).clamp(min=0.0, max=(self.cols - 1).to_double())
  let v = (((y - area.y.to_double()) / area.height.to_double() - self.origin_y) /
  self.spacing_y).clamp(min=0.0, max=(self.rows - 1).to_double())
  let w = self.weights
  let value = r * w[0] +
    g * w[1] +
    b * w[2] +
    r.min(g).min(b) * w[3] +
    r.max(g).max(b) * w[4]
  // The specified floating-point index is value * N, not value * (N-1).
  let n = self.levels
  let index = if self.gamma == 1.0 {
    value
  } else {
    @math.pow(value.clamp(min=0.0, max=1.0), self.gamma)
  }
  let z = (index * n.to_double()).clamp(min=0.0, max=(n - 1).to_double())
  let i = u.to_int()
  let j = v.to_int()
  let k = z.to_int()
  let du = u - i.to_double()
  let dv = v - j.to_double()
  let dz = z - k.to_double()
  let pos = (j * self.cols + i) * n + k
  let right = if i + 1 < self.cols { n } else { 0 }
  let down = if j + 1 < self.rows { self.cols * n } else { 0 }
  let next = if k + 1 < n { 1 } else { 0 }
  let a = self.curve(pos, next, dz)
  let b = self.curve(pos + right, next, dz)
  let c = self.curve(pos + down, next, dz)
  let d = self.curve(pos + down + right, next, dz)
  let top = a + (b - a) * du
  let bottom = c + (d - c) * du
  top + (bottom - top) * dv
}
