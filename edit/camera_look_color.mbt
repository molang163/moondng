// SPDX-License-Identifier: Apache-2.0

///|
/// Keep the selection fixed on the camera preview. A color must not escape
/// the check by moving to a neighbouring band or becoming gray.
priv struct LookSwatch {
  pos : Int32
  band : Int32
  lab : LookLab
  ok : LookPatch
}

///|
priv struct LookHues {
  samples : Array[LookSwatch]
  counts : FixedArray[Int32]
}

///|
let look_decode : ToneTable = ToneTable::new(srgb_decode)

///|
fn look_rgb(data : FixedArray[Float], i : Int32) -> (Double, Double, Double) {
  (
    look_decode.at(data[i]).to_double(),
    look_decode.at(data[i + 1]).to_double(),
    look_decode.at(data[i + 2]).to_double(),
  )
}

///|
/// The mixer operates in OKLab. Keep full precision around the hue and
/// chroma thresholds used to select the samples.
fn look_ok(r : Double, g : Double, b : Double) -> LookPatch {
  let l = @math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
  let m = @math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
  let s = @math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
  {
    l: 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    a: 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
    b: 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s,
  }
}

///|
fn LookPatch::bands(self : LookPatch) -> (Int32, Double) {
  let angle = @math.atan2(self.b, self.a) * 180.0 / @math.PI
  band_weights(if angle < 0.0 { angle + 360.0 } else { angle })
}

///|
/// Match the preview to the validation raster, including the orientation
/// found on the coarse grid. A small vivid object can fill less than one
/// patch there, so check its individual pixels here.
fn LookHues::new(preview : Raster, mode : Int32, base : Raster) -> LookHues {
  let (w, h) = (base.width, base.height)
  let (across, down) = if mode < 4 { (w, h) } else { (h, w) }
  let sx = preview.width.to_double() / across.to_double()
  let sy = preview.height.to_double() / down.to_double()
  let level : Level = {
    width: preview.width + preview.margin * 2,
    height: preview.height + preview.margin * 2,
    data: preview.data,
  }
  let counts = FixedArray::make(8, 0)
  let samples = []
  let rgb = FixedArray::make(3, 0.0F)
  for p in 0..<(w * h) {
    let q = look_index(p, w, h, mode)
    let x = (q % across).to_double() * sx + preview.margin.to_double()
    let y = (q / across).to_double() * sy + preview.margin.to_double()
    rgb.fill(0.0F)
    if sx > 1.25 || sy > 1.25 {
      for j in 0..<2 {
        for i in 0..<2 {
          level.bilinear(
            x + (0.25 + 0.5 * i.to_double()) * sx,
            y + (0.25 + 0.5 * j.to_double()) * sy,
            0.25F,
            rgb,
            0,
          )
        }
      }
    } else {
      level.bilinear(x + 0.5 * sx, y + 0.5 * sy, 1.0F, rgb, 0)
    }
    let (r, g, b) = look_rgb(rgb, 0)
    let ok = look_ok(r, g, b)
    if ok.a * ok.a + ok.b * ok.b < 0.04 * 0.04 {
      continue
    }
    let (i, t) = ok.bands()
    let band = if t < 0.5 { i } else { (i + 1) % 8 }
    counts[band] += 1
    samples.push(LookSwatch::{
      pos: base.index(p % w, p / w),
      band,
      lab: LookLab::linear(r, g, b),
      ok,
    })
  }
  for i, count in counts {
    if count * 1000 < 3 * w * h {
      counts[i] = 0
    }
  }
  { samples, counts, }
}

///|
fn LookHues::errors(self : LookHues, image : Raster) -> FixedArray[Double] {
  let errors = FixedArray::make(8, 0.0)
  for sample in self.samples {
    if self.counts[sample.band] > 0 {
      let (r, g, b) = look_rgb(image.data, sample.pos)
      errors[sample.band] += sample.lab.difference(LookLab::linear(r, g, b))
    }
  }
  for i, count in self.counts {
    errors[i] /= count.max(1).to_double()
  }
  errors
}

///|
priv enum LookScore {
  Improved(Double)
  SmallBand(Int32)
  Rejected
}

///|
/// Every supported band must improve, even one much smaller than the sky.
/// Require some headroom for the change of sampling at export resolution.
fn LookHues::score(
  self : LookHues,
  before : FixedArray[Double],
  image : Raster,
) -> LookScore {
  let errors = self.errors(image)
  let mut failed = None
  let mut total = 0.0
  let mut n = 0
  for i, count in self.counts {
    if count > 0 {
      let margin = if count < 300 { 0.18 } else { 0.08 }
      if !(errors[i] <= before[i] - margin.min(before[i] * 0.1)) {
        // Red, orange and yellow may contain skin, even in a tiny area.
        if i < 3 ||
          count * 100 >= image.width * image.height ||
          failed is Some(_) {
          return Rejected
        }
        failed = Some(i)
      }
      total += errors[i]
      n += 1
    }
  }
  match failed {
    Some(i) => SmallBand(i)
    None => Improved(total / n.max(1).to_double())
  }
}

///|
/// Only the final mixer-only fit can be retried. Adjacent sliders overlap,
/// so check the entire image again even when a slider is set to zero.
fn LookHues::retry_mixer(
  self : LookHues,
  before : FixedArray[Double],
  mixed : Edits,
  i : Int32,
  proof : (Edits) -> Raster,
  passes_holdout : (Edits) -> Bool,
) -> Edits? {
  guard passes_holdout(mixed) else { return None }
  let band = mixed.mixer[i]
  for factor in [0.5, 0.25, 0.0] {
    let mixer = mixed.mixer.copy()
    mixer[i] = {
      hue: (band.hue * factor).round(),
      saturation: (band.saturation * factor).round(),
      luminance: (band.luminance * factor).round(),
    }
    let candidate = { ..mixed, mixer, }
    if self.score(before, proof(candidate)) is Improved(_) &&
      passes_holdout(candidate) {
      return Some(candidate)
    }
  }
  None
}

///|
/// Each hue has just two neighbours. Solve three eight-variable systems
/// for rotation, chroma and lightness. The slopes below are for a 20-point
/// slider move in ColorPlan. Downweight mismatches at edges and avoid
/// large corrections to colors with very few reliable samples.
fn LookHues::mix(self : LookHues, image : Raster, base : Edits) -> Edits {
  let a = FixedArray::makei(3, _ => {
    FixedArray::makei(8, _ => FixedArray::make(8, 0.0))
  })
  let b = FixedArray::makei(3, _ => FixedArray::make(8, 0.0))
  for sample in self.samples {
    if self.counts[sample.band] == 0 {
      continue
    }
    let (r, g, blue) = look_rgb(image.data, sample.pos)
    let src = look_ok(r, g, blue)
    let c = (src.a * src.a + src.b * src.b).sqrt()
    guard c > 0.015 else { continue }
    let (i, t) = src.bands()
    let j = (i + 1) % 8
    let goal = sample.ok
    let d = goal.minus(src)
    let weight = 1.0 / (1.0 + d.dot(d) / 0.0036)
    fn add(k : Int32, slope : Double, delta : Double) -> Unit {
      let u = slope * (1.0 - t)
      let v = slope * t
      a[k][i][i] += weight * u * u
      a[k][j][j] += weight * v * v
      a[k][i][j] += weight * u * v
      a[k][j][i] += weight * u * v
      b[k][i] += weight * u * delta
      b[k][j] += weight * v * delta
    }
    add(0, c * @math.PI / 30.0, (src.a * goal.b - src.b * goal.a) / c)
    add(1, 0.2 * c, (goal.a * goal.a + goal.b * goal.b).sqrt() - c)
    add(
      2,
      0.07 * src.l * ramp(c / (1.0 + base.saturation / 100.0), 0.0, 0.08),
      d.l,
    )
  }
  for k in 0..<3 {
    for i in 0..<8 {
      a[k][i][i] += 0.003
    }
    ignore(look_solve(a[k], b[k]))
  }
  fn slider(x : Double, limit : Double) -> Double {
    let v = (20.0 * x).round().clamp(min=-limit, max=limit)
    if v.abs() < 3.0 {
      0.0
    } else {
      v
    }
  }
  let mixer = Array::makei(8, i => Band::{
    hue: slider(b[0][i], 60.0),
    saturation: slider(b[1][i], 70.0),
    luminance: slider(b[2][i], 30.0),
  })
  { ..base, mixer, }
}
