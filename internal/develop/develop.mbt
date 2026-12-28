// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
pub suberror Usage {
  Usage(String)
}

///|
pub fn select_profile(
  raw : @dng.RawImage,
  value : String,
) -> @dng.RawImage raise {
  let mut found = -1
  for i, profile in raw.meta.camera_profiles {
    if !value.is_empty() && profile.name == value {
      guard found == -1 else {
        raise Usage("duplicate camera profile name, use an index")
      }
      found = i
    }
  }
  let index = if found >= 0 {
    found
  } else {
    @string.parse_int(value) catch {
      _ => raise Usage("unknown camera profile '\{value}'")
    }
  }
  raw.with_profile(index)
}

///|
pub fn image_index(text : String) -> Int32 raise Usage {
  let i = @string.parse_int(text) catch {
    _ => raise Usage("expected a zero-based auxiliary image index")
  }
  guard i >= 0 else { raise Usage("auxiliary image index must be nonnegative") }
  i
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
  encode : (@dng.RawImage, @dng.AuxiliaryImage?) -> (Bytes, Bytes?) raise
}

///|
pub fn plan(output : String, options : ArrayView[String]) -> Plan raise Usage {
  let suffix = output.to_lower()
  let png = suffix.has_suffix(".png")
  let pfm = suffix.has_suffix(".pfm")
  let jpeg = suffix.has_suffix(".jpg") || suffix.has_suffix(".jpeg")
  guard png || pfm || jpeg || suffix.has_suffix(".ppm") else {
    raise Usage("output filename must end in .ppm, .png, .pfm, .jpg or .jpeg")
  }
  let mut ultra = false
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
      ["--best-quality", .. rest] => {
        best_quality = true
        continue rest
      }
      [option, value, .. rest] => {
        match option {
          "--quality" => {
            guard jpeg else { raise Usage("--quality requires JPEG output") }
            quality = @string.parse_int(value) catch {
              _ => raise Usage("expected an integer after --quality")
            }
            guard quality >= 1 && quality <= 100 else {
              raise Usage("JPEG quality must be between 1 and 100")
            }
          }
          "--headroom" => {
            let n = @string.parse_double(value) catch {
              _ => raise Usage("expected a number after --headroom")
            }
            guard n >= 1.01 && n <= 32.0 else {
              raise Usage("headroom must be between 1.01 and 32")
            }
            headroom = Some(n)
          }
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
          "--exposure"
          | "--brightness"
          | "--saturation"
          | "--temperature"
          | "--tint" => {
            let number = @string.parse_double(value) catch {
              _ => raise Usage("expected a number after \{option}")
            }
            match option {
              "--exposure" => exposure = number
              "--brightness" => brightness = number
              "--saturation" => saturation = number
              "--temperature" => temperature = Some(number)
              _ => tint = number
            }
          }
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
          "--sample" =>
            sample = @string.parse_int(value) catch {
              _ => raise Usage("expected a sample index after --sample")
            }
          "--bits" if pfm =>
            raise Usage("PFM always stores 32-bit floats, omit --bits")
          "--bits" =>
            bits = match value {
              "8" => 8
              "16" => 16
              _ => raise Usage("expected 8 or 16 after --bits")
            }
          "--orientation" => {
            let n = @string.parse_int(value) catch {
              _ => raise Usage("expected 1 to 8 after --orientation")
            }
            guard 1 <= n && n <= 8 else {
              raise Usage("expected 1 to 8 after --orientation")
            }
            orientation = Some(n)
          }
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
  fn encode(
    raw : @dng.RawImage,
    mask : @dng.AuxiliaryImage?,
  ) -> (Bytes, Bytes?) raise {
    let linear = if pfm || ultra {
      let source = if ultra && selected is None {
        @hdr.hdr_profile(raw)
      } else {
        raw
      }
      let profile = source.meta.camera_profiles[source.meta.selected_profile]
      let scene = source.develop_float(
        sample~,
        best_quality~,
        exposure~,
        brightness~,
        saturation~,
        temperature?,
        tint~,
        single~,
        lens~,
        hue_sat~,
        profile_gain~,
        highlights~,
        stage~,
        algorithm~,
        look=look.unwrap_or(ultra && profile.hdr),
        icc~,
        orientation?,
      )
      if pfm {
        return (scene.pfm(), None)
      }
      Some(scene)
    } else {
      None
    }
    let image = raw.develop(
      mask?,
      background~,
      sample~,
      best_quality~,
      exposure~,
      brightness~,
      saturation~,
      temperature?,
      tint~,
      single~,
      lens~,
      hue_sat~,
      profile_gain~,
      highlights~,
      stage~,
      algorithm~,
      look?,
      icc~,
      orientation?,
      tone~,
      bits~,
    )
    if jpeg {
      (
        @hdr.jpeg(image, linear?, quality~, headroom?, scale?, rgb_gain_map~),
        None,
      )
    } else if png {
      (image.png(), None)
    } else {
      (image.pixels, Some(image.ppm_header()))
    }
  }
  { image: layer_index, mask: mask_index, selected, encode, }
}
