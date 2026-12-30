// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// ISO/IEC 18181-1 K.5. Each group has eight parallel lanes. Frame
// number and group origin seed two independent SplitMix64 sequences.
fn grain_mix(seed : UInt64) -> UInt64 {
  let a = (seed ^ (seed >> 30)) * 0xbf58476d1ce4e5b9UL
  let b = (a ^ (a >> 27)) * 0x94d049bb133111ebUL
  b ^ (b >> 31)
}

///|
fn grain_seed(n : UInt64) -> FixedArray[UInt64] {
  let state = FixedArray::make(8, 0UL)
  state[0] = grain_mix(n + 0x9e3779b97f4a7c15UL)
  for i in 1..<8 {
    state[i] = grain_mix(state[i - 1])
  }
  state
}

///|
// Each row uses a whole number of batches. Discard the end of the
// last batch, but advance even the lanes which did not supply pixels.
fn Planes::grain_group(
  self : Planes,
  x : Int32,
  y : Int32,
  bottom : Int32,
  seed : UInt64,
) -> Unit {
  let a = grain_seed(seed)
  let b = grain_seed((x.to_uint64() << 32) + y.to_uint64())
  let end = (x + 256).min(self.w)
  for plane in self.data {
    for row in y..<bottom {
      let offset = row % self.h * self.w
      for col = x; col < end; col = col + 16 {
        for k in 0..<8 {
          let i = col + 2 * k
          let p = a[k]
          let q = b[k]
          let u = p ^ (p << 23)
          let pair = p + q
          a[k] = q
          b[k] = u ^ (u >> 18) ^ q ^ (q >> 5)
          if i < end {
            plane[offset + i] = Float::from_int((pair.to_int() >> 9) & 0x7fffff) /
              8388608.0F +
              1.0F
          }
          if i + 1 < end {
            plane[offset + i + 1] = Float::from_int((pair >> 41).to_int()) /
              8388608.0F +
              1.0F
          }
        }
      }
    }
  }
}

///|
fn grain_strength(table : FixedArray[Float], input : Float) -> Float {
  if !(input > 0.0F) {
    return table[0]
  }
  let t = (3.0F * input).min(7.0F)
  let i = t.to_int().min(6)
  table[i] + (t - Float::from_int(i)) * (table[i + 1] - table[i])
}

///|
// The 5x5 high-pass stencil crosses group boundaries. Keep only a
// horizontal band of groups and four more rows for its two borders.
fn Planes::add_grain(
  self : Planes,
  grain : FixedArray[Float],
  base_x : Float,
  base_b : Float,
  seed : UInt64,
) -> Unit {
  let ring = Planes::new(self.w, self.h.min(260))
  if self.gray() {
    self.add_chroma()
  }
  let a = self.data[0]
  let b = self.data[1]
  let c = self.data[2]
  let delta = FixedArray::make(3, 0.0F)
  let mut row = 0
  for top = 0; top < self.h; top = top + 256 {
    let bottom = (top + 256).min(self.h)
    for x = 0; x < self.w; x = x + 256 {
      ring.grain_group(x, top, bottom, seed)
    }
    let ready = if bottom == self.h { bottom } else { bottom - 2 }
    while row < ready {
      let a2 = mirrored(row - 2, self.h) % ring.h * self.w
      let a1 = mirrored(row - 1, self.h) % ring.h * self.w
      let b2 = mirrored(row + 2, self.h) % ring.h * self.w
      let b1 = mirrored(row + 1, self.h) % ring.h * self.w
      let mid = row % ring.h * self.w
      for x in 0..<self.w {
        for k, plane in ring.data {
          // All 24 neighbours carry the same weight. Accumulate the
          // four outer rows column by column, then the middle row.
          // Keep the random values in [1, 2) up to this high-pass:
          // translating them first loses precision near the sRGB toe.
          let mut sum = 0.0F
          for j in -2..<=2 {
            let col = mirrored(x + j, self.w)
            sum += plane[a2 + col]
            sum += plane[a1 + col]
            sum += plane[b1 + col]
            sum += plane[b2 + col]
          }
          sum += plane[mid + mirrored(x - 2, self.w)]
          sum += plane[mid + mirrored(x - 1, self.w)]
          sum += plane[mid + mirrored(x + 1, self.w)]
          sum += plane[mid + mirrored(x + 2, self.w)]
          delta[k] = mul_add(sum, 0.16F, -3.84F * plane[mid + x]) *
            (0.22F / 128.0F)
        }
        let i = row * self.w + x
        let shared = 127.0F * delta[2]
        let strength = grain_strength(grain, a[i] + b[i])
        let red = shared + delta[0]
        let g = grain_strength(grain, a[i] - b[i]) * (shared + delta[1])
        let dy = mul_add(strength, red, g)
        let dx = mul_add(strength, red, -g)
        a[i] += dy
        b[i] += mul_add(base_x, dy, dx)
        c[i] += base_b * dy
      }
      row += 1
    }
  }
}
