// SPDX-License-Identifier: Apache-2.0

///|
/// The studio measures local tone and noise on the overview it made at
/// open time. Keep its fitting bounds so another image can pick its own
/// sampling step, even when the original window has since been resized.
#derive(ToJson, @json.FromJson, Eq)
pub(all) struct Sampling {
  width : Double
  height : Double
  touch : Bool
}

///|
pub fn Sampling::step(self : Sampling, width : Int32, height : Int32) -> Int32 {
  let edge = width.max(height).to_double()
  if self.touch {
    return (edge / 1280.0).ceil().to_int().max(1)
  }
  let fit = (self.width / width.to_double()).min(
    self.height / height.to_double(),
  )
  let screen = (1.0 / fit).min(edge / 1280.0).to_int()
  (edge / 2048.0).ceil().to_int().max(screen).max(1)
}

///|
/// Only the current frame's edits and export settings travel with a
/// recipe. File names, camera metadata and pixels come from each input.
#derive(ToJson, @json.FromJson, Eq)
pub(all) struct Settings {
  version : Int32
  edits : Json
  format : String
  edge : Int32
  quality : Int32
  bits : Int32
  sampling : Sampling
}

///|
pub fn Settings::parse(text : String) -> Result[Settings, String] {
  let settings : Settings = @json.from_json(
    @json.parse(text, reject_duplicate_keys=true),
  ) catch {
    err => return Err(Show::to_string(err))
  }
  guard settings.version == 1 else { return Err("unsupported recipe version") }
  guard settings.format is ("jpg" | "png" | "ppm") else {
    return Err("expected jpg, png or ppm")
  }
  guard settings.bits is (8 | 16) &&
    settings.quality >= 1 &&
    settings.quality <= 100 &&
    settings.edge >= 0 else {
    return Err("invalid export settings")
  }
  let { width, height, .. } = settings.sampling
  guard width > 0.0 && height > 0.0 && width.is_finite() && height.is_finite() else {
    return Err("invalid overview bounds")
  }
  // Edits::parse is deliberately forgiving for browser storage. A broken
  // recipe must not silently export a whole directory with default edits.
  guard @edit.Edits::parse(settings.edits).to_json() == settings.edits else {
    return Err("invalid or incomplete edits")
  }
  Ok(settings)
}
