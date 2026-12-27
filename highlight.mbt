// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Estimate G/R and G/B from a sparse grid of unclipped, approximately
// neutral samples. Use the shot white to select the samples even when
// editing white balance. The two ratios are only for green estimation.
fn Mosaic::green_ratios(
  self : Mosaic,
  gains : Array[Double],
  shot : Array[Double],
) -> (Double, Double) {
  let green_scale = gains[1] / shot[1]
  let rr = shot[0] / gains[0] * green_scale
  let bb = shot[2] / gains[2] * green_scale
  let mut sr = 0.0
  let mut sg = 0.0
  let mut sb = 0.0
  let start = if self.bayer.channel(1, 1) == 1 { 1 } else { 2 }
  for y = 1; y < self.height - 1; y = y + 16 {
    for x = start; x < self.width - 1; x = x + 16 {
      let RGB(r, g, b) = self.interpolate(x, y)
      if g > 0.10 * gains[1] &&
        g < 0.95 * gains[1] &&
        r < 0.95 * gains[0] &&
        b < 0.95 * gains[2] &&
        (r * rr).min(b * bb) > g * 0.75 &&
        (r * rr).max(b * bb) * 0.75 < g {
        sr += r
        sg += g
        sb += b
      }
    }
  }
  if sg > 0.0 {
    (sg / sr, sg / sb)
  } else {
    (rr, bb)
  }
}

///|
// Never treat a highlight created by white balance or a gain map as
// sensor clipping. Only use adjacent measured red/blue values, so a
// recovered green never influences the next estimate.
fn RawImage::recover_green(
  self : RawImage,
  plane : Mosaic,
  gains : Array[Double],
  shot : Array[Double],
  plan~ : OpcodePlan = self.lens.full,
  sample~ : Int32 = 0,
  opacity? : Opacity,
) -> Bool {
  let mut changed = false
  let p = plane.values
  let w = plane.width
  let meta = self.meta
  let (rr, bb) = plane.green_ratios(gains, shot)
  fn clipped(x : Int32, y : Int32) -> Bool {
    let (sx, sy) = WarpPoint::{ u: x.to_double(), v: y.to_double(), }.stored_site(
      meta, plan, sample,
    )
    if opacity is Some(a) && a.plane.data[sy * meta.width + sx] == 0.0 {
      return true
    }
    self.linear_code(
      self.data[(sy * meta.width + sx) * meta.samples_per_pixel + sample],
    ) >=
    meta.white_levels[sample]
  }
  for y in 1..<(plane.height - 1) {
    let start = if plane.bayer.channel(1, y) == 1 { 1 } else { 2 }
    let dr = if plane.bayer.channel(start - 1, y) == 0 { 1 } else { w }
    let db = if dr == 1 { w } else { 1 }
    for x = start; x < w - 1; x = x + 2 {
      let i = y * w + x
      if p[i] < gains[1] * (1.0 - 1.0e-12) {
        continue
      }
      if !clipped(x, y) ||
        clipped(x - 1, y) ||
        clipped(x + 1, y) ||
        clipped(x, y - 1) ||
        clipped(x, y + 1) ||
        p[i - dr].max(p[i + dr]) >= gains[0] * (1.0 - 1.0e-12) ||
        p[i - db].max(p[i + db]) >= gains[2] * (1.0 - 1.0e-12) {
        continue
      }
      let r1 = p[i - dr] * rr
      let r2 = p[i + dr] * rr
      let b1 = p[i - db] * bb
      let b2 = p[i + db] * bb
      let target = (r1 + r2 + b1 + b2) * 0.25
      if target > gains[1] {
        // Fade out for chromatic highlights and across strong edges.
        let lo = r1.min(r2).min(b1).min(b2)
        let hi = r1.max(r2).max(b1).max(b2)
        let weight = (10.0 * lo / hi - 8.0).clamp(min=0.0, max=1.0)
        if weight > 0.0 {
          p[i] += (target - gains[1]) * weight
          changed = true
        }
      }
    }
  }
  changed
}

///|
// A required RGB opcode must clip its result, including corrected G.
// Preserve the estimate separately from those instructions. Only a
// recovered green photosite can exceed the green gain here. Use
// positive interpolation weights to avoid treating ringing as recovery.
fn Mosaic::highlight_green(
  self : Mosaic,
  x : Int32,
  y : Int32,
  ops : Array[Correction],
  green : Int32,
) -> Double {
  let { u, v, } = WarpPoint::{ u: x.to_double(), v: y.to_double(), }.backwards(
    ops, green,
  )
  let sx = u.clamp(min=0.0, max=(self.width - 1).to_double())
  let sy = v.clamp(min=0.0, max=(self.height - 1).to_double())
  let i = sx.to_int()
  let j = sy.to_int()
  let fx = sx - i.to_double()
  let fy = sy - j.to_double()
  fn row(k : Int32) -> Double {
    let a = self.interpolate(i, k).1
    let b = self.interpolate((i + 1).min(self.width - 1), k).1
    a + fx * (b - a)
  }
  let top = row(j)
  top + fy * (row((j + 1).min(self.height - 1)) - top)
}
