// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Develop a display-sized image whose longer side is at most max_size.
/// Small images take the normal develop path. Larger ones use the smallest
/// integer scene step that fits, then apply color and tone at that size.
/// At steps of four or more, common Bayer lens corrections can run on
/// averaged sensor samples, so fine edges may differ from a full render.
/// This is a draft from decoded samples, independent of embedded previews.
/// White balance on a reduced scene requires three camera planes.
/// Invalid sizes or controls raise InvalidOption. Image errors propagate
/// as in scene and develop.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let small = raw.thumbnail(2)
///   assert_eq((small.width, small.height), (2, 2))
/// }
/// ```
pub fn RawImage::thumbnail(
  self : RawImage,
  max_size : Int32,
  exposure~ : Double = 0.0,
  temperature? : Double,
  tint~ : Double = 0.0,
  saturation~ : Double = 1.0,
  bits~ : Int32 = 8,
) -> Image raise DngError {
  guard max_size > 0 else { raise InvalidOption("max_size must be positive") }
  let (width, height) = self.scene_size()
  let edge = width.max(height)
  if edge <= max_size {
    return self.develop(exposure~, temperature?, tint~, saturation~, bits~)
  }
  guard bits is (8 | 16) else {
    raise InvalidOption("output depth must be 8 or 16 bits")
  }
  guard exposure >= -16.0 && exposure <= 16.0 else {
    raise InvalidOption("exposure must be between -16 and +16 stops")
  }
  guard saturation >= 0.0 && saturation <= 2.0 else {
    raise InvalidOption("saturation must be between 0 and 2")
  }
  let base = self.scene_color(temperature?, tint~)
  let color = {
    ..base,
    out: {
      ..base.out,
      gain: base.out.gain * @math.pow(2.0, exposure),
      saturation,
    },
  }
  let step = (edge - 1) / max_size + 1
  let tile = self.thumbnail_scene(step)
  let row = FixedArray::make(tile.width * 3, 0.0F)
  let stride = 3 * (bits / 8)
  let max_code = (1 << bits) - 1
  let pixels = FixedArray::make(tile.width * tile.height * stride, b'\x00')
  // Position spatial gain maps and masks at the actual block centers,
  // including the shorter last column and row of an odd-sized crop.
  fn paint(start : Int32, count : Int32, x : Double, y : Double) -> Unit {
    tile.data.blit_to(row, src_offset=start * 3, len=count * 3)
    color.to_linear(row, count, x, y, step.to_double(), 0.0)
    color.to_display(row, count, x, y, step.to_double(), 0.0)
    for i in 0..<count {
      store_rgb(
        pixels,
        (start + i) * stride,
        bits,
        false,
        max_code,
        row[i * 3].to_double(),
        row[i * 3 + 1].to_double(),
        row[i * 3 + 2].to_double(),
      )
    }
  }
  let full = width / step
  for j in 0..<tile.height {
    let top = j * step
    let y = top.to_double() + step.min(height - top).to_double() * 0.5
    let start = j * tile.width
    paint(start, full, step.to_double() * 0.5, y)
    if full < tile.width {
      paint(
        start + full,
        1,
        width.to_double() - (width % step).to_double() * 0.5,
        y,
      )
    }
  }
  {
    width: tile.width,
    height: tile.height,
    bits,
    pixels: pixels.unsafe_reinterpret_as_bytes(),
    stage: SRGB,
    tone: color.out.tone,
    alpha: None,
    preview: None,
  }
}
