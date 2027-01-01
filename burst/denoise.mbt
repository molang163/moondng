// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Denoise a single 8–16 bit Bayer negative before demosaicing. Each
/// 2×2 cell shares one patch weight, but the four Bayer phases never mix.
/// Strength blends the filtered sample into the original, from 0 to 1.
/// Zero is an identity. The output otherwise uses a 16-bit linear mosaic
/// with a black pedestal and no global NoiseProfile.
pub fn denoise(
  image : @dng.RawImage,
  strength~ : Double = 1.0,
) -> @dng.RawImage raise @dng.DngError {
  guard strength >= 0.0 && strength <= 1.0 else {
    raise @dng.InvalidOption("denoise strength must be in [0, 1]")
  }
  if strength == 0.0 {
    return image
  }
  require_linear_codes(image.meta)
  filter_frame(Frame::new(image), strength, 64)
}

///|
// Cell rows have a halo of two search cells plus one patch cell. Only
// the center is emitted. Band boundaries are invisible to the filter.
fn filter_frame(
  base : Frame,
  strength : Double,
  rows : Int32,
) -> @dng.RawImage raise @dng.DngError {
  let w = base.w / 2
  let h = base.h / 2
  let count = w * h.min(rows + 6)
  let src = FixedArray::make(4 * count, 0.0)
  let variance = FixedArray::make(4 * count, 0.0)
  let total = FixedArray::make(4 * count, 0.0)
  let weight = FixedArray::make(count, 0.0)
  let distance = FixedArray::make(count, 0.0)
  let m = base.raw.meta
  let dst = samples(m.width * m.height)
  base.copy_margins(dst, 0, m.height)
  let black = base.pedestal()
  let scale = 65535.0 - black
  fn encode(signal : Double) -> UInt16 {
    (black + scale * signal + 0.5)
    .clamp(min=0.0, max=65535.0)
    .to_int()
    .to_uint16()
  }
  let taps = [0, 1, base.pitch, base.pitch + 1]
  for top = 0; top < h; top = top + rows {
    let begin = (top - 3).max(0)
    let end = (top + rows).min(h)
    let height = (end + 3).min(h) - begin
    for y in 0..<height {
      let row = base.origin + (begin + y) * 2 * base.pitch
      for x in 0..<w {
        let i = y * w + x
        weight[i] = 1.0
        for k in 0..<4 {
          let signal = base.signal(row + x * 2 + taps[k], k)
          src[i * 4 + k] = signal
          total[i * 4 + k] = signal
          variance[i * 4 + k] = base.noise[k].variance(signal)
        }
      }
    }
    // Process each pair once and update both cells symmetrically.
    // Both x and x+dx are in [0,w), y and y+dy in [0,height).
    // Thus i and i+shift are below count, and all four taps are below
    // 4*count. The second loop shrinks each side by one for the 3x3 patch.
    for dy in 0..<=2 {
      for dx in -2..<=2 {
        if dy == 0 && dx <= 0 {
          continue
        }
        let left = (-dx).max(0)
        let right = w - dx.max(0)
        let shift = dy * w + dx
        for y in 0..<(height - dy) {
          for x in left..<right {
            let i = y * w + x
            let mut d = 0.0
            for k in 0..<4 {
              let a = i * 4 + k
              let b = a + shift * 4
              let delta = src.unsafe_get(a) - src.unsafe_get(b)
              let noise = variance.unsafe_get(a) + variance.unsafe_get(b)
              d += delta * delta / noise.max(1.0e-14)
            }
            distance.unsafe_set(i, d * 0.25)
          }
        }
        for y in 1..<(height - dy - 1) {
          for x in (left + 1)..<(right - 1) {
            let i = y * w + x
            let mut sum = 0.0
            for r in -1..<=1 {
              let j = i + r * w
              sum += distance.unsafe_get(j - 1) +
                distance.unsafe_get(j) +
                distance.unsafe_get(j + 1)
            }
            // Flat noisy patches have expected distance one. Give the
            // center extra say to avoid averaging across fine edges.
            let d = (sum + 3.0 * distance.unsafe_get(i)) / 12.0
            let excess = (d - 1.0).max(0.0)
            let a = 1.0 / (1.0 + 4.0 * excess * excess)
            let j = i + shift
            weight.unsafe_set(i, weight.unsafe_get(i) + a)
            weight.unsafe_set(j, weight.unsafe_get(j) + a)
            for k in 0..<4 {
              let u = i * 4 + k
              let v = j * 4 + k
              total.unsafe_set(u, total.unsafe_get(u) + a * src.unsafe_get(v))
              total.unsafe_set(v, total.unsafe_get(v) + a * src.unsafe_get(u))
            }
          }
        }
      }
    }
    for y in top..<end {
      let row = base.origin + y * 2 * base.pitch
      for x in 0..<w {
        let i = (y - begin) * w + x
        for k in 0..<4 {
          let p = i * 4 + k
          let v = src[p]
          dst[row + x * 2 + taps[k]] = encode(
            v + strength * (total[p] / weight[i] - v),
          )
        }
      }
    }
  }
  // An odd final row or column doesn't have a complete Bayer cell.
  for y in 0..<base.h {
    let start = if y >= 2 * h { 0 } else { 2 * w }
    for x in start..<base.w {
      let i = base.origin + y * base.pitch + x
      dst[i] = encode(base.signal(i, (y & 1) * 2 + (x & 1)))
    }
  }
  base.raw.with_mosaic(U16(dst), black=[black], white=65535.0)
}

///|
/// Decode, filter, and save an editable single-frame DNG. Zero strength
/// returns the original file unchanged, including any embedded previews.
pub fn denoise_dng(
  source : Bytes,
  strength~ : Double = 1.0,
) -> Bytes raise @dng.DngError {
  let raw = denoise(@dng.decode(source), strength~)
  if strength == 0.0 {
    source
  } else {
    @write.replace(
      source,
      raw.data,
      black=raw.meta.black,
      white=raw.meta.white_levels,
    )
  }
}
