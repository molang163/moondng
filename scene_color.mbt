// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Color settings for editing a scene. Temperature and tint are zero when
/// no camera white is available. This object does not retain RAW samples.
pub struct SceneColor {
  temperature : Double
  tint : Double
  priv out : OutputTransform
  priv balance : Array[Double]
  priv geometry : RenderGeometry
  priv transpose : Bool
}

///|
fn RawImage::scene_output(
  self : RawImage,
  plan : OpcodePlan,
  temperature? : Double,
  tint~ : Double = 0.0,
  look? : Bool,
) -> OutputTransform raise DngError {
  let selected = self.chosen()
  let enabled = look.unwrap_or(selected.default_look(SRGB, Natural))
  let masks = if enabled {
    self.masks.map(m => m.for_output(self.meta, plan, false, 0))
  } else {
    self.masks
  }
  OutputTransform::new(
    self.meta.camera,
    SRGB,
    Natural,
    0.0,
    0.0,
    1.0,
    false,
    temperature,
    tint,
    output_referred=self.meta.colorimetric_reference != 0,
    selected~,
    masks~,
    look=enabled,
  )
}

///|
/// Prepare the two row transforms for a shot-balanced scene. Changing
/// temperature, tint, profile or look does not re-run reconstruction.
/// A camera with more or fewer than three planes has already been projected
/// to RGB, so its original planes cannot be rebalanced here.
pub fn RawImage::scene_color(
  self : RawImage,
  temperature? : Double,
  tint~ : Double = 0.0,
  profile? : Int32,
  look? : Bool,
) -> SceneColor raise DngError {
  let selected = match profile {
    Some(p) => self.with_profile(p)
    None => self
  }
  let meta = self.meta
  let change = temperature is Some(_) ||
    tint != 0.0 ||
    selected.meta.selected_profile != meta.selected_profile
  guard !change || meta.color_planes == 3 else {
    raise InvalidOption(
      "scene white balance and profile changes need three camera planes",
    )
  }
  let plan = self.lens.select(true)
  let out = selected.scene_output(plan, temperature?, tint~, look?)
  let balance = if change {
    let shot = self.scene_output(plan, look=false)
    out.gains.mapi((i, gain) => gain / shot.gains[i])
  } else {
    []
  }
  guard meta.render_geometry(false) is Some(g) &&
    g.bounds.layout(meta.orientation) is Some(layout) else {
    raise Invalid("invalid render geometry")
  }
  // The editor addresses pixel centers in the oriented picture. Spatial
  // maps instead use unrotated locations relative to the ActiveArea.
  let flip_x = layout.step_x < 0
  let flip_y = layout.step_y < 0
  let geometry = {
    ..g,
    x: g.x + plan.bounds.x.to_double() + (if flip_x { g.width } else { 0.0 }),
    y: g.y + plan.bounds.y.to_double() + (if flip_y { g.height } else { 0.0 }),
    step_x: if flip_x {
      -g.step_x
    } else {
      g.step_x
    },
    step_y: if flip_y {
      -g.step_y
    } else {
      g.step_y
    },
  }
  let (temperature, tint) = match out.profile {
    Some(p) => (p.temperature, p.tint)
    None => (0.0, 0.0)
  }
  {
    temperature,
    tint,
    out,
    balance,
    geometry,
    transpose: meta.orientation >= 5,
  }
}

///|
/// True when the display pass is just the built-in Natural tone curve.
pub fn SceneColor::plain(self : SceneColor) -> Bool {
  self.out.look is None && self.out.tone == Natural
}

///|
/// Convert count interleaved RGB triples to signed linear sRGB in place.
/// The first center is (x, y), with the top-left pixel at (0.5, 0.5).
/// Move by (dx, dy) per pixel, in the original oriented image's coordinates.
/// The row must have room for at least count triples.
pub fn SceneColor::to_linear(
  self : SceneColor,
  row : FixedArray[Float],
  count : Int32,
  x : Double,
  y : Double,
  dx : Double,
  dy : Double,
) -> Unit {
  self.transform_row(row, count, x, y, dx, dy, true)
}

///|
/// Apply the display look and tone curve after linear edits, in place.
/// The position and count have the same meaning as for to_linear. The
/// result still needs the sRGB transfer function before byte encoding.
pub fn SceneColor::to_display(
  self : SceneColor,
  row : FixedArray[Float],
  count : Int32,
  x : Double,
  y : Double,
  dx : Double,
  dy : Double,
) -> Unit {
  self.transform_row(row, count, x, y, dx, dy, false)
}

///|
fn SceneColor::transform_row(
  self : SceneColor,
  row : FixedArray[Float],
  count : Int32,
  x : Double,
  y : Double,
  dx : Double,
  dy : Double,
  linear : Bool,
) -> Unit {
  guard count >= 0 && count <= row.length() / 3 else {
    abort("scene row needs three values per pixel")
  }
  let (x, y, dx, dy) = if self.transpose {
    (y, x, dy, dx)
  } else {
    (x, y, dx, dy)
  }
  let g = self.geometry
  let t = self.out
  let k = self.balance
  for p in 0..<count {
    let i = p * 3
    let u = g.x + (x + p.to_double() * dx) * g.step_x
    let v = g.y + (y + p.to_double() * dy) * g.step_y
    let r = row[i].to_double()
    let green = row[i + 1].to_double()
    let b = row[i + 2].to_double()
    let RGB(r, green, b) = if linear {
      if k.is_empty() {
        t.linear_rgb(u, v, r, green, b, 1.0)
      } else {
        let RGB(rr, gg, bb) = t.camera_value(
          r * k[0],
          green * k[1],
          b * k[2],
          0.0,
        )
        t.linear_rgb(u, v, rr, gg, bb, 1.0)
      }
    } else {
      t.display_rgb(u, v, r, green, b)
    }
    row[i] = Float::from_double(r)
    row[i + 1] = Float::from_double(green)
    row[i + 2] = Float::from_double(b)
  }
}
