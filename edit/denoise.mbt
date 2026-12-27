// SPDX-License-Identifier: Apache-2.0

///|
// Noise reduction. Overlapping blocks of 8×8 pixels go through a cosine
// transform, which gathers detail in a few strong coefficients while sensor
// noise spreads over all of them. Weak coefficients are dropped and the blocks
// are added up again. Coarser noise is removed the same way from reduced
// copies. How weak is weak is measured in flat parts of the photograph, see
// `NoiseSample`.

///|
/// One channel of a picture.
priv struct Plane {
  width : Int32
  height : Int32
  data : FixedArray[Float]
}

///|
fn Plane::new(width : Int32, height : Int32) -> Plane {
  { width, height, data: FixedArray::make(width * height, 0.0F), }
}

///|
/// Undo `transform` for coefficients divided by 64.
fn restore(d : FixedArray[Float], at : Int32, step : Int32) -> Unit {
  let v0 = d[at]
  let v1 = d[at + step]
  let v2 = d[at + 2 * step]
  let v3 = d[at + 3 * step]
  let v4 = d[at + 4 * step]
  let v5 = d[at + 5 * step]
  let v6 = d[at + 6 * step]
  let v7 = d[at + 7 * step]
  let s0 = v0 + v4
  let s1 = v0 - v4
  let s3 = v2 + v6
  let s2 = (v2 - v6) * 1.4142135F - s3
  let e0 = s0 + s3
  let e3 = s0 - s3
  let e1 = s1 + s2
  let e2 = s1 - s2
  let z3 = v5 + v3
  let z0 = v5 - v3
  let z1 = v1 + v7
  let z2 = v1 - v7
  let z5 = (z0 + z2) * 1.847759F
  let o7 = z1 + z3
  let o6 = z5 - z0 * 2.613126F - o7
  let o5 = (z1 - z3) * 1.4142135F - o6
  let o4 = z5 - z2 * 1.0823922F - o5
  d[at] = e0 + o7
  d[at + 7 * step] = e0 - o7
  d[at + step] = e1 + o6
  d[at + 6 * step] = e1 - o6
  d[at + 2 * step] = e2 + o5
  d[at + 5 * step] = e2 - o5
  d[at + 3 * step] = e3 + o4
  d[at + 4 * step] = e3 - o4
}

///|
fn Plane::load(
  self : Plane,
  x : Int32,
  y : Int32,
  block : FixedArray[Float],
) -> Unit {
  for j in 0..<8 {
    let at = (y + j) * self.width + x
    self.data.blit_to(block, len=8, src_offset=at, dst_offset=j * 8)
    transform(block, j * 8, 1)
  }
  for i in 0..<8 {
    transform(block, i, 8)
  }
}

///|
/// Block positions along one axis: `first`, then every `step` pixels, and
/// both ends of the axis.
fn block_starts(size : Int32, first : Int32, step : Int32) -> Array[Int32] {
  let list = if first > 0 { [0] } else { [] }
  let mut at = first
  while at < size - 8 {
    list.push(at)
    at += step
  }
  list.push(size - 8)
  list
}

///|
/// Remainder that is never negative.
fn modulo(a : Int32, n : Int32) -> Int32 {
  (a % n + n) % n
}

///|
/// Run `act` for every block. They start every 5 pixels in every third row,
/// shifted by 2 pixels from row to row, so that no regular pattern shows.
/// `left` and `top` place the raster on the grid shared by all parts of a
/// picture.
fn each_block(
  width : Int32,
  height : Int32,
  left : Int32,
  top : Int32,
  act : (Int32, Int32) -> Unit,
) -> Unit {
  let columns = Array::makei(5, i => block_starts(width, modulo(i - left, 5), 5))
  for y in block_starts(height, modulo(-top, 3), 3) {
    let row = modulo(top + y, 15) / 3
    for x in columns[row * 2 % 5] {
      act(x, y)
    }
  }
}

///|
/// One divided by 64 times the number of blocks over each pixel.
fn block_shares(
  width : Int32,
  height : Int32,
  left : Int32,
  top : Int32,
) -> FixedArray[Float] {
  let count = FixedArray::make(width * height, 0)
  each_block(width, height, left, top, (x, y) => {
    for j in 0..<8 {
      let at = (y + j) * width + x
      for i in 0..<8 {
        count[at + i] += 1
      }
    }
  })
  count.map(n => 1.0F / Float::from_int(64 * n))
}

///|
/// Drop coefficients whose square is below `limits` and shrink those not far
/// above.
fn Plane::clean(
  self : Plane,
  limits : FixedArray[Float],
  left : Int32,
  top : Int32,
  shares : FixedArray[Float],
) -> Plane {
  let { width, height, .. } = self
  let result = Plane::new(width, height)
  let out = result.data
  let block = FixedArray::make(64, 0.0F)
  each_block(width, height, left, top, (x, y) => {
    self.load(x, y, block)
    for i in 1..<64 {
      let v = block[i]
      let e = v * v
      let n = limits[i]
      block[i] = if e > n {
        let r = n / e
        v * (1.0F - r * r)
      } else {
        0.0F
      }
    }
    for i in 0..<8 {
      restore(block, i, 8)
    }
    for j in 0..<8 {
      let r = j * 8
      restore(block, r, 1)
      let at = (y + j) * width + x
      for i in 0..<8 {
        out[at + i] += block[r + i]
      }
    }
  })
  for i in 0..<out.length() {
    out[i] *= shares[i]
  }
  result
}

///|
/// Average 2×2 pixels.
fn Plane::halve(self : Plane) -> Plane {
  let half = Plane::new((self.width + 1) / 2, (self.height + 1) / 2)
  let d = self.data
  for y in 0..<half.height {
    let upper = 2 * y * self.width
    let lower = (2 * y + 1).min(self.height - 1) * self.width
    for x in 0..<half.width {
      let l = 2 * x
      let r = (l + 1).min(self.width - 1)
      half.data[y * half.width + x] = 0.25F *
        (d[upper + l] + d[upper + r] + d[lower + l] + d[lower + r])
    }
  }
  half
}

///|
/// Add `share` times a plane of half the size, interpolated.
fn Plane::add_double(self : Plane, half : Plane, share : Float) -> Unit {
  let d = half.data
  let line = FixedArray::make(half.width, 0.0F)
  for y in 0..<self.height {
    let near = y / 2
    let far = if (y & 1) == 0 {
      (near - 1).max(0)
    } else {
      (near + 1).min(half.height - 1)
    }
    for x in 0..<half.width {
      line[x] = share *
        (0.75F * d[near * half.width + x] + 0.25F * d[far * half.width + x])
    }
    for x in 0..<self.width {
      let near = x / 2
      let far = if (x & 1) == 0 {
        (near - 1).max(0)
      } else {
        (near + 1).min(half.width - 1)
      }
      self.data[y * self.width + x] += 0.75F * line[near] + 0.25F * line[far]
    }
  }
}

///|
/// Clean a plane on several scales. Each works on what the finer one left.
/// `limits` and `shares` hold one entry per scale.
fn Plane::clean_scales(
  self : Plane,
  limits : ArrayView[FixedArray[Float]],
  left : Int32,
  top : Int32,
  shares : ArrayView[FixedArray[Float]],
) -> Plane {
  let clean = self.clean(limits[0], left, top, shares[0])
  if limits.length() > 1 {
    let half = clean.halve()
    let better = half.clean_scales(limits[1:], left >> 1, top >> 1, shares[1:])
    clean.add_double(half, -1.0F)
    clean.add_double(better, 1.0F)
  }
  clean
}

///|
/// What noise reduction takes away from the steady values of a view: one
/// plane of brightness or two of color.
priv struct Removed {
  sample : NoiseSample
  strength : Float
  planes : Array[FixedArray[Float]]
}

///|
/// Share of the noise to remove and the limit for detail in units of the
/// noise. The amount 50 removes the noise as measured. Less leaves some of
/// it, more also drops detail that is a little stronger.
fn noise_amount(amount : Double) -> (Float, Float) {
  let amount = amount / 50.0
  (
    Float::from_double(amount.min(1.0)),
    Float::from_double(2.3 * amount.max(1.0)),
  )
}

///|
/// Position of the raster on the grid of blocks, and the shares of the
/// blocks on `scales` scales starting with `first`.
fn View::blocks(
  self : View,
  first : Int32,
  scales : Int32,
) -> (Int32, Int32, Array[FixedArray[Float]]) {
  let left = (self.x * self.scale).round().to_int() >> first
  let top = (self.y * self.scale).round().to_int() >> first
  let width = (self.width + (1 << first) - 1) >> first
  let height = (self.height + (1 << first) - 1) >> first
  let shares = Array::makei(scales, n => {
    let more = (1 << n) - 1
    block_shares((width + more) >> n, (height + more) >> n, left >> n, top >> n)
  })
  (left, top, shares)
}

///|
fn View::measure(self : View, sample : NoiseSample) -> NoiseLimits {
  sample.measure(self.scale, self.mapping.a != 0.0 && self.mapping.b != 0.0)
}

///|
/// A strong isolated point survives the cosine threshold and spreads into
/// coarser scales. Replace it before the transform if it stands beyond all
/// eight neighbours by both the noise threshold and their own range. Wait
/// until the scan finishes so adjacent decisions use the original samples.
fn Plane::isolated(self : Plane, variance : Float) -> Array[(Int32, Float)] {
  let { width, height, data, } = self
  let limit = 3.0F * variance.sqrt()
  let points = []
  for y in 1..<(height - 1) {
    for i in (y * width + 1)..<((y + 1) * width - 1) {
      let v = data[i]
      let left = data[i - 1]
      let right = data[i + 1]
      let mut low = left.min(right)
      let mut high = left.max(right)
      if v >= low - limit && v <= high + limit {
        continue
      }
      let mut sum = left + right
      for j in (i - 1)..<(i + 2) {
        let above = data[j - width]
        let below = data[j + width]
        low = low.min(above).min(below)
        high = high.max(above).max(below)
        sum += above + below
      }
      if (v - high).max(low - v) > limit.max(high - low) {
        points.push((i, v - sum * 0.125F))
      }
    }
  }
  for (i, delta) in points {
    data[i] -= delta
  }
  points
}

///|
fn View::light_noise(
  self : View,
  sample : NoiseSample,
  strength : Float,
) -> FixedArray[Float] {
  if self.light_removed is Some(r) &&
    r.strength == strength &&
    physical_equal(r.sample, sample) {
    return r.planes[0]
  }
  let scales = noise_scales(self.scale)
  let noise = self.measure(sample)
  let limits = noise.for_scales(0, scales, strength)
  let (left, top, shares) = self.blocks(0, scales)
  let plane = sample.plane(self.data, self.width, self.height, 0)
  let points = plane.isolated(noise.total[0])
  let clean = plane.clean_scales(limits[:], left, top, shares[:])
  let removed = plane.data
  for i, v in clean.data {
    removed[i] -= v
  }
  for (i, delta) in points {
    removed[i] += delta
  }
  self.light_removed = Some({ sample, strength, planes: [removed], })
  removed
}

///|
/// Color is cleaned in half the size, which is all that most sensors see of
/// it. Finer differences only stay where they are strong, at the border
/// between two colors.
fn View::color_noise(
  self : View,
  sample : NoiseSample,
  strength : Float,
) -> Array[FixedArray[Float]] {
  if self.color_removed is Some(r) &&
    r.strength == strength &&
    physical_equal(r.sample, sample) {
    return r.planes
  }
  let scales = noise_scales(self.scale, color=true)
  let noise = self.measure(sample)
  let (left, top, shares) = self.blocks(1, scales)
  let planes = Array::makei(2, k => {
    let limits = noise.for_scales(k + 1, scales, strength)
    let plane = sample.plane(self.data, self.width, self.height, k + 1)
    let points = plane.isolated(noise.total[k + 1])
    let half = plane.halve()
    let clean = half.clean_scales(limits[:], left, top, shares[:])
    plane.add_double(half, -1.0F)
    let limit = 3.0F * strength * strength * noise.fine[k]
    let removed = plane.data
    for i in 0..<removed.length() {
      let v = removed[i]
      if v * v > limit {
        let r = limit / (v * v)
        removed[i] = v * r * r
      }
    }
    for i, v in clean.data {
      half.data[i] -= v
    }
    plane.add_double(half, 1.0F)
    for (i, delta) in points {
      removed[i] += delta
    }
    removed
  })
  self.color_removed = Some({ sample, strength, planes, })
  planes
}

///|
/// A rectangle of the view with less noise in brightness and color.
fn View::quiet(
  self : View,
  sample : NoiseSample,
  light : Double,
  color : Double,
  left : Int32,
  top : Int32,
  width : Int32,
  height : Int32,
) -> View {
  let none = FixedArray::make(0, 0.0F)
  let (light_share, strength) = noise_amount(light)
  let y = if light > 0.0 { self.light_noise(sample, strength) } else { none }
  let (color_share, strength) = noise_amount(color)
  let (u, v) = if color > 0.0 {
    let planes = self.color_noise(sample, strength)
    (planes[0], planes[1])
  } else {
    (none, none)
  }
  // Squaring the steady values lifted the light by the variance of the noise.
  // Keep the average light when the noise goes.
  let total = self.measure(sample).total
  let k = 0.25F * light_share * (2.0F - light_share) * total[0]
  let j = 0.25F * color_share * (2.0F - color_share)
  let lift = sample.unit * (k + j * (0.7225F * total[1] + 0.0225F * total[2]))
  let lift_green = sample.unit * (k + j * 0.0225F * (total[1] + total[2]))
  let lift_blue = sample.unit *
    (k + j * (0.0225F * total[1] + 0.7225F * total[2]))
  let data = self.data
  let out = FixedArray::make(width * height * 3, 0.0F)
  let mut o = 0
  for j in top..<(top + height) {
    let row = j * self.width + left
    for p in row..<(row + width) {
      let i = p * 3
      let dy = if light > 0.0 { light_share * y[p] } else { 0.0F }
      let (du, dv) = if color > 0.0 {
        (color_share * u[p], color_share * v[p])
      } else {
        (0.0F, 0.0F)
      }
      let g = dy - 0.15F * (du + dv)
      let r = sample.steady(data[i]) - g - du
      let b = sample.steady(data[i + 2]) - g - dv
      out[o] = sample.light(r) + lift
      out[o + 1] = sample.light(sample.steady(data[i + 1]) - g) + lift_green
      out[o + 2] = sample.light(b) + lift_blue
      o += 3
    }
  }
  {
    ..self,
    width,
    height,
    x: self.x + left.to_double() / self.scale,
    y: self.y + top.to_double() / self.scale,
    data: out,
    light_removed: None,
    color_removed: None,
  }
}
