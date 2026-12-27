// SPDX-License-Identifier: Apache-2.0

///|
/// Count pixels at each 8-bit code value. The 1,024 counts form four
/// consecutive groups of 256 for red, green, blue and brightness.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(1, 1, [0.0, 0.0, 0.0])
///   let photo = @edit.Photo::new(1, 1)
///   let maps = @edit.Analysis::new(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 1, 1)
///   let raster = renderer.render(@edit.Edits::new())
///   let bins = raster.histogram()
///   assert_eq(bins[0], 1)
///   assert_eq(bins[768], 1)
/// }
/// ```
pub fn Raster::histogram(self : Raster) -> FixedArray[Int32] {
  let bins = FixedArray::make(1024, 0)
  let data = self.data
  for y in 0..<self.height {
    let row = self.index(0, y)
    for x in 0..<self.width {
      let i = row + x * 3
      let r = data[i]
      let g = data[i + 1]
      let b = data[i + 2]
      bins[(r * 255.0F + 0.5F).to_int()] += 1
      bins[256 + (g * 255.0F + 0.5F).to_int()] += 1
      bins[512 + (b * 255.0F + 0.5F).to_int()] += 1
      let light = 0.2126F * r + 0.7152F * g + 0.0722F * b
      bins[768 + (unit(light) * 255.0F + 0.5F).to_int()] += 1
    }
  }
  bins
}

///|
/// Mark clipped pixels in place using 8-bit thresholds. Red marks any channel
/// at 255 and blue marks pixels with all three channels at zero.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(1, 1, [0.0, 0.0, 0.0])
///   let photo = @edit.Photo::new(1, 1)
///   let maps = @edit.Analysis::new(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 1, 1)
///   let raster = renderer.render(@edit.Edits::new())
///   raster.show_clipping()
///   let rgb = raster.bytes()
///   assert_true(rgb[2] > rgb[0])
/// }
/// ```
pub fn Raster::show_clipping(self : Raster) -> Unit {
  let data = self.data
  for p in 0..<(data.length() / 3) {
    let i = p * 3
    let high = data[i].max(data[i + 1]).max(data[i + 2])
    if high >= 254.5F / 255.0F {
      data[i] = 0.95F
      data[i + 1] = 0.16F
      data[i + 2] = 0.12F
    } else if high < 0.5F / 255.0F {
      data[i] = 0.2F
      data[i + 1] = 0.42F
      data[i + 2] = 1.0F
    }
  }
}

///|
/// Use a small view of the whole photograph to suggest exposure, highlights,
/// shadows, whites and blacks while preserving other settings. The suggestion
/// moves the median toward middle gray and adjusts for the available tonal
/// range.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(1, 1, [0.01, 0.01, 0.01])
///   let photo = @edit.Photo::new(1, 1)
///   let maps = @edit.Analysis::new(scene, photo)
///   let renderer = @edit.Renderer::new(photo, maps, scene, 1, 1)
///   let edits = renderer.suggest({ ..@edit.Edits::new(), vibrance: 20.0, })
///   assert_true(edits.exposure > 0.0)
///   assert_eq(edits.vibrance, 20.0)
/// }
/// ```
pub fn Renderer::suggest(self : Renderer, edits : Edits) -> Edits {
  let plain = { ..Edits::new(), geometry: edits.geometry, }
  // show_mask needs the view (including the sharpening margin) that
  // belongs to the last rendered raster, even after a suggestion.
  let rendered = self.linear
  let source = self.linear_view(plain).data
  self.linear = rendered
  let bins = FixedArray::make(640, 0)
  let count = source.length() / 3
  for p in 0..<count {
    let y = luminance(source, p * 3)
    let stops = log2f((if y > 0.0F { y } else { 0.0F }) + LOG_FLOOR)
    bins[((stops + 10.0F) * 40.0F).to_int().clamp(min=0, max=639)] += 1
  }
  fn level(share : Double) -> Double {
    let target = (share * count.to_double()).to_int()
    let mut sum = 0
    for i, n in bins {
      sum += n
      if sum > target {
        return i.to_double() / 40.0 - 10.0
      }
    }
    6.0
  }

  let dark = level(0.02)
  let low = level(0.12)
  let middle = level(0.5)
  let high = level(0.88)
  let bright = level(0.995)
  // A night scene should stay darker than daylight, so move only part of
  // the way, and never push the brightest areas far beyond white.
  let target = -2.75
  let exposure = (0.65 * (target - middle)).clamp(min=-1.5, max=2.5)
  let exposure = exposure.min((1.2 - bright).max(0.0))
  let high = high + exposure
  let low = low + exposure
  let bright = bright + exposure
  let dark = dark + exposure
  fn round(v : Double, step : Double) -> Double {
    (v / step).round() * step
  }

  {
    ..edits,
    exposure: round(exposure, 0.05),
    highlights: round(-(35.0 * (high + 1.6)).clamp(min=0.0, max=80.0), 1.0),
    shadows: round((22.0 * (-3.9 - low)).clamp(min=0.0, max=60.0), 1.0),
    whites: round((-18.0 * bright).clamp(min=-30.0, max=35.0), 1.0),
    blacks: round((-9.0 * (dark + 7.0)).clamp(min=-30.0, max=10.0), 1.0),
  }
}
