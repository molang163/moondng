// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
pub(all) suberror Usage {
  Usage(String)
}

///|
pub fn select_profile(
  raw : @dng.RawImage,
  value : String,
) -> @dng.RawImage raise {
  raw.with_profile(profile_index(raw.meta, value))
}

///|
/// Prefer an exact embedded name, including all-digit names, to an index.
pub fn profile_index(meta : @dng.Metadata, value : String) -> Int32 raise Usage {
  let mut found = -1
  for i, profile in meta.camera_profiles {
    if !value.is_empty() && profile.name == value {
      guard found == -1 else {
        raise Usage("duplicate camera profile name, use an index")
      }
      found = i
    }
  }
  if found >= 0 {
    found
  } else {
    let i = @string.parse_int(value) catch {
      _ => raise Usage("unknown camera profile '\{value}'")
    }
    guard i >= 0 && i < meta.camera_profiles.length() else {
      raise Usage(
        "camera profile index must be between 0 and \{meta.camera_profiles.length() - 1}",
      )
    }
    i
  }
}

///|
/// Parse CLI controls before opening the input. Both comparisons must succeed
/// so that NaN is treated like any other invalid argument.
pub fn number(
  option : String,
  value : String,
  low : Double,
  high : Double,
  allow_separators~ : Bool = false,
) -> Double raise Usage {
  let message = "\{option} needs a value in [\{low}, \{high}]"
  // Preserve the original develop controls' syntax. The separate Node
  // parsers for burst, denoise and convert only accept ungrouped decimals.
  guard allow_separators || !value.contains("_") else { raise Usage(message) }
  let n = @string.parse_double(value) catch { _ => raise Usage(message) }
  guard n >= low && n <= high else { raise Usage(message) }
  n
}

///|
fn integer(
  option : String,
  value : String,
  low : Int32,
  high : Int32,
) -> Int32 raise Usage {
  let message = "\{option} needs an integer in [\{low}, \{high}]"
  let n = @string.parse_int(value) catch { _ => raise Usage(message) }
  guard n >= low && n <= high else { raise Usage(message) }
  n
}

///|
pub fn image_index(text : String) -> Int32 raise Usage {
  integer("auxiliary image index", text, 0, 0x7fffffff)
}

///|
pub fn camera_image(layer : @dng.AuxiliaryImage) -> @dng.RawImage raise Usage {
  guard layer.camera_image is Some(raw) else {
    raise Usage("--image requires a reduced RAW or enhanced image")
  }
  raw
}

///|
/// Parsed before opening the file so a bad option never triggers a decode.
/// The CLI can load the requested layers by range, while in-memory hosts
/// use the same render function with bytes they already hold.
pub struct Plan {
  image : Int32?
  mask : Int32?
  selected : String?
  // Keep the optional PPM header separate so the CLI can stream both parts.
  encode : (@dng.RawImage, @dng.AuxiliaryImage?, Ref[Bool]) -> (Bytes, Bytes?) raise
}

///|
pub(all) enum Command {
  Develop(Plan)
  Recipe(String, @output.HdrOptions?)
}

///|
pub fn plan(
  output : String,
  options : ArrayView[String],
) -> Command raise Usage {
  let suffix = output.to_lower()
  let png = suffix.has_suffix(".png")
  let pfm = suffix.has_suffix(".pfm")
  let jpeg = suffix.has_suffix(".jpg") || suffix.has_suffix(".jpeg")
  guard png || pfm || jpeg || suffix.has_suffix(".ppm") else {
    raise Usage("output filename must end in .ppm, .png, .pfm, .jpg or .jpeg")
  }
  let mut ultra = false
  let with_recipe = options.contains("--recipe")
  let mut recipe = None
  let mut rgb_gain_map = false
  let mut quality = 92
  let mut headroom : Double? = None
  let mut scale : Int32? = None
  let mut exposure = 0.0
  let mut brightness = 0.0
  let mut saturation = 1.0
  let mut temperature : Double? = None
  let mut tint = 0.0
  let mut single = false
  let mut selected : String? = None
  let mut layer_index : Int32? = None
  let mut mask_index : Int32? = None
  let mut backdrop : @dng.MaskBackground? = None
  let mut look : Bool? = None
  let mut icc : @dng.IccMode = Off
  let mut lens = true
  let mut hue_sat = true
  let mut profile_gain = true
  let mut highlights = false
  let mut stage : @dng.Stage = SRGB
  let mut tone : @dng.Tone = if pfm { Linear } else { Natural }
  let mut algorithm : @dng.Demosaicer = Bilinear
  let mut bits = 8
  let mut sample = 0
  let mut best_quality = false
  let mut orientation : Int32? = None
  for args = options {
    match args {
      [] => break
      ["--ultra-hdr", .. rest] => {
        ultra = true
        continue rest
      }
      ["--rgb-gain-map", .. rest] => {
        rgb_gain_map = true
        continue rest
      }
      ["--recipe", file, .. rest] if recipe is None &&
        !file.has_prefix("--") &&
        !file.is_empty() => {
        recipe = Some(file)
        continue rest
      }
      ["--recipe", ..] => raise Usage("expected one --recipe FILE")
      ["--best-quality", .. rest] if !with_recipe => {
        best_quality = true
        continue rest
      }
      [option, value, .. rest] => {
        match option {
          "--headroom" => headroom = Some(number(option, value, 1.01, 32.0))
          "--gain-map-scale" =>
            scale = Some(
              match value {
                "1" => 1
                "2" => 2
                "4" => 4
                "8" => 8
                _ => raise Usage("gain map scale must be 1, 2, 4 or 8")
              },
            )
          _ if with_recipe =>
            raise Usage("only Ultra HDR options can accompany --recipe")
          "--quality" => {
            guard jpeg else { raise Usage("--quality requires JPEG output") }
            quality = integer(option, value, 1, 100)
          }
          "--exposure" =>
            exposure = number(option, value, -16.0, 16.0, allow_separators=true)
          "--brightness" =>
            brightness = number(option, value, -1.0, 1.0, allow_separators=true)
          "--saturation" =>
            saturation = number(option, value, 0.0, 2.0, allow_separators=true)
          "--temperature" =>
            temperature = Some(
              number(option, value, 1667.0, 15000.0, allow_separators=true),
            )
          "--tint" =>
            tint = number(option, value, -150.0, 150.0, allow_separators=true)
          "--camera-profile" => selected = Some(value)
          "--image" => layer_index = Some(image_index(value))
          "--mask" => mask_index = Some(image_index(value))
          "--background" =>
            backdrop = Some(
              match value {
                "transparent" => Transparent
                "black" => Black
                "white" => White
                _ =>
                  raise Usage(
                    "expected transparent, black or white after --background",
                  )
              },
            )
          "--icc" =>
            icc = match value {
              "off" => Off
              "as-shot" => AsShot
              "current" => Current
              _ => raise Usage("expected off, as-shot or current after --icc")
            }
          "--profile" =>
            single = match value {
              "auto" => false
              "single" => true
              _ => raise Usage("expected auto or single after --profile")
            }
          "--look"
          | "--lens"
          | "--hue-sat"
          | "--highlights"
          | "--profile-gain" => {
            let enabled = match value {
              "on" => true
              "off" => false
              _ => raise Usage("expected on or off after \{option}")
            }
            match option {
              "--look" => look = Some(enabled)
              "--lens" => lens = enabled
              "--highlights" => highlights = enabled
              "--profile-gain" => profile_gain = enabled
              _ => hue_sat = enabled
            }
          }
          "--sample" => sample = integer(option, value, 0, 15)
          "--bits" if pfm =>
            raise Usage("PFM always stores 32-bit floats, omit --bits")
          "--bits" =>
            bits = match value {
              "8" => 8
              "16" => 16
              _ => raise Usage("expected 8 or 16 after --bits")
            }
          "--orientation" => orientation = Some(integer(option, value, 1, 8))
          "--stage" =>
            stage = match value {
              "sensor" => Sensor
              "demosaic" => Demosaic
              "balanced" => Balanced
              "srgb" => SRGB
              _ => raise Usage("unknown stage '\{value}'")
            }
          "--algorithm" =>
            algorithm = match value {
              "bilinear" => Bilinear
              "malvar" => Malvar
              "ahd" => AHD
              _ => raise Usage("unknown demosaicing algorithm '\{value}'")
            }
          "--tone" =>
            tone = match value {
              "natural" => Natural
              "clip" => Clip
              "linear" => Linear
              _ => raise Usage("unknown tone '\{value}'")
            }
          _ => raise Usage("unknown option '\{option}'")
        }
        continue rest
      }
      [option] => raise Usage("missing value for '\{option}'")
    }
  }
  guard !ultra || jpeg else { raise Usage("--ultra-hdr requires JPEG output") }
  guard ultra || (headroom is None && scale is None && !rgb_gain_map) else {
    raise Usage(
      "--headroom, --gain-map-scale and --rgb-gain-map require --ultra-hdr",
    )
  }
  if recipe is Some(file) {
    return Recipe(
      file,
      if ultra {
        Some({ headroom, scale, rgb_gain_map, })
      } else {
        None
      },
    )
  }
  guard !jpeg || (stage == SRGB && bits == 8 && tone != Linear) else {
    raise Usage("JPEG requires 8-bit sRGB with natural or clip tone")
  }
  guard !ultra || (mask_index is None && icc == Off) else {
    raise Usage("Ultra HDR requires DNG color without a mask")
  }
  guard !pfm || tone == Linear else { raise Usage("PFM requires linear tone") }
  guard icc == Off || selected is None else {
    raise Usage("choose either --icc or --camera-profile")
  }
  guard mask_index is Some(_) || backdrop is None else {
    raise Usage("--background requires --mask")
  }
  let background = backdrop.unwrap_or(Transparent)
  guard mask_index is None || !pfm else {
    raise Usage("PFM does not support masks")
  }
  guard mask_index is None || png || background != Transparent else {
    raise Usage(
      "transparent output requires PNG, or set --background black or white",
    )
  }
  let settings : @dng.DevelopSettings = {
    exposure,
    brightness,
    saturation,
    temperature,
    tint,
    single,
    hue_sat,
    profile_gain,
    look,
    icc,
    highlights,
    lens,
    stage,
    algorithm,
    orientation,
    sample,
    best_quality,
  }
  fn encode(
    raw : @dng.RawImage,
    mask : @dng.AuxiliaryImage?,
    omitted_gain : Ref[Bool],
  ) -> (Bytes, Bytes?) raise {
    let samples = if raw.meta.bayer == NoCFA {
      1
    } else {
      raw.meta.samples_per_pixel
    }
    guard sample < samples else {
      raise Usage(
        "--sample needs an integer in [0, \{samples - 1}] for this image",
      )
    }
    let linear = if pfm || ultra {
      let source = if ultra && selected is None {
        @hdr.hdr_profile(raw)
      } else {
        raw
      }
      let profile = source.meta.camera_profiles[source.meta.selected_profile]
      let scene = source.develop_float_with(
        if look is None && ultra && profile.hdr {
          { ..settings, look: Some(true), }
        } else {
          settings
        },
      )
      if pfm {
        return (scene.pfm(), None)
      }
      Some(scene)
    } else {
      None
    }
    let image = raw.develop_with(settings, mask?, background~, tone~, bits~)
    if jpeg {
      guard image.width.max(image.height) <= @recipe.JPEG_MAX_SIDE else {
        raise Usage(@recipe.JPEG_SIZE_ERROR)
      }
      (
        @hdr.jpeg(
          image,
          linear?,
          quality~,
          headroom?,
          scale?,
          rgb_gain_map~,
          omitted_gain~,
        ),
        None,
      )
    } else if png {
      (image.png(), None)
    } else {
      (image.pixels, Some(image.ppm_header()))
    }
  }
  Develop({ image: layer_index, mask: mask_index, selected, encode, })
}
