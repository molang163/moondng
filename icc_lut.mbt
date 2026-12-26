// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// ICC.1:2022 §§10.10–12. In A2B0 the legacy LUT matrix must be the
// identity for device input. mAB instead has a post-CLUT affine matrix.
priv struct IccLut {
  a : Array[IccCurve]
  grid : IccGrid?
  m : Array[IccCurve]
  matrix : Array[Double]
  b : Array[IccCurve]
  lab_scale : Double
}

///|
priv struct IccGrid {
  dims : Array[Int32]
  strides : Array[Int32]
  samples : IccSamples
}

///|
// The innermost index varies fastest. Check by division before taking
// the product so even a 15-channel table cannot overflow a Bytes index.
fn icc_grid(
  data : BytesView,
  dims : Array[Int32],
  width : Int32,
) -> IccGrid raise DngError {
  guard width == 1 || width == 2 else {
    raise Invalid("invalid ICC CLUT precision")
  }
  let strides = Array::make(dims.length(), 0)
  let mut n = 3
  for k in 0..<dims.length() {
    let i = dims.length() - k - 1
    guard dims[i] >= 2 && n <= data.length() / width / dims[i] else {
      raise Invalid("truncated or invalid ICC CLUT")
    }
    strides[i] = n
    n *= dims[i]
  }
  { dims, strides, samples: { data: data[:n * width], width, }, }
}

///|
fn icc_lut(
  data : BytesView,
  channels : Int32,
  lab : Bool,
) -> (String, IccLut) raise DngError {
  guard data.length() >= 12 && data[8].to_int() == channels && data[9] == 3 else {
    raise Invalid("invalid ICC A2B0 channel counts")
  }
  let lab_scale = if lab { 1.0 } else { 0.0 }
  if data[:4] == b"mAB " {
    return ("mAB", icc_mab(data, channels, lab_scale))
  }
  let (name, width, start, n_in, n_out) = match data[:4] {
    b"mft1" => ("mft1", 1, 48, 256, 256)
    b"mft2" => {
      guard data.length() >= 52 else { raise Invalid("truncated ICC lut16") }
      ("mft2", 2, 52, icc_short(data, 48), icc_short(data, 50))
    }
    _ => raise Unsupported("ICC A2B0 type")
  }
  guard n_in >= 2 && n_in <= 4096 && n_out >= 2 && n_out <= 4096 else {
    raise Invalid("invalid ICC LUT curve size")
  }
  let first = start + width * n_in * channels
  guard first <= data.length() else {
    raise Invalid("truncated ICC input tables")
  }
  for i in 0..<9 {
    guard icc_word(data, 12 + i * 4) == (if i % 4 == 0 { 65536 } else { 0 }) else {
      raise Invalid("non-identity ICC LUT matrix for device input")
    }
  }
  let dims = Array::make(channels, data[10].to_int())
  let grid = icc_grid(data[first:], dims, width)
  let last = first + grid.samples.data.length()
  guard data.length() - last >= width * n_out * 3 else {
    raise Invalid("truncated ICC output tables")
  }
  fn table(pos : Int32, entries : Int32, i : Int32) -> IccCurve {
    let at = pos + width * entries * i
    Samples({ data: data[at:at + width * entries], width, })
  }
  // Only lut16Type uses the v2 Lab encoding, even inside v4 profiles.
  let lab_scale = if lab && width == 2 { 65535.0 / 65280.0 } else { lab_scale }
  (
    name,
    {
      a: Array::makei(channels, i => table(start, n_in, i)),
      grid: Some(grid),
      m: [],
      matrix: [],
      b: Array::makei(3, i => table(last, n_out, i)),
      lab_scale,
    },
  )
}

///|
fn icc_mab(
  data : BytesView,
  channels : Int32,
  lab_scale : Double,
) -> IccLut raise DngError {
  guard data.length() >= 32 else { raise Invalid("truncated ICC mAB header") }
  let offsets = Array::makei(5, i => icc_word(data, 12 + 4 * i))
  for at in offsets {
    guard at == 0 || (at >= 32 && at % 4 == 0 && at < data.length()) else {
      raise Invalid("invalid ICC mAB offset")
    }
  }
  guard offsets[0] != 0 &&
    (offsets[1] == 0) == (offsets[2] == 0) &&
    (offsets[3] == 0) == (offsets[4] == 0) &&
    (channels == 3 || offsets[3] != 0) else {
    raise Invalid("incomplete ICC mAB transform")
  }
  // Curve sets may be shared. A matrix or CLUT cannot also be another
  // type of element, even when both parsers can consume the same bytes.
  for i in [1, 3] {
    if offsets[i] != 0 {
      for j, at in offsets {
        guard i == j || offsets[i] != at else {
          raise Invalid("overlapping ICC mAB elements")
        }
      }
    }
  }
  // Processing elements may occur in any order. Bound each to its next
  // neighbour so a truncated curve cannot read into an adjacent element.
  fn element(i : Int32) -> BytesView {
    let start = offsets[i]
    let mut end = data.length()
    for at in offsets {
      if at > start {
        end = end.min(at)
      }
    }
    data[start:end]
  }
  fn curves(i : Int32, n : Int32) -> Array[IccCurve] raise DngError {
    if offsets[i] == 0 {
      return []
    }
    let block = element(i)
    let mut pos = 0
    Array::makei(n, j => {
      guard pos <= block.length() else {
        raise Invalid("truncated ICC curve set")
      }
      let (curve, len) = icc_curve(block[pos:])
      pos += len
      if j + 1 < n && pos % 4 != 0 {
        guard block.length() - pos >= 4 - pos % 4 else {
          raise Invalid("truncated ICC curve padding")
        }
        pos += 4 - pos % 4
      }
      curve
    })
  }
  let grid = if offsets[3] == 0 {
    None
  } else {
    let block = element(3)
    guard block.length() >= 20 else {
      raise Invalid("truncated ICC CLUT header")
    }
    let dims = Array::makei(channels, i => block[i].to_int())
    Some(icc_grid(block[20:], dims, block[16].to_int()))
  }
  let matrix = if offsets[1] == 0 {
    []
  } else {
    let block = element(1)
    guard block.length() >= 48 else {
      raise Invalid("truncated ICC mAB matrix")
    }
    Array::makei(12, i => icc_fixed(block, 4 * i))
  }
  {
    a: curves(4, channels),
    grid,
    m: curves(2, 3),
    matrix,
    b: curves(0, 3),
    lab_scale,
  }
}

///|
// Interpolate a simplex by visiting its vertices in descending order of
// the local coordinates. In 3D this is tetrahedral interpolation. For
// two inputs blend lines. For DeviceN, linearly blend adjacent slices
// on each leading axis, keeping tetrahedra on the last three axes. A
// single N-dimensional simplex gives different results for cross terms.
fn IccGrid::lookup(
  self : IccGrid,
  profile : IccProfile,
  values : FixedArray[Double],
  curves : Array[IccCurve],
) -> (Double, Double, Double) {
  let n = self.dims.length()
  let start = if n == 2 { 1 } else { (n - 3).max(0) }
  let order = FixedArray::make(n, (0.0, 0))
  let mut base = 0
  for i in 0..<n {
    let v = curves[i].apply(profile.input(values, i))
    let x = v * (self.dims[i] - 1).to_double()
    let lo = x.to_int().min(self.dims[i] - 2)
    base += lo * self.strides[i]
    let frac = x - lo.to_double()
    let mut j = i
    while j > start && order[j - 1].0 < frac {
      order[j] = order[j - 1]
      j -= 1
    }
    order[j] = (frac, self.strides[i])
  }
  fn slice(at : Int32) -> Double {
    let mut pos = at
    let mut prev = self.samples.at(pos)
    let mut y = prev
    for i in start..<n {
      let (weight, stride) = order[i]
      pos += stride
      let next = self.samples.at(pos)
      y += weight * (next - prev)
      prev = next
    }
    y
  }
  fn blend(axis : Int32, at : Int32) -> Double {
    if axis == start {
      return slice(at)
    }
    let (t, stride) = order[axis]
    if t == 1.0 {
      return blend(axis + 1, at + stride)
    }
    let low = blend(axis + 1, at)
    if t == 0.0 {
      low
    } else {
      low + t * (blend(axis + 1, at + stride) - low)
    }
  }
  (blend(0, base), blend(0, base + 1), blend(0, base + 2))
}

///|
fn IccLut::xyz(
  self : IccLut,
  profile : IccProfile,
  values : FixedArray[Double],
) -> (Double, Double, Double) {
  let (x, y, z) = if self.grid is Some(grid) {
    grid.lookup(profile, values, self.a)
  } else {
    (
      profile.input(values, 0),
      profile.input(values, 1),
      profile.input(values, 2),
    )
  }
  let (x, y, z) = if self.matrix.is_empty() {
    (x, y, z)
  } else {
    let RGB(u, v, w) = matrix_rgb(
      self.matrix,
      self.m[0].apply(x),
      self.m[1].apply(y),
      self.m[2].apply(z),
    )
    (u + self.matrix[9], v + self.matrix[10], w + self.matrix[11])
  }
  let u = self.b[0].apply(x)
  let v = self.b[1].apply(y)
  let w = self.b[2].apply(z)
  let scale = self.lab_scale
  if scale == 0.0 {
    // u1Fixed15Number for XYZ. For mft1, where the ICC leaves 8-bit
    // XYZ unspecified, expand to 16 bits as in LittleCMS.
    let k = 65535.0 / 32768.0
    (u * k, v * k, w * k)
  } else {
    let fy = (100.0 * (u * scale).min(1.0) + 16.0) / 116.0
    let a = 255.0 * (v * scale).min(1.0) - 128.0
    let b = 255.0 * (w * scale).min(1.0) - 128.0
    (
      0.9642 * icc_inverse_lab(fy + a / 500.0),
      icc_inverse_lab(fy),
      0.8249 * icc_inverse_lab(fy - b / 200.0),
    )
  }
}
