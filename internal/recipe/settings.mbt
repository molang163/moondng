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
/// Windows PowerShell redirects native output as UTF-16LE with a BOM.
/// Only an explicit byte order mark can switch a recipe away from UTF-8.
pub fn decode(data : Bytes) -> String raise {
  match data {
    [.. b"\xff\xfe", .. rest] => @utf16.decode(rest, endianness=Little)
    [.. b"\xfe\xff", .. rest] => @utf16.decode(rest, endianness=Big)
    _ => @utf8.decode(data, ignore_bom=true)
  }
}

///|
/// A directory export and the JS API need a self-contained recipe.
/// For a single file, its extension can supply the format for edits alone.
pub fn Settings::parse(
  text : String,
  output? : String,
) -> Result[Settings, String] {
  let json = @json.parse(text, reject_duplicate_keys=true) catch {
    err => return Err(Show::to_string(err))
  }
  guard output is Some(path) else { return studio_settings(json) }
  let name = path.to_lower()
  let format = if name.has_suffix(".jpg") || name.has_suffix(".jpeg") {
    "jpg"
  } else if name.has_suffix(".png") {
    "png"
  } else if name.has_suffix(".ppm") {
    "ppm"
  } else {
    return Err("--recipe expects .jpg, .jpeg, .png or .ppm output")
  }
  if json is Object(fields) && fields.contains("format") {
    let settings = match studio_settings(json) {
      Ok(value) => value
      Err(msg) => return Err(msg)
    }
    guard settings.format == format else {
      return Err("recipe format \{settings.format} does not match '\{path}'")
    }
    return Ok(settings)
  }
  let (controls, sampling) = adjustments(json) catch {
    Failure(message) => return Err(message)
  }
  Ok({
    version: 1,
    edits: controls.to_json(),
    format,
    bits: 8,
    quality: 92,
    edge: 0,
    sampling: sampling.unwrap_or(@edit.Sampling::default()),
  })
}

///|
fn studio_settings(json : Json) -> Result[Settings, String] {
  guard json is Object(fields) && fields.contains("format") else {
    return Err("expected a complete studio recipe with an output format")
  }
  let settings : Settings = @json.from_json(json) catch {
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
  guard ToJson::to_json(settings) == json else {
    return Err("unknown recipe field")
  }
  Ok(settings)
}

///|
/// A DNG remembers the sampling used for rendering but has no export format.
/// Older packets contain only edits. Preserve that distinction on readback.
pub fn adjustments(json : Json) -> (@edit.Edits, @edit.Sampling?) raise Failure {
  guard json is Object(fields) && fields.get("edits") is Some(controls) else {
    return (partial_edits(json), None)
  }
  if fields.contains("format") {
    match studio_settings(json) {
      Ok(settings) =>
        return (@edit.Edits::parse(settings.edits), Some(settings.sampling))
      Err(message) => raise Failure(message)
    }
  }
  let edits = @edit.Edits::parse(controls)
  guard fields.get("version") == Some(Json::number(1)) &&
    edits.to_json() == controls else {
    raise Failure("invalid or incomplete recipe")
  }
  guard fields.get("sampling") is Some(value) else {
    guard fields.length() == 2 else { raise Failure("unknown recipe field") }
    return (edits, None)
  }
  let view : @edit.Sampling = @json.from_json(value) catch {
    _ => raise Failure("invalid overview sampling")
  }
  guard view.width > 0.0 &&
    view.height > 0.0 &&
    view.width.is_finite() &&
    view.height.is_finite() &&
    stored(edits, Some(view)) == json else {
    raise Failure("invalid stored recipe or overview bounds")
  }
  (edits, Some(view))
}

///|
/// Serialize the adjustments with the same sampling as the DNG preview.
/// No sampling was recorded by older versions.
pub fn stored(edits : @edit.Edits, sampling : @edit.Sampling?) -> Json {
  guard sampling is Some(view) else { return edits.to_json() }
  { "version": 1, "edits": edits.to_json(), "sampling": ToJson::to_json(view) }
}

///|
fn partial_edits(json : Json) -> @edit.Edits raise Failure {
  guard json is Object(_) else {
    raise Failure("expected a JSON object of darkroom settings")
  }
  let edits = @edit.Edits::parse(json)
  check_setting(json, edits.to_json(), "")
  edits
}

///|
// The darkroom recovers malformed presets for interactive use. On export
// every supplied field must survive, including fields in strokes and masks.
fn check_setting(
  given : Json,
  saved : Json,
  path : String,
) -> Unit raise Failure {
  if given == saved {
    return
  }
  match (given, saved) {
    (Object(fields), Object(normal)) =>
      for key, value in fields {
        let child = if path == "" { key } else { "\{path}.\{key}" }
        guard normal.get(key) is Some(expected) else {
          raise Failure("unknown or invalid edit: \{child}")
        }
        check_setting(value, expected, child)
      }
    (Array(values), Array(normal)) => {
      // A partial mixer fills the remaining colour bands with neutral values.
      guard values.length() == normal.length() ||
        (path == "mixer" && values.length() < normal.length()) else {
        raise Failure("invalid items in edit: \{path}")
      }
      for i, value in values {
        check_setting(value, normal[i], "\{path}[\{i}]")
      }
    }
    _ => raise Failure("unknown or invalid edit: \{path}")
  }
}
