// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Evaluate LinearRaw directly at the requested site. A monochrome camera
// stores one sample. Replicate its corrected value only at the RGB boundary.
priv struct LinearSource {
  raw : RawImage
  scales : FixedArray[Double]
  gains : Array[Double]
  ops : Array[Correction]
  planes : Array[FixedArray[Double]]
  width : Int32
}

///|
fn LinearSource::new(
  raw : RawImage,
  gains : Array[Double],
  lens : Bool,
  opacity? : Opacity,
) -> LinearSource raise DngError {
  let scales = FixedArray::makei(raw.meta.samples_per_pixel, c => {
    1.0 / (raw.meta.white_levels[c] - raw.meta.black_max[c])
  })
  let plan = raw.lens.select(lens, sensor=true)
  let planes = []
  // Keep the direct path for LinearRaw files with only point corrections.
  // Repeated geometries require neighborhoods from the preceding operation.
  let ops = if !plan.stored.is_empty() ||
    plan.linear.any(op => op is (Deform(_, _) | Trim(_))) {
    for c in 0..<raw.meta.samples_per_pixel {
      planes.push(raw.normalized(plan, c, opacity?))
    }
    []
  } else {
    plan.linear.filter(op => !(op is Multiply(m) && m.gains.all(g => g == 1.0)))
  }
  { raw, scales, gains, ops, planes, width: plan.sensor.width, }
}

///|
fn LinearSource::sample(
  self : LinearSource,
  i : Int32,
  x : Int32,
  y : Int32,
  c : Int32,
) -> Double {
  if !self.planes.is_empty() {
    return self.planes[c][y * self.width + x]
  }
  let value = self.raw.linear_code(self.raw.data[i + c])
  let black = self.raw.meta.black_level(x, y, c)
  ((value - black) * self.scales[c]).clamp(min=0.0, max=1.0)
}

///|
fn LinearSource::pixel(
  self : LinearSource,
  x : Int32,
  y : Int32,
) -> (Double, Double, Double) {
  let area = self.raw.meta.active
  let planes = self.raw.meta.samples_per_pixel
  let i = ((y + area.y) * self.raw.meta.width + x + area.x) * planes
  let mut r = self.sample(i, x, y, 0)
  let mut g = if planes == 1 { r } else { self.sample(i, x, y, 1) }
  let mut b = if planes == 1 { r } else { self.sample(i, x, y, 2) }
  if !self.ops.is_empty() {
    let (rr, gg, bb) = correct_rgb(
      self.ops,
      x,
      y,
      area.width,
      area.height,
      unity_rgb,
      r,
      g,
      b,
    )
    r = rr
    g = gg
    b = bb
  }
  if planes == 1 {
    (r, r, r)
  } else {
    (r * self.gains[0], g * self.gains[1], b * self.gains[2])
  }
}

///|
let unity_rgb : Array[Double] = [1.0, 1.0, 1.0]

///|
fn LinearSource::channel(
  self : LinearSource,
  x : Int32,
  y : Int32,
  c : Int32,
) -> Double {
  let meta = self.raw.meta
  let a = meta.active
  let i = ((y + a.y) * meta.width + x + a.x) * meta.samples_per_pixel
  let v = self.sample(i, x, y, c)
  correct_channel(self.ops, x, y, a.width, a.height, c, 1.0, v) * self.gains[c]
}
