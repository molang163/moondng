// SPDX-License-Identifier: Apache-2.0

///|
/// Rows above and below a band that sharpening reads.
fn sharpen_reach(sigma : Double) -> Int32 {
  (3.0 * sigma).ceil().to_int().max(1)
}

///|
/// Gaussian weights from the center outwards, adding up to one in total.
fn gaussian(sigma : Double, reach : Int32) -> FixedArray[Float] {
  let weights = FixedArray::makei(reach + 1, i => {
    let x = i.to_double() / sigma
    @math.exp(-0.5 * x * x)
  })
  let mut sum = weights[0]
  for i in 1..<=reach {
    sum += 2.0 * weights[i]
  }
  weights.map(w => Float::from_double(w / sum))
}

///|
/// Separable blur of one plane with mirrored borders.
fn blur(
  source : FixedArray[Float],
  width : Int32,
  height : Int32,
  weights : FixedArray[Float],
) -> FixedArray[Float] {
  let reach = weights.length() - 1
  let across = FixedArray::make(source.length(), 0.0F)
  let line = FixedArray::make(width + 2 * reach, 0.0F)
  for y in 0..<height {
    let at = y * width
    source.blit_to(line, len=width, src_offset=at, dst_offset=reach)
    for i in 1..<=reach {
      line[reach - i] = line[reach + i.min(width - 1)]
      line[reach + width - 1 + i] = line[reach + (width - 1 - i).max(0)]
    }
    for x in 0..<width {
      let mut sum = weights[0] * line[x + reach]
      for i in 1..<=reach {
        sum += weights[i] * (line[x + reach - i] + line[x + reach + i])
      }
      across[at + x] = sum
    }
  }
  let down = FixedArray::make(source.length(), 0.0F)
  for y in 0..<height {
    let at = y * width
    let w = weights[0]
    for x in 0..<width {
      down[at + x] = w * across[at + x]
    }
    for i in 1..<=reach {
      let up = (if y >= i { y - i } else { (i - y).min(height - 1) }) * width
      let low = (if y + i < height {
          y + i
        } else {
          (2 * height - 2 - y - i).max(0)
        }) *
        width
      let w = weights[i]
      for x in 0..<width {
        down[at + x] += w * (across[up + x] + across[low + x])
      }
    }
  }
  down
}

///|
/// Unsharp mask on the brightness of finished code values. Strong edges are
/// limited so they do not grow halos, and masking spares smooth areas.
fn Raster::sharpen(
  self : Raster,
  amount : Double,
  sigma : Double,
  masking : Double,
) -> Unit {
  let width = self.width + 2 * self.margin
  let height = self.height + 2 * self.margin
  let data = self.data
  let light = FixedArray::makei(width * height, p => {
    0.299F * data[p * 3] + 0.587F * data[p * 3 + 1] + 0.114F * data[p * 3 + 2]
  })
  let soft = blur(light, width, height, gaussian(sigma, sharpen_reach(sigma)))
  let amount = Float::from_double(amount / 100.0 * 1.6)
  let high = Float::from_double(masking / 100.0 * 0.12)
  let low = high * 0.25F
  for y in 0..<height {
    let up = if y > 0 { -width } else { 0 }
    let below = if y + 1 < height { width } else { 0 }
    for x in 0..<width {
      let p = y * width + x
      let d = light[p] - soft[p]
      let mut change = amount * d / (1.0F + 5.0F * d.abs())
      if high > 0.0F {
        let left = if x > 0 { 1 } else { 0 }
        let right = if x + 1 < width { 1 } else { 0 }
        let gx = soft[p + right] - soft[p - left]
        let gy = soft[p + below] - soft[p + up]
        change *= smoothstep((gx * gx + gy * gy).sqrt(), low, high)
      }
      let i = p * 3
      data[i] = unit(data[i] + change)
      data[i + 1] = unit(data[i + 1] + change)
      data[i + 2] = unit(data[i + 2] + change)
    }
  }
}

///|
/// Side of the repeating grain pattern in grains.
const GRAIN_SIDE : Int32 = 256

///|
/// Normally distributed values, the same on every machine.
let grain_pattern : @lazy.Lazy[FixedArray[Float]] = @lazy.Lazy(() => {
  let mut seed : UInt64 = 0x9e3779b97f4a7c15
  fn next() -> Double {
    // xorshift64*, scaled to (0, 1).
    seed = seed ^ (seed >> 12)
    seed = seed ^ (seed << 25)
    seed = seed ^ (seed >> 27)
    let v = (seed * 0x2545f4914f6cdd1d) >> 32
    (v.to_double() + 0.5) / 4294967296.0
  }

  FixedArray::makei(GRAIN_SIDE * GRAIN_SIDE, _ => {
    let r = (-2.0 * @math.ln(next())).sqrt()
    Float::from_double(r * @math.cos(2.0 * @math.PI * next()))
  })
})

///|
/// Film grain that stays at the same place of the picture at every zoom.
fn Raster::add_grain(self : Raster, amount : Double, view : View) -> Unit {
  // One grain covers 1.8 finished pixels. Smaller views average several.
  let size = 1.8
  let step = 1.0 / (view.scale * size)
  let fade = (1.0 / step).min(1.0)
  let amount = Float::from_double(amount / 100.0 * 0.075 * fade)
  let mask = GRAIN_SIDE - 1
  let data = self.data
  let pattern = grain_pattern.force()
  let step32 = Float::from_double(step)
  for y in 0..<view.height {
    let v = view.y / size + (y.to_double() + 0.5) * step
    let top = v.floor()
    let fy = Float::from_double(v - top)
    let j = (top.to_int() & mask) * GRAIN_SIDE
    let k = ((top.to_int() + 1) & mask) * GRAIN_SIDE
    let start = view.x / size + 0.5 * step
    let whole = start.floor()
    let origin = whole.to_int()
    let start = Float::from_double(start - whole)
    for x in 0..<view.width {
      let u = start + step32 * Float::from_int(x)
      let n = u.to_int()
      let fx = u - Float::from_int(n)
      let a = (origin + n) & mask
      let b = (a + 1) & mask
      let upper = pattern[j + a] + fx * (pattern[j + b] - pattern[j + a])
      let lower = pattern[k + a] + fx * (pattern[k + b] - pattern[k + a])
      let i = (y * view.width + x) * 3
      let light = 0.299F * data[i] + 0.587F * data[i + 1] + 0.114F * data[i + 2]
      // Silver shows most in the midtones and never in pure white.
      let change = amount *
        (upper + fy * (lower - upper)) *
        (0.25F + 3.0F * light * (1.0F - light)) *
        (if light > 0.9F { (1.0F - light) * 10.0F } else { 1.0F })
      data[i] = unit(data[i] + change)
      data[i + 1] = unit(data[i + 1] + change)
      data[i + 2] = unit(data[i + 2] + change)
    }
  }
}
