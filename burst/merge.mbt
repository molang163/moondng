// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Reused for the whole band. A motion decision covers eight sensor pixels
// per axis, smaller than the matching window so an occlusion stays local.
priv struct Tile {
  base : FixedArray[Double]
  values : FixedArray[Double]
  reliability : FixedArray[Double]
  sum : FixedArray[Double]
  weights : FixedArray[Double]
  mut used_long : Bool
}

///|
// Bilinear interpolation on the four separate Bayer lattices. Neighbors
// are two sites apart, even when the camera moved an odd number of pixels.
fn Tile::add(
  self : Tile,
  base : Frame,
  other : Frame,
  motion : Motion,
  x : Int32,
  y : Int32,
  width : Int32,
  height : Int32,
) -> Unit {
  let u = motion.dx * 0.5
  let v = motion.dy * 0.5
  let dx = u.floor().to_int() * 2
  let dy = v.floor().to_int() * 2
  let fx = u - u.floor()
  let fy = v - v.floor()
  let sx = if fx == 0.0 { 0 } else { 2 }
  let sy = if fy == 0.0 { 0 } else { 2 }
  if x + dx < 0 ||
    x + dx + sx + width > other.w ||
    y + dy < 0 ||
    y + dy + sy + height > other.h {
    return
  }
  let pitch = other.pitch
  let start = other.origin + (y + dy) * pitch + x + dx
  let k = (1.0 - 2.0 * fx * (1.0 - fx)) * (1.0 - 2.0 * fy * (1.0 - fy))
  let unit = other.scale / other.gain
  let longer = other.gain > 1.0
  let mut energy = 0.0
  let mut drift = 0.0
  let mut variance = 0.0
  let mut n = 0
  let mut clipped = 0
  // Each caller clips its 8x8 tile to the active area. The five private
  // buffers all have 64 entries. A clipped site also consumes one entry.
  for j in 0..<height {
    let row = start + pitch * j
    let vertical = sy * pitch
    for i in 0..<width {
      let phase = ((j & 1) << 1) | (i & 1)
      let pos = row + i
      let mut peak = 0.0
      let code = if sx + sy == 0 {
        peak = other.above_black(pos, phase)
        peak
      } else {
        // Neighbors lie on the same Bayer lattice. With no row or
        // column deltas all four taps share a single black level.
        let (a, b, c, d) = if other.cell_black is Some(levels) {
          let black = levels[phase]
          let codes = other.codes
          (
            codes[pos].to_double() - black,
            codes[pos + sx].to_double() - black,
            codes[pos + vertical].to_double() - black,
            codes[pos + sx + vertical].to_double() - black,
          )
        } else {
          (
            other.above_black(pos, phase),
            other.above_black(pos + sx, phase),
            other.above_black(pos + vertical, phase),
            other.above_black(pos + sx + vertical, phase),
          )
        }
        if longer {
          peak = a.max(b).max(c).max(d)
        }
        (a + (b - a) * fx) * (1.0 - fy) + (c + (d - c) * fx) * fy
      }
      // A clipped interpolation tap cannot measure scene radiance. It
      // also says nothing about motion in the rest of this patch.
      let mut headroom = 1.0
      if longer {
        let high = peak * other.scale
        if high >= 0.98 {
          self.reliability.unsafe_set(n, 0.0)
          self.values.unsafe_set(n, 0.0)
          clipped += 1
          n += 1
          continue
        }
        headroom = ((0.98 - high) / 0.12).min(1.0)
      }
      let signal = code * unit
      let r = self.base.unsafe_get(n)
      let mean = (signal + r) * 0.5
      let ref_noise = base.noise[phase].variance(mean)
      let alt_noise = other.noise[phase].variance(mean)
      let pair_variance = (ref_noise + k * alt_noise).max(1.0e-12)
      let delta = signal - r
      let diff = delta * delta / pair_variance
      energy += diff
      drift += delta
      variance += pair_variance
      self.values.unsafe_set(n, signal)
      let weight = ((25.0 - diff) / 12.0).clamp(min=0.0, max=1.0)
      let reliability = if longer {
        // Inverse variance in short-frame units. Interpolation smooths
        // fine detail, so don't reward it for reducing noise.
        weight * headroom * ref_noise.max(1.0e-12) / alt_noise.max(1.0e-12)
      } else {
        weight
      }
      self.reliability.unsafe_set(n, reliability)
      n += 1
    }
  }
  // Reject coherent residuals (motion or flicker) as well as excess
  // difference energy. Keep equal weights over the whole noise plateau.
  if n == clipped {
    return
  }
  let chi = energy / (n - clipped).to_double()
  let bias = drift * drift / variance
  let trust = ((3.2 - chi) / 1.5).min((32.0 - bias) / 16.0).min(1.0)
  if trust <= 0.0 {
    return
  }
  // k is the sum of squared interpolation weights. Where equal exposures
  // disagree beyond the expected noise, prefer the better-resolved Bayer
  // samples. Exact lattice matches (k = 1) keep their original weight.
  let trust = if !longer && chi > 1.0 {
    trust / (1.0 + (1.0 - k) * (chi - 1.0))
  } else {
    trust
  }
  // Positive trust means at least one unclipped site has positive weight.
  if other.gain > 1.08 {
    self.used_long = true
  }
  for i in 0..<n {
    let weight = trust * self.reliability.unsafe_get(i)
    let sum = self.sum.unsafe_get(i) + self.values.unsafe_get(i) * weight
    self.sum.unsafe_set(i, sum)
    self.weights.unsafe_set(i, self.weights.unsafe_get(i) + weight)
  }
}

///|
fn Tile::new() -> Tile {
  Tile::{
    base: FixedArray::make(64, 0.0),
    values: FixedArray::make(64, 0.0),
    reliability: FixedArray::make(64, 0.0),
    sum: FixedArray::make(64, 0.0),
    weights: FixedArray::make(64, 0.0),
    used_long: false,
  }
}

///|
fn Tile::merge(
  self : Tile,
  plan : Plan,
  tx : Int32,
  ty : Int32,
  tw : Int32,
  th : Int32,
) -> Unit {
  let base = plan.frames[plan.reference]
  let w = base.pitch
  let mut n = 0
  for j in 0..<th {
    let row = base.origin + (ty + j) * w + tx
    for i in 0..<tw {
      let value = base.signal(row + i, (j & 1) * 2 + (i & 1))
      self.base[n] = value
      self.sum[n] = value
      self.weights[n] = 1.0
      n += 1
    }
  }
  for index, f in plan.frames {
    let a = plan.alignments[index]
    if index != plan.reference && a.usable {
      self.add(base, f, a.at(tx, ty), tx, ty, tw, th)
    }
  }
}

///|
// Preserve the reference's linearized optical margins at the new code scale.
fn Frame::copy_margins(
  base : Frame,
  dst : @dng.Samples,
  y : Int32,
  height : Int32,
) -> Unit {
  let w = base.pitch
  let area = base.raw.meta.active
  let src = base.codes
  if w != base.w || base.h != base.raw.meta.height {
    let factor = 65535.0 / base.raw.meta.white
    for j in y..<(y + height) {
      for i in 0..<w {
        if j >= area.y &&
          j < area.y + area.height &&
          i >= area.x &&
          i < area.x + area.width {
          continue
        }
        let value = src[j * w + i].to_double() * factor
        dst[(j - y) * w + i] = (value + 0.5).min(65535.0).to_int().to_uint16()
      }
    }
  }
}

///|
/// Compute any subset of the planned rows. Adjacent bands may split an
/// 8x8 patch: evaluate the original full patch, then emit only the requested
/// rows. There is no order-dependent overlap or shared mutable accumulator.
pub fn Plan::rows(
  self : Plan,
  y~ : Int32,
  height~ : Int32,
) -> @dng.Samples raise @dng.DngError {
  guard y >= self.y && height > 0 && y <= self.y + self.height - height else {
    raise @dng.InvalidOption("rows outside the planned burst range")
  }
  let base = self.frames[self.reference]
  let w = base.pitch
  let dst = samples(w * height)
  let src = base.raw.samples
  if self.aligned == 1 {
    for i in 0..<dst.length() {
      dst[i] = src[y * w + i]
    }
    return dst
  }
  let black = base.pedestal()
  let scale = 65535.0 - black
  let area = base.raw.meta.active
  base.copy_margins(dst, y, height)
  let tile = Tile::new()
  let top = (y - area.y).max(0)
  let end = (y + height - area.y).min(base.h)
  for ty = top / 8 * 8; ty < end; ty = ty + 8 {
    let th = (base.h - ty).min(8)
    for tx = 0; tx < base.w; tx = tx + 8 {
      let tw = (base.w - tx).min(8)
      tile.merge(self, tx, ty, tw, th)
      for j in (top - ty).max(0)..<(end - ty).min(th) {
        let row = base.origin + (ty + j - y) * w + tx
        for i in 0..<tw {
          let p = j * tw + i
          let v = black + scale * (tile.sum[p] / tile.weights[p])
          dst[row + i] = (v + 0.5)
            .clamp(min=0.0, max=65535.0)
            .to_int()
            .to_uint16()
        }
      }
    }
  }
  dst
}

///|
/// Merge one to fifteen equal-exposure Bayer photos. The result goes
/// directly to RawImage::develop or scene. One frame is an identity.
pub fn merge(
  images : Array[@dng.RawImage],
  reference? : Int32,
) -> @dng.RawImage raise @dng.DngError {
  let plan = prepare(images, reference?)
  if plan.aligned == 1 {
    return images[plan.reference]
  }
  plan.finish(plan.rows(y=0, height=plan.height))
}
