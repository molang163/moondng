// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Prepare the optional creative transform once per render. The HueSatMap
// is a separate calibration step that runs before exposure.
priv struct ProfileLook {
  hdr : Bool
  table : HueSatTransform?
  curve : ProfileCurve?
  rgb : RgbTables?
  masks : Array[Array[SemanticMask]]
  weights : FixedArray[Double]
  to_rimm : Array[Double]
  to_srgb : Array[Double]
}

///|
fn CameraProfile::prepare_look(
  self : CameraProfile,
  masks : Array[SemanticMask],
) -> ProfileLook? raise DngError {
  if self.hue_sat is None &&
    self.look is None &&
    self.curve is None &&
    self.rgb is None {
    return None
  }
  let to_srgb = rimm_to_srgb()
  let to_rimm = inverse3(to_srgb, "RIMM")
  let table = if self.look is Some(maps) {
    guard maps.encoding <= 1 else {
      raise Unsupported("ProfileLookTableEncoding \{maps.encoding}")
    }
    Some(HueSatTransform::{
      maps,
      data: maps.tables[0],
      to_prophoto: to_rimm,
      to_srgb,
    })
  } else {
    None
  }
  let names = self.rgb.map(m => m.names).unwrap_or([])
  let groups = names.map(name => {
    if name.is_empty() {
      []
    } else {
      masks.filter(m => m.name == name)
    }
  })
  Some({
    hdr: self.info.hdr,
    table,
    curve: self.curve,
    rgb: self.rgb,
    masks: groups,
    weights: FixedArray::make(groups.length(), 0.0),
    to_rimm,
    to_srgb,
  })
}

///|
fn ProfileLook::apply(
  self : ProfileLook,
  x : Double,
  y : Double,
  r : Double,
  g : Double,
  b : Double,
) -> (Double, Double, Double) {
  let (r, g, b) = if self.table is Some(_) || self.curve is Some(_) {
    let (r, g, b) = matrix_rgb(self.to_rimm, r, g, b)
    let (r, g, b) = if self.table is Some(table) {
      table.map_rimm(r, g, b)
    } else {
      (r, g, b)
    }
    let (r, g, b) = if self.curve is Some(curve) {
      curve.apply(r, g, b)
    } else {
      (r, g, b)
    }
    matrix_rgb(self.to_srgb, r, g, b)
  } else {
    (r, g, b)
  }
  guard self.rgb is Some(tables) else { return (r, g, b) }
  for i, group in self.masks {
    let mut weight = 0.0
    for mask in group {
      weight = weight.max(mask.weight(x, y))
    }
    self.weights[i] = weight
  }
  tables.apply(r, g, b, self.weights, self.hdr)
}
