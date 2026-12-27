// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Estimate constant variance from the median absolute diagonal detail.
// The four taps have the same Bayer phase. A linear ramp cancels out.
fn estimate(m : @dng.Mosaic) -> Double {
  let detail = []
  for y = 0; y + 3 < m.height; y = y + 4 {
    for x = 0; x + 3 < m.width; x = x + 4 {
      for k in [0, 1, m.width, m.width + 1] {
        let i = y * m.width + x + k
        let j = i + 2 * m.width
        let v = m.values
        detail.push((v[i] - v[i + 2] - v[j] + v[j + 2]).abs())
      }
    }
  }
  detail.sort()
  let sigma = detail[detail.length() / 2] / (2.0 * 0.67448975)
  sigma * sigma
}

///|
// Experimental filter for even-sized Bayer crops. Each 2x2 cell votes with
// all four readings, but only samples with identical phase are averaged.
fn clean(m : @dng.Mosaic, models : Array[@dng.NoiseModel]) -> Unit {
  let w = m.width / 2
  let h = m.height / 2
  let src = m.values
  let taps = [0, 1, m.width, m.width + 1]
  let indices = FixedArray::makei(w * h, i => i / w * 2 * m.width + i % w * 2)
  let floor = if models.is_empty() { estimate(m) } else { 0.0 }
  let variance = FixedArray::makei(src.length(), i => {
    if models.is_empty() {
      floor
    } else {
      let c = m.bayer.channel(i % m.width, i / m.width)
      let p = models[if models.length() == 1 { 0 } else { c }]
      p.scale * src[i] + p.offset
    }
  })
  let total = src.copy()
  let weight = FixedArray::make(w * h, 1.0)
  let distance = FixedArray::make(w * h, 0.0)
  // One direction per pair. Compare patches of nine cells. Independent
  // samples of a flat signal have expected normalized distance one.
  for dy in 0..<=2 {
    for dx in -2..<=2 {
      if dy == 0 && dx <= 0 {
        continue
      }
      let start = (-dx).max(0)
      let end = w - dx.max(0)
      let shift = dy * w + dx
      for y in 0..<(h - dy) {
        for x in start..<end {
          let i = y * w + x
          let mut d = 0.0
          for k in taps {
            let a = indices[i] + k
            let b = indices[i + shift] + k
            let delta = src[a] - src[b]
            d += delta * delta / (variance[a] + variance[b]).max(1.0e-14)
          }
          distance[i] = d * 0.25
        }
      }
      for y in 1..<(h - dy - 1) {
        for x in (start + 1)..<(end - 1) {
          let i = y * w + x
          let mut sum = 0.0
          for r in -1..<=1 {
            let j = i + r * w
            sum += distance[j - 1] + distance[j] + distance[j + 1]
          }
          let d = (sum + 3.0 * distance[i]) / 12.0
          let excess = (d - 1.0).max(0.0)
          let a = 1.0 / (1.0 + 4.0 * excess * excess)
          let j = i + shift
          weight[i] += a
          weight[j] += a
          for k in taps {
            let u = indices[i] + k
            let v = indices[j] + k
            total[u] += a * src[v]
            total[v] += a * src[u]
          }
        }
      }
    }
  }
  for i, at in indices {
    for k in taps {
      src[at + k] = total[at + k] / weight[i]
    }
  }
}
