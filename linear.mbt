// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Evaluate LinearRaw directly at the requested site. Use pixel only
// for three camera planes and channel for all other plane counts.
priv struct LinearSource {
  raw : RawImage
  scales : FixedArray[Double]
  gains : Array[Double]
  ops : Array[Correction]
  planes : Array[FixedArray[Double]]
  cell_levels : Bool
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
    plan.linear.any(op => op is (Deform(_, _) | Trim(_) | Repair(_, _))) {
    for c in 0..<raw.meta.samples_per_pixel {
      planes.push(raw.normalized(plan, c, opacity?))
    }
    []
  } else {
    plan.linear.filter(op => !(op is Multiply(m) && m.gains.all(g => g == 1.0)))
  }
  // Only the interleaved RGB reader below handles a linearization table.
  // In particular, binned Bayer previews still need linearized samples.
  let cell_levels = planes.is_empty() &&
    raw.meta.cell_black() &&
    (
      raw.table.length() == 0 ||
      (raw.meta.samples_per_pixel == 3 && raw.data is U16(_))
    )
  { raw, scales, gains, ops, planes, cell_levels, width: plan.sensor.width, }
}

///|
// A table or polynomial may select individual channels, but must apply
// at every site in those channels for its result to depend only on code.
fn LinearSource::uniform_corrections(self : LinearSource) -> Bool {
  if !self.planes.is_empty() {
    return false
  }
  let area = self.raw.meta.active
  for op in self.ops {
    let a = match op {
      Curve(p) => p.area
      Lookup(a, _) => a
      _ => return false
    }
    if a.top != 0 ||
      a.left != 0 ||
      a.bottom < area.height ||
      a.right < area.width ||
      a.row_pitch != 1 ||
      a.col_pitch != 1 {
      return false
    }
  }
  true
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
  normalize_site(value, black, self.scales[c])
}

///|
fn LinearSource::pixel(self : LinearSource, x : Int32, y : Int32) -> RGB {
  let area = self.raw.meta.active
  let i = ((y + area.y) * self.raw.meta.width + x + area.x) * 3
  let RGB(r, g, b) = if self.cell_levels {
    let black = self.raw.meta.black
    let j = ((y & 1) * 2 + (x & 1)) * 3
    let RGB(r, g, b) = match self.raw.data {
      U16(p) => {
        let table = self.raw.table
        let last = table.length() - 1
        if last < 0 {
          RGB(p[i].to_double(), p[i + 1].to_double(), p[i + 2].to_double())
        } else {
          // As in linear_code, short tables repeat the final entry.
          RGB(
            table[p[i].to_int().min(last)].to_double(),
            table[p[i + 1].to_int().min(last)].to_double(),
            table[p[i + 2].to_int().min(last)].to_double(),
          )
        }
      }
      F32(p) =>
        RGB(p[i].to_double(), p[i + 1].to_double(), p[i + 2].to_double())
      U32(p) =>
        RGB(p[i].to_double(), p[i + 1].to_double(), p[i + 2].to_double())
    }
    RGB(
      normalize_site(r, black[j], self.scales[0]),
      normalize_site(g, black[j + 1], self.scales[1]),
      normalize_site(b, black[j + 2], self.scales[2]),
    )
  } else {
    RGB(
      self.sample(i, x, y, 0),
      self.sample(i, x, y, 1),
      self.sample(i, x, y, 2),
    )
  }
  let RGB(r, g, b) = if !self.ops.is_empty() {
    correct_rgb(self.ops, x, y, area.width, area.height, unity_rgb, r, g, b)
  } else {
    RGB(r, g, b)
  }
  RGB(r * self.gains[0], g * self.gains[1], b * self.gains[2])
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
