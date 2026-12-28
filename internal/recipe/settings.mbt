// SPDX-License-Identifier: Apache-2.0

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
  sampling : @edit.Sampling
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
