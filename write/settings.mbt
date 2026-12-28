// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Read a partial edit object or a version 1 studio export recipe.
/// Returns the adjustments alone. Size, quality and other rendered image
/// options never change sensor data.
pub fn parse_edits(data : Bytes) -> @edit.Edits raise @dng.DngError {
  decode_recipe(data).0
}

///|
fn decode_recipe(
  data : Bytes,
) -> (@edit.Edits, @edit.Sampling?) raise @dng.DngError {
  let json = @json.parse(@utf8.decode(data), reject_duplicate_keys=true) catch {
    e => raise @dng.InvalidOption("invalid UTF-8 JSON edit recipe: \{e}")
  }
  guard json is Object(fields) else {
    raise @dng.InvalidOption("expected a JSON object of darkroom settings")
  }
  if fields.get("edits") is Some(controls) {
    guard fields.get("version") == Some(Json::number(1)) else {
      raise @dng.InvalidOption("expected studio recipe version 1")
    }
    for key, _ in fields {
      guard key
        is ("version"
        | "edits"
        | "format"
        | "edge"
        | "quality"
        | "bits"
        | "sampling") else {
        raise @dng.InvalidOption("unknown studio recipe key: \{key}")
      }
    }
    // The studio always saves a complete edit. A truncated one must not
    // reset any of its missing controls to neutral values.
    let edits = @edit.Edits::parse(controls)
    guard edits.to_json() == controls else {
      raise @dng.InvalidOption("invalid or incomplete studio edit settings")
    }
    guard fields.get("sampling") is Some(value) else { return (edits, None) }
    let sampling : @edit.Sampling = @json.from_json(value) catch {
      _ => raise @dng.InvalidOption("invalid overview sampling")
    }
    guard ToJson::to_json(sampling) == value else {
      raise @dng.InvalidOption("invalid overview sampling")
    }
    check_sampling(sampling)
    return (edits, Some(sampling))
  }
  let edits = @edit.Edits::parse(json)
  check_setting(json, edits.to_json(), "")
  (edits, None)
}

///|
fn check_sampling(sampling : @edit.Sampling) -> Unit raise @dng.DngError {
  guard sampling.width > 0.0 &&
    sampling.height > 0.0 &&
    sampling.width.is_finite() &&
    sampling.height.is_finite() else {
    raise @dng.InvalidOption("invalid overview bounds")
  }
}

///|
// The same payload identifies the rendered preview and the XMP recipe.
// The opening view affects tone and noise estimates even after a crop.
fn recipe_bytes(edits : @edit.Edits, sampling : @edit.Sampling) -> Bytes {
  let value : Json = {
    "version": 1,
    "edits": edits.to_json(),
    "sampling": ToJson::to_json(sampling),
  }
  @utf8.encode(value.stringify())
}

///|
// The darkroom recovers malformed presets for interactive use. On export
// every supplied field must survive, including fields in strokes and masks.
fn check_setting(
  given : Json,
  saved : Json,
  path : String,
) -> Unit raise @dng.DngError {
  if given == saved {
    return
  }
  match (given, saved) {
    (Object(fields), Object(normal)) =>
      for key, value in fields {
        let child = if path == "" { key } else { "\{path}.\{key}" }
        guard normal.get(key) is Some(expected) else {
          raise @dng.InvalidOption("unknown or invalid edit: \{child}")
        }
        check_setting(value, expected, child)
      }
    (Array(values), Array(normal)) => {
      // A partial mixer fills the remaining colour bands with neutral values.
      guard values.length() == normal.length() ||
        (path == "mixer" && values.length() < normal.length()) else {
        raise @dng.InvalidOption("invalid items in edit: \{path}")
      }
      for i, value in values {
        check_setting(value, normal[i], "\{path}[\{i}]")
      }
    }
    _ => raise @dng.InvalidOption("unknown or invalid edit: \{path}")
  }
}

///|
/// Read a moondng recipe saved in the main XMP packet. Returns None if
/// only third-party metadata is present. Camera Raw sliders alone cannot
/// reproduce the darkroom's tone mapping, brushes or mask references.
pub fn read_edits(source : Bytes) -> @edit.Edits? raise @dng.DngError {
  read_recipe(source).map(recipe => recipe.0)
}

///|
/// Read the edits and the overview bounds used to render them. Older
/// moondng recipes have no saved sampling. Return None for an unedited DNG.
pub fn read_recipe(
  source : Bytes,
) -> (@edit.Edits, @edit.Sampling?)? raise @dng.DngError {
  saved_recipe(source, None)
}

///|
fn check_edits(
  edits : @edit.Edits?,
  remove_edits : Bool,
) -> Unit raise @dng.DngError {
  if remove_edits && edits is Some(_) {
    raise @dng.InvalidOption("cannot both set and remove DNG edits")
  }
}

///|
fn saved_recipe(
  source : Bytes,
  expected : @edit.Edits?,
  remove_edits~ : Bool = false,
) -> (@edit.Edits, @edit.Sampling?)? raise @dng.DngError {
  if !@dng.list_tags(source).any(t => t.directory == "ifd0" && t.tag == 700) {
    return None
  }
  let packet = @dng.tag_bytes(source, "ifd0", 700)
  if remove_edits {
    if !packet.is_empty() {
      let (clean, _) = xmp_settings(packet[:], None, remove_edits=true)
      guard @utf8.encode(clean) == packet else {
        raise @dng.Invalid("stale darkroom or Camera Raw settings")
      }
    }
    return None
  }
  if packet[:].find(@utf8.encode(recipe_ns)) is None {
    return None
  }
  let (_, encoded) = xmp_settings(packet[:], None, expected?)
  guard encoded is Some(text) else { return None }
  let data = @base64.decode(text, ignore_whitespace=true) catch {
    _ => raise @dng.Invalid("invalid moondng XMP recipe")
  }
  Some(decode_recipe(data))
}

///|
// Process version 11 uses the 2012 basic panel. Use the same numerical
// scales when they exist. White balance temperature and tint are a pair.
fn camera_raw(e : @edit.Edits) -> Map[String, String] {
  fn integer(x : Double) -> String {
    x.round().to_int().to_string()
  }
  let values = {
    "HasSettings": "True",
    "ProcessVersion": "11.0",
    "WhiteBalance": "As Shot",
    "Exposure2012": e.exposure.to_string(),
    "Contrast2012": integer(e.contrast),
    "Highlights2012": integer(e.highlights),
    "Shadows2012": integer(e.shadows),
    "Whites2012": integer(e.whites),
    "Blacks2012": integer(e.blacks),
    "Clarity2012": integer(e.clarity),
    "Dehaze": integer(e.dehaze),
    "Vibrance": integer(e.vibrance),
    "Saturation": integer(e.saturation),
    "ConvertToGrayscale": if e.monochrome {
      "True"
    } else {
      "False"
    },
    "Sharpness": integer(e.sharpen),
    "SharpenRadius": e.sharpen_radius.to_string(),
    "SharpenEdgeMasking": integer(e.sharpen_masking),
    "LuminanceSmoothing": integer(e.noise),
    "ColorNoiseReduction": integer(e.color_noise),
    "PostCropVignetteAmount": integer(e.vignette),
    "GrainAmount": integer(e.grain),
  }
  if e.temperature is Some(kelvin) {
    values["WhiteBalance"] = "Custom"
    values["Temperature"] = integer(kelvin)
    values["Tint"] = integer(e.tint)
  }
  let colors = [
    "Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta",
  ]
  for i, band in e.mixer {
    let color = colors[i]
    values["HueAdjustment" + color] = integer(band.hue)
    values["SaturationAdjustment" + color] = integer(band.saturation)
    values["LuminanceAdjustment" + color] = integer(band.luminance)
  }
  values
}

///|
fn Container::set_edits(
  self : Container,
  edits : @edit.Edits,
  sampling~ : @edit.Sampling = @edit.Sampling::default(),
) -> Unit raise @dng.DngError {
  let root = self.dirs[0].fields
  let original = match root.get(700) {
    None => b""[:]
    Some(Field(_, _, packet)) => packet
    _ => raise @dng.Invalid("invalid XMP tag")
  }
  guard @edit.Edits::parse(edits.to_json()) == edits else {
    raise @dng.InvalidOption("settings outside darkroom ranges")
  }
  let (packet, _) = xmp_settings(original, Some(edits), sampling~)
  root[700] = bytes(@utf8.encode(packet))
}

///|
fn Container::clear_edits(self : Container) -> Unit raise @dng.DngError {
  let root = self.dirs[0].fields
  guard root.get(700) is Some(Field(_, _, original)) && !original.is_empty() else {
    return
  }
  let (packet, _) = xmp_settings(original, None, remove_edits=true)
  let clean = @utf8.encode(packet)
  if clean[:] != original {
    root[700] = bytes(clean)
  }
}
