// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// LinearRaw already has one full camera RGB triplet per pixel. Evaluate
// only the requested sites instead of allocating three full Double planes.
priv struct LinearSource {
  raw : RawImage
  scales : FixedArray[Double]
  gains : Array[Double]
  maps : Array[GainMap]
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
  let maps = raw.lens.maps.filter(m => {
    (lens || m.required) && !m.gains.all(g => g == 1.0)
  })
  { raw, scales, gains, maps, }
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
  ((value.to_double() - black) * self.scales[c]).clamp(min=0.0, max=1.0) *
  self.gains[c]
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
  for m in self.maps {
    let (rr, gg, bb) = m.apply_rgb(
      x,
      y,
      area.width,
      area.height,
      r,
      g,
      b,
      self.gains,
    )
    r = rr
    g = gg
    b = bb
  }
  (r, g, b)
}
