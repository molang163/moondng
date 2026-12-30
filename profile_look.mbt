// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Prepare the post-exposure steps once per render. The HueSatMap is a
// separate calibration step that runs before exposure.
priv struct ProfileLook {
  hdr : Bool
  display : Bool
  quick_srgb : Bool
  shadow_gain : Double
  table : HueSatTransform?
  curve : ProfileCurve?
  rgb : RgbTables?
  masks : Array[Array[SemanticMask]]
  weights : FixedArray[Double]
  to_rimm : RgbMatrix
  to_srgb : RgbMatrix
}

///|
fn CameraProfile::default_look(
  self : CameraProfile,
  stage : Stage,
  tone : Tone,
) -> Bool {
  !self.info.hdr &&
  stage == SRGB &&
  tone != Linear &&
  (self.look is Some(_) || self.curve is Some(_))
}

///|
fn CameraProfile::prepare_look(
  self : CameraProfile,
  masks : Array[SemanticMask],
  enabled~ : Bool = true,
  display~ : Bool = false,
  shadow_gain~ : Double = 1.0,
) -> ProfileLook? raise DngError {
  if shadow_gain == 1.0 &&
    (!enabled || (self.look is None && self.curve is None && self.rgb is None)) {
    return None
  }
  let to_srgb = rimm_to_srgb()
  let to_rimm = RgbMatrix::new(inverse3(to_srgb, "RIMM"))
  let to_srgb = RgbMatrix::new(to_srgb)
  let table = if enabled && self.look is Some(maps) {
    Some(HueSatTransform::{
      maps,
      data: maps.tables[0][:],
      to_prophoto: to_rimm,
      to_srgb,
    })
  } else {
    None
  }
  let rgb = if enabled { self.rgb } else { None }
  let names = rgb.map(m => m.names).unwrap_or([])
  let groups = names.map(name => {
    if name.is_empty() {
      []
    } else {
      masks.filter(m => m.name == name)
    }
  })
  Some({
    hdr: self.info.hdr,
    display,
    quick_srgb: display &&
    !self.info.hdr &&
    rgb is None &&
    table is Some(t) &&
    t.maps.encoding == 1 &&
    t.maps.values <= 64 &&
    t.data.all(x => x.abs() <= 360.0) &&
    self.curve.map_or(true, c => c.bounded_slope()),
    shadow_gain,
    table,
    curve: if enabled {
      self.curve
    } else {
      None
    },
    rgb,
    masks: groups,
    weights: FixedArray::make(groups.length(), 0.0),
    to_rimm,
    to_srgb,
  })
}

///|
fn ProfileLook::map_color(
  self : ProfileLook,
  r : Double,
  g : Double,
  b : Double,
  rounding : ProfileRounding,
) -> RGB {
  let map_tone = self.curve is Some(_) || self.shadow_gain < 1.0
  if self.table is Some(_) || map_tone {
    let RGB(r, g, b) = self.to_rimm.apply(r, g, b)
    let RGB(r, g, b) = if self.table is Some(table) {
      // Exposure can send the three channels beyond the table's white.
      // Clip each display channel before computing hue and saturation.
      if self.display {
        table.map_rimm(r.min(1.0), g.min(1.0), b.min(1.0), rounding~)
      } else {
        table.map_rimm(r, g, b)
      }
    } else {
      RGB(r, g, b)
    }
    let RGB(r, g, b) = if map_tone {
      self.map_tone(r, g, b)
    } else {
      RGB(r, g, b)
    }
    self.to_srgb.apply(r, g, b)
  } else {
    RGB(r, g, b)
  }
}

///|
fn ProfileLook::apply(
  self : ProfileLook,
  x : Double,
  y : Double,
  r : Double,
  g : Double,
  b : Double,
  rounding~ : ProfileRounding = Exact,
) -> RGB {
  // For Float32 keep the table coordinates exact. Only the final power
  // changes (V error <1e-15). Bytes can also tolerate approximating V
  // before lookup. At <=63 intervals and |entries| <=360 this contributes
  // <1e-9, plus the 2.33e-9 jump at the sRGB decode breakpoint.
  // Allow for shadow gain (<3), spline (<=16), interpolation (<=3x)
  // and RIMM matrix (row norm <4). Recompute ambiguous pixels exactly.
  if self.quick_srgb && !(rounding is Exact) {
    let pixel = self.map_color(r, g, b, rounding)
    let margin = if rounding is SrgbByte { 1.0e-5 } else { 2.0e-11 }
    if rounding.stable(pixel.0, margin~) &&
      rounding.stable(pixel.1, margin~) &&
      rounding.stable(pixel.2, margin~) {
      return pixel
    }
  }
  let RGB(r, g, b) = self.map_color(r, g, b, Exact)
  guard self.rgb is Some(tables) else { return RGB(r, g, b) }
  for i, group in self.masks {
    let mut weight = 0.0
    for mask in group {
      weight = weight.max(mask.weight(x, y))
    }
    self.weights[i] = weight
  }
  if !(rounding is Exact) && r.abs() <= 2.0 && g.abs() <= 2.0 && b.abs() <= 2.0 {
    let RGB(x, y, z) = tables.apply(r, g, b, self.weights, false, quick=true)
    if rounding.stable(x) && rounding.stable(y) && rounding.stable(z) {
      return RGB(x, y, z)
    }
  }
  tables.apply(r, g, b, self.weights, self.hdr)
}
