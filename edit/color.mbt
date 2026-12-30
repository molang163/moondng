// SPDX-License-Identifier: Apache-2.0

///|
/// Color edits in OKLab (Ottosson 2020), where equal steps look equal and
/// a hue keeps its name while it gets lighter or more saturated.
priv struct ColorPlan {
  local_only : Bool
  /// Four values per hue step: cosine and sine of the shift, saturation
  /// factor, lightness factor minus one.
  hues : FixedArray[Float]
  mixer : Bool
  saturation : Float
  vibrance : Float
  monochrome : Bool
  /// Three values per lightness step: offsets of a, b and the lightness
  /// factor minus one.
  grading : FixedArray[Float]
  graded : Bool
}

///|
const HUE_STEPS : Int32 = 256

///|
const LIGHT_STEPS : Int32 = 128

///|
/// Hue angles in degrees of red, orange, yellow, green, aqua, blue, purple
/// and magenta as people name them on sRGB displays.
let band_centers : Array[Double] = [
  25.0, 58.0, 100.0, 142.0, 195.0, 255.0, 300.0, 345.0,
]

///|
/// Lower band and the weight assigned to the next band, wrapping at red.
fn band_weights(degrees : Double) -> (Int32, Double) {
  let mut i = 7
  while i > 0 && band_centers[i] > degrees {
    i -= 1
  }
  let degrees = if degrees < band_centers[0] {
    i = 7
    degrees + 360.0
  } else {
    degrees
  }
  let next = if i == 7 { band_centers[0] + 360.0 } else { band_centers[i + 1] }
  (i, ramp(degrees, band_centers[i], next))
}

///|
/// Weighted average of the two bands next to a hue. The weights change
/// smoothly and always add up to one.
fn band_mix(
  mixer : Array[Band],
  degrees : Double,
  f : (Band) -> Double,
) -> Double {
  let (i, t) = band_weights(degrees)
  f(mixer[i]) * (1.0 - t) + f(mixer[(i + 1) % 8]) * t
}

///|
fn Tint::active(self : Tint) -> Bool {
  self.strength != 0.0 || self.luminance != 0.0
}

///|
fn Edits::color_plan(
  self : Edits,
  local_saturation~ : Bool = false,
) -> ColorPlan? {
  let mixer = self.mixer
    .iter()
    .any(b => b.hue != 0.0 || b.saturation != 0.0 || b.luminance != 0.0)
  let graded = self.shadow_tint.active() ||
    self.midtone_tint.active() ||
    self.highlight_tint.active()
  let global = mixer ||
    graded ||
    self.saturation != 0.0 ||
    self.vibrance != 0.0 ||
    self.monochrome
  guard global || local_saturation else { return None }
  let hue_count = if mixer { HUE_STEPS + 1 } else { 0 }
  let hues = FixedArray::make(hue_count * 4, 0.0F)
  for i in 0..<hue_count {
    let degrees = (i % HUE_STEPS).to_double() * 360.0 / HUE_STEPS.to_double()
    // A full-scale hue adjustment rotates the selected band by 30 degrees.
    let shift = band_mix(self.mixer, degrees, b => b.hue) *
      0.30 *
      @math.PI /
      180.0
    hues[i * 4] = Float::from_double(@math.cos(shift))
    hues[i * 4 + 1] = Float::from_double(@math.sin(shift))
    hues[i * 4 + 2] = Float::from_double(
      1.0 + band_mix(self.mixer, degrees, b => b.saturation) / 100.0,
    )
    hues[i * 4 + 3] = Float::from_double(
      band_mix(self.mixer, degrees, b => b.luminance) * 0.0035,
    )
  }
  let light_count = if graded { LIGHT_STEPS + 2 } else { 0 }
  let grading = FixedArray::make(light_count * 3, 0.0F)
  for i in 0..<light_count {
    let l = (i.to_double() / LIGHT_STEPS.to_double()).min(1.0)
    let dark = 1.0 - ramp(l, 0.25, 0.6)
    let bright = ramp(l, 0.5, 0.85)
    // Black and white stay neutral.
    let inside = ramp(l, 0.0, 0.12) * (1.0 - ramp(l, 0.93, 1.0))
    for
      part in [
        (self.shadow_tint, dark),
        (self.midtone_tint, 1.0 - dark - bright),
        (self.highlight_tint, bright),
      ] {
      let (tint, weight) = part
      let angle = tint.hue * @math.PI / 180.0
      let amount = weight * inside * tint.strength * 0.0012
      grading[i * 3] += Float::from_double(amount * @math.cos(angle))
      grading[i * 3 + 1] += Float::from_double(amount * @math.sin(angle))
      grading[i * 3 + 2] += Float::from_double(weight * tint.luminance * 0.0025)
    }
  }
  Some({
    local_only: !global,
    hues,
    mixer,
    saturation: Float::from_double(1.0 + self.saturation / 100.0),
    vibrance: Float::from_double(self.vibrance / 100.0),
    monochrome: self.monochrome,
    grading,
    graded,
  })
}

///|
/// Boost of muted colors. Skin hues get half of a positive amount.
fn vibrance_factor(amount : Float, chroma : Float, hue : Float) -> Float {
  if amount <= 0.0F {
    return 1.0F + 0.8F * amount
  }
  let skin = (hue - 0.15F).abs()
  let protect = if skin < 0.09F { 0.5F + skin * 5.5555555F } else { 1.0F }
  1.0F + amount * protect * 0.12F / (0.12F + chroma)
}

///|
/// Transform display-linear sRGB in place. `local` optionally holds an extra
/// saturation factor for every pixel. Results stay inside the sRGB gamut.
fn ColorPlan::apply(
  self : ColorPlan,
  row : FixedArray[Float],
  count : Int32,
  local_saturation : FixedArray[Float],
  use_local : Bool,
) -> Unit {
  let hues = self.hues
  let grading = self.grading
  let needs_hue = self.mixer || self.vibrance > 0.0F
  for p in 0..<count {
    // An unnecessary round trip through OKLab can change a 16-bit export.
    if self.local_only && local_saturation[p] == 1.0F {
      continue
    }
    let i = p * 3
    let r = unit(row[i])
    let g = unit(row[i + 1])
    let b = unit(row[i + 2])
    let l = cbrtf(0.41222146F * r + 0.53633255F * g + 0.051445995F * b)
    let m = cbrtf(0.2119035F * r + 0.6806995F * g + 0.10739696F * b)
    let s = cbrtf(0.08830246F * r + 0.28171885F * g + 0.6299787F * b)
    let mut light = 0.21045426F * l + 0.7936178F * m - 0.004072047F * s
    let mut a = 1.9779985F * l - 2.4285922F * m + 0.4505937F * s
    let mut d = 0.025904037F * l + 0.78277177F * m - 0.80867577F * s
    let mut factor = self.saturation
    if needs_hue {
      let chroma = (a * a + d * d).sqrt()
      let hue = turns(d, a)
      if self.vibrance != 0.0F {
        factor *= vibrance_factor(self.vibrance, chroma, hue)
      }
      if self.mixer {
        let v = hue * 256.0F
        let n = v.to_int()
        let t = v - Float::from_int(n)
        let j = n * 4
        let cos = hues[j] + t * (hues[j + 4] - hues[j])
        let sin = hues[j + 1] + t * (hues[j + 5] - hues[j + 1])
        factor *= hues[j + 2] + t * (hues[j + 6] - hues[j + 2])
        let lift = hues[j + 3] + t * (hues[j + 7] - hues[j + 3])
        // Grays have no hue, so they must not follow a color's lightness.
        let k = if chroma < 0.08F { chroma * 12.5F } else { 1.0F }
        light *= 1.0F + lift * k * k * (3.0F - 2.0F * k)
        let turned = a * cos - d * sin
        d = a * sin + d * cos
        a = turned
      }
    } else if self.vibrance < 0.0F {
      factor *= 1.0F + 0.8F * self.vibrance
    }
    if use_local {
      factor *= local_saturation[p]
    }
    if self.monochrome {
      factor = 0.0F
    }
    a *= factor
    d *= factor
    if self.graded {
      let v = unit(light) * 128.0F
      let n = v.to_int()
      let t = v - Float::from_int(n)
      let j = n * 3
      a += grading[j] + t * (grading[j + 3] - grading[j])
      d += grading[j + 1] + t * (grading[j + 4] - grading[j + 1])
      light *= 1.0F + grading[j + 2] + t * (grading[j + 5] - grading[j + 2])
    }
    let l = light + 0.39633778F * a + 0.21580376F * d
    let m = light - 0.105561346F * a - 0.06385417F * d
    let s = light - 0.08948418F * a - 1.2914856F * d
    let l = l * l * l
    let m = m * m * m
    let s = s * s * s
    let r = 4.0767417F * l - 3.3077116F * m + 0.23096994F * s
    let g = -1.268438F * l + 2.6097574F * m - 0.3413194F * s
    let b = -0.0041960863F * l - 0.7034186F * m + 1.7076147F * s
    let high = r.max(g).max(b)
    let low = r.min(g).min(b)
    if low >= 0.0F && high <= 1.0F {
      row[i] = r
      row[i + 1] = g
      row[i + 2] = b
    } else {
      // Reduce the chroma around the luminance until the color fits.
      let y = unit(0.2126F * r + 0.7152F * g + 0.0722F * b)
      let k = if high > 1.0F { (1.0F - y) / (high - y) } else { 1.0F }
      let q = if low < 0.0F { y / (y - low) } else { 1.0F }
      let k = if q < k { q } else { k }
      row[i] = y + k * (r - y)
      row[i + 1] = y + k * (g - y)
      row[i + 2] = y + k * (b - y)
    }
  }
}

///|
fn unit(x : Float) -> Float {
  if x > 0.0F {
    if x < 1.0F {
      x
    } else {
      1.0F
    }
  } else {
    0.0F
  }
}
