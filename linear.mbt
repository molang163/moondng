// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// LinearRaw already has one full camera RGB triplet per pixel. Evaluate
// only the requested sites instead of allocating three full Double planes.
priv struct LinearSource {
  raw : RawImage
  scales : FixedArray[Double]
  gains : Array[Double]
  ops : Array[LinearCorrection]
}

///|
fn LinearSource::new(
  raw : RawImage,
  gains : Array[Double],
  lens : Bool,
) -> LinearSource {
  let black = raw.meta.black
  let scales = FixedArray::makei(3, c => {
    let peak = black[c].max(black[3 + c]).max(black[6 + c]).max(black[9 + c])
    1.0 / (raw.meta.white_levels[c] - peak)
  })
  let ops = raw.lens.linear.filter(op => {
    (lens || op.required()) && !(op is Spatial(m) && m.gains.all(g => g == 1.0))
  })
  { raw, scales, gains, ops, }
}

///|
fn LinearSource::sample(
  self : LinearSource,
  i : Int32,
  site : Int32,
  c : Int32,
) -> Double {
  let code = self.raw.samples[i + c]
  let table = self.raw.table
  let value = if table.length() == 0 {
    code
  } else {
    table[code.to_int().min(table.length() - 1)]
  }
  let black = self.raw.meta.black[site + c]
  ((value.to_double() - black) * self.scales[c]).clamp(min=0.0, max=1.0)
}

///|
fn LinearSource::pixel(
  self : LinearSource,
  x : Int32,
  y : Int32,
) -> (Double, Double, Double) {
  let area = self.raw.meta.active
  let i = ((y + area.y) * self.raw.meta.width + x + area.x) * 3
  let site = ((y & 1) * 2 + (x & 1)) * 3
  let mut r = self.sample(i, site, 0)
  let mut g = self.sample(i, site, 1)
  let mut b = self.sample(i, site, 2)
  // A polynomial is nonlinear. Keep every list-2 operation before WB,
  // in source order, with each intermediate clipped to the unit interval.
  for op in self.ops {
    match op {
      Spatial(m) => {
        let (rr, gg, bb) = m.apply_rgb(
          x,
          y,
          area.width,
          area.height,
          r,
          g,
          b,
          unity_rgb,
        )
        r = rr
        g = gg
        b = bb
      }
      Curve(p) => {
        let a = p.area
        if a.contains(x, y) {
          let end = a.plane + a.planes
          if a.plane == 0 {
            r = p.eval(r)
          }
          if a.plane <= 1 && end > 1 {
            g = p.eval(g)
          }
          if end > 2 {
            b = p.eval(b)
          }
        }
      }
    }
  }
  (r * self.gains[0], g * self.gains[1], b * self.gains[2])
}

///|
let unity_rgb : Array[Double] = [1.0, 1.0, 1.0]
