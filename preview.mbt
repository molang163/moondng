// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A box-filtered view of linear camera planes, before exposure, matrix and
/// tone mapping. Retains the selected profile and its correction data, but
/// neither the source DNG nor the full-size camera and output planes.
/// Width and height reflect the orientation of the original render.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let preview = raw.develop(preview_edge=2).preview.unwrap()
///   assert_eq((preview.width, preview.height), (2, 2))
/// }
/// ```
pub struct EditPreview {
  width : Int32
  height : Int32
  profile : ColorTransform?
  priv camera : Camera
  priv selected : CameraProfile
  priv masks : Array[SemanticMask]
  priv icc : IccProfile?
  priv excess : FixedArray[Double]
  priv output_referred : Bool
  priv stage : Stage
  priv geometry : RenderGeometry
  priv orientation : Int32
  priv step : Int32
  priv across : Int32
  priv layout : Layout
  priv channels : Int32
  priv sums : FixedArray[Double]
  priv display_sums : FixedArray[Double]
  priv display_white : Array[Double]
}

///|
fn EditPreview::new(
  raw : RawImage,
  output : OutputTransform,
  orientation : Int32,
  edge : Int32,
  geometry : RenderGeometry,
  masks : Array[SemanticMask],
  channels : Int32,
  highlights : Bool,
  edit_white~ : Array[Double],
  scaled~ : Bool,
) -> EditPreview raise DngError {
  guard edge >= 1 && edge <= 2048 else {
    raise InvalidOption("preview_edge must be between 0 and 2048")
  }
  let crop = geometry.bounds
  let step = (crop.width.max(crop.height) - 1) / edge + 1
  let across = (crop.width - 1) / step + 1
  let down = (crop.height - 1) / step + 1
  let bounds : Rect = { x: 0, y: 0, width: across, height: down, }
  guard bounds.layout(orientation) is Some(layout) else {
    raise InvalidOption("invalid preview layout")
  }
  {
    width: layout.width,
    height: layout.height,
    profile: output.profile,
    camera: raw.meta.camera,
    selected: raw.chosen(),
    masks,
    icc: output.icc,
    excess: FixedArray::make(if highlights { across * down } else { 0 }, 0.0),
    output_referred: raw.meta.colorimetric_reference != 0,
    stage: output.stage,
    geometry,
    orientation,
    step,
    across,
    layout,
    channels,
    sums: FixedArray::make(across * down * channels, 0.0),
    display_white: edit_white,
    display_sums: if !edit_white.is_empty() && (step > 1 || scaled) {
      FixedArray::make(across * down * channels, 0.0)
    } else {
      FixedArray::make(0, 0.0)
    },
  }
}

///|
fn EditPreview::add(
  self : EditPreview,
  x : Int32,
  y : Int32,
  values : FixedArray[Double],
  display : FixedArray[Double],
  excess : Double,
) -> Unit {
  let pixel = y / self.step * self.across + x / self.step
  if excess > 0.0 {
    self.excess[pixel] += excess
  }
  let i = pixel * self.channels
  for c in 0..<self.channels {
    self.sums[i + c] += values[c]
  }
  if !self.display_sums.is_empty() {
    for c in 0..<self.channels {
      self.display_sums[i + c] += display[c].min(
        (1.0 + excess) * self.display_white[c],
      )
    }
  }
}

///|
/// Re-evaluate the display transform at preview size and return sRGB-encoded
/// RGB8 bytes (also for a linear export). Each call uses absolute settings.
/// SRGB recomputes the embedded map for each white balance unless hue_sat=false.
/// White-balance changes rescale reconstructed channels, which approximates
/// a fresh demosaic. Use RawImage::develop for final display and export.
/// Exposure is in stops (−16 to +16), brightness ranges from −1 to 1,
/// and saturation ranges from 0 to 2. Raises InvalidOption for incompatible
/// settings, Invalid for bad profile data or Unsupported for missing calibration.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let preview = raw.develop(preview_edge=2).preview.unwrap()
///   let bytes = preview.adjust(exposure=1.0)
///   assert_eq(bytes.length(), preview.width * preview.height * 3)
/// }
/// ```
pub fn EditPreview::adjust(
  self : EditPreview,
  exposure~ : Double = 0.0,
  brightness~ : Double = 0.0,
  saturation~ : Double = 1.0,
  temperature? : Double,
  tint~ : Double = 0.0,
  single~ : Bool = false,
  hue_sat~ : Bool = true,
  profile_gain~ : Bool = true,
  look? : Bool,
  tone~ : Tone = Natural,
) -> Bytes raise DngError {
  let look = look.unwrap_or(
    self.icc is None && self.selected.default_look(self.stage, tone),
  )
  guard !look || (self.icc is None && self.stage == SRGB) else {
    raise InvalidOption("a camera look requires the sRGB stage without ICC")
  }
  let out = OutputTransform::new(
    self.camera,
    {
      ..DevelopSettings::new(),
      stage: self.stage,
      exposure,
      brightness,
      saturation,
      single,
      temperature,
      tint,
      hue_sat,
      profile_gain,
    },
    tone,
    icc=self.icc,
    output_referred=self.output_referred,
    selected=self.selected,
    masks=self.masks,
    look~,
  )
  let gains = match self.profile {
    Some(old) => Array::makei(self.channels, i => out.gains[i] / old.gains[i])
    None => out.gains
  }
  let step = self.step
  let clipped = out.clip_camera && !self.display_sums.is_empty()
  let display_gains = if clipped {
    gains.mapi((c, gain) => gain.max(1.0 / self.display_white[c]))
  } else {
    []
  }
  let layout = self.layout
  let pixels : FixedArray[Byte] = FixedArray::make(
    self.sums.length() / self.channels * 3,
    0,
  )
  let values = FixedArray::make(self.channels, 0.0)
  let geometry = self.geometry
  let down = (geometry.bounds.height - 1) / step + 1
  for y in 0..<down {
    let h = (geometry.bounds.height - y * step).min(step)
    let row = layout.origin + y * layout.step_y
    for x in 0..<self.across {
      let w = (geometry.bounds.width - x * step).min(step)
      let count = (w * h).to_double()
      let i = (y * self.across + x) * self.channels
      for c in 0..<self.channels {
        let v = self.sums[i + c] / count * gains[c]
        // At the original WB this is the exact average of clipped sites.
        // For a WB edit, bound the approximation by both cached averages.
        values[c] = if clipped {
          v.min(self.display_sums[i + c] / count * display_gains[c])
        } else {
          v
        }
      }
      let RGB(r, g, b) = out.project(values)
      // Position the reduced pixel at the center of its actual footprint.
      let RGB(r, g, b) = out.apply(
        geometry.x +
        ((x * step).to_double() + w.to_double() * 0.5) * geometry.step_x,
        geometry.y +
        ((y * step).to_double() + h.to_double() * 0.5) * geometry.step_y,
        r,
        g,
        b,
        excess=if self.excess.is_empty() {
          0.0
        } else {
          self.excess[y * self.across + x] / count
        },
      )
      let j = (row + x * layout.step_x) * 3
      pixels[j] = quantize(r, false, 255).to_byte()
      pixels[j + 1] = quantize(g, false, 255).to_byte()
      pixels[j + 2] = quantize(b, false, 255).to_byte()
    }
  }
  Bytes::from_array(pixels[:])
}

///|
/// Estimate temperature in kelvins and tint from an evenly lit mid-gray
/// patch at a full-resolution display coordinate. The estimate uses nearby
/// linear camera samples before color conversion, exposure or tone mapping
/// and depends on the camera profile. Raises InvalidOption without a white
/// balance profile or for an out-of-bounds, dark, clipped or out-of-range patch.
///
/// ```mbt check
/// test {
///   let raw = @moondng.decode(example_dng())
///   let preview = raw.develop(preview_edge=2).preview.unwrap()
///   let white = preview.sample_white(2, 2)
///   assert_true(white.temperature > 0.0)
/// }
/// ```
pub fn EditPreview::sample_white(
  self : EditPreview,
  x : Int32,
  y : Int32,
  single~ : Bool = false,
) -> ColorTransform raise DngError {
  guard self.profile is Some(profile) else {
    raise InvalidOption("pick a neutral patch in the balanced or sRGB view")
  }
  let crop = self.geometry.bounds
  guard crop.sensor_position(x, y, self.orientation) is Some((sx, sy)) else {
    raise InvalidOption("white balance patch outside image")
  }
  let step = self.step
  let cx = (sx - crop.x) / step
  let cy = (sy - crop.y) / step
  let last_y = (crop.height - 1) / step
  // Use entire preview cells, weighted by area including partial edge cells.
  let radius = 16 / step
  let sums = Array::make(self.channels, 0.0)
  let mut count = 0.0
  for row in (cy - radius).max(0)..<=(cy + radius).min(last_y) {
    let h = (crop.height - row * step).min(step)
    for col in (cx - radius).max(0)..<=(cx + radius).min(self.across - 1) {
      let w = (crop.width - col * step).min(step)
      let start = (row * self.across + col) * self.channels
      for c in 0..<self.channels {
        sums[c] += self.sums[start + c]
      }
      count += (w * h).to_double()
    }
  }
  // The cached camera data already includes this frame's white balance.
  let neutral = sums.mapi((c, v) => v / (count * profile.gains[c]))
  guard neutral.all(v => v > 0.002 && v < 0.98) else {
    raise InvalidOption("neutral patch too dark or close to clipping")
  }
  let measured = color_transform(
    { ..self.camera, neutral, white_xy: [], },
    single~,
  ) catch {
    _ => raise InvalidOption("neutral patch outside white balance range")
  }
  // The as-shot solver clamps out-of-range temperatures. Do not silently
  // substitute a different white for the one the user clicked.
  guard measured.temperature > 1667.0001 &&
    measured.temperature < 14999.9999 &&
    measured.tint.abs() <= 150.0 else {
    raise InvalidOption("neutral patch outside white balance range")
  }
  measured
}
