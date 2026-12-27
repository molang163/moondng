// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
let help =
  #|moondng — read CFA and LinearRaw DNG files
  #|
  #|  moondng info INPUT.dng
  #|  moondng check INPUT.dng   (compatibility and image digests, exit 1 on issues or mismatch)
  #|  moondng verify INPUT.dng  (fails for a mismatch or no stored digests)
  #|  moondng original INPUT.dng OUTPUT [--part raw|resource|thm|thm-resource]
  #|  moondng tags INPUT.dng
  #|  moondng tag INPUT.dng DIRECTORY TAG OUTPUT
  #|    Use a directory and decimal tag number from tags, e.g. ifd0 700 for XMP.
  #|  moondng raw INPUT.dng OUTPUT.raw [--linearized]
  #|  moondng extract INPUT.dng INDEX|preview OUTPUT.raw|OUTPUT.png|OUTPUT.ppm [options]
  #|    --align       Map a mask or depth image to the developed crop
  #|    --bits 8|16   Image output only. Use --orientation 1 for stored axes.
  #|  moondng develop INPUT.dng OUTPUT.png|OUTPUT.ppm|OUTPUT.pfm|OUTPUT.jpg [options]
  #|  --quality N     JPEG quality, 1 to 100 (default 92)
  #|  --ultra-hdr     Include a gain map in an sRGB JPEG (.jpg or .jpeg)
  #|  --headroom N    HDR peak as a multiple of SDR white, 1.01 to 32 (default 4)
  #|  --gain-map-scale N   Divide both dimensions by 1, 2, 4 (default) or 8
  #|
  #|  --image INDEX   Develop an enhanced image or reduced RAW instead of the main sensor
  #|  --mask INDEX    Use a transparency or semantic mask as alpha
  #|  --background NAME  transparent (PNG default), black or white (PNG/PPM)
  #|
  #|  --exposure EV   Exposure in stops, -16 to 16 (default 0)
  #|  --brightness N  Midtone adjustment, -1 to 1 (default 0)
  #|  --saturation N  Chroma scale, 0 to 2 (default 1)
  #|  --temperature K  Black-body white balance, 1667–15000 K (default as shot)
  #|  --tint N        White balance shift, -150 green to +150 magenta
  #|  --camera-profile NAME  Select an embedded profile by name or zero-based index
  #|  --look on|off   Camera look, curve and RGB tables (auto for SDR display looks and curves)
  #|  --icc NAME      off (default), as-shot or current instead of DNG color
  #|  --profile NAME  auto (interpolate when possible) or single (prefer daylight)
  #|  --lens on|off   Apply optional DNG corrections (default on)
  #|  --highlights on|off   Estimate clipped green in neutral sRGB highlights (default off)
  #|  --profile-gain on|off  Apply local ProfileGainTableMap curves (default on)
  #|  --hue-sat on|off   Use embedded camera hue/saturation maps (default on)
  #|  --bits N        PNG/PPM only, 8 (default) or 16. PFM is linear Float32.
  #|  --orientation N   Override the TIFF orientation (1–8)
  #|  --best-quality  Apply the additional camera BestQualityScale
  #|  --sample N      Zero-based reading at each CFA site (default 0)
  #|  --stage NAME    sensor, demosaic, balanced or srgb (default)
  #|  --algorithm NAME  bilinear (default), malvar or ahd
  #|  --tone NAME     natural (default), clip or linear
  #|
  #|info lists auxiliary images by zero-based index. "preview" chooses the
  #|largest primary rendered preview, then a reduced RAW, never an alternate.
  #|raw and extract to .raw write uncropped little-endian samples, using
  #|uint16 for 8-16 bit unsigned, uint32 for 17-32 bit unsigned, float32 for floats.
  #|Raw export interleaves all samples. Diagnostics show up to three camera planes.
  #|For lossy JPEG, raw exports reconstructed RGB (0–255) before OpcodeList2.
  #|Malvar, AHD and green highlight recovery require Bayer data.
  #|--linearized applies only the DNG lookup table, if present.
  #|Existing files are never overwritten.

///|
priv suberror Usage {
  Usage(String)
}

///|
async fn[A] read_input(
  path : String,
  small : (Bytes) -> A raise @dng.DngError,
  large : async (Int64, async (Int64, Int32) -> Bytes) -> A,
) -> A {
  let file = @fs.open(path, mode=ReadOnly) catch {
    err => raise FileError("cannot open input '\{path}': \{err}")
  }
  defer file.close()
  if file.kind() is Directory {
    raise FileError("cannot read '\{path}': input is a directory")
  }
  let size = file.size() catch {
    err => raise FileError("cannot get size of input '\{path}': \{err}")
  }
  try {
    if size <= 536870912L {
      return small(file.read_exactly(size.to_int()))
    }
    let magic = file.at(0).read_exactly(4)
    guard magic == b"II\x2b\x00" || magic == b"MM\x00\x2b" else {
      raise Usage("input exceeds the 512 MiB CLI limit")
    }
    large(size, (pos, n) => file.at(pos).read_exactly(n))
  } catch {
    @io.ReaderError::TransportError(inner, ..) =>
      raise FileError("cannot read '\{path}': \{inner}")
    @io.ReaderError::UnexpectedEof =>
      raise FileError("cannot read '\{path}': unexpected end of file")
    err => raise err
  }
}

///|
async fn read_photo(path : String) -> @dng.RawImage {
  let raw = read_input(path, @dng.decode, @dng.decode_at)
  if raw.sof3_overrange > 0 {
    @stdio.stderr.text.write(
      "moondng: warning: preserved \{raw.sof3_overrange} LinearRaw codes above SOF3 precision\n",
    )
  }
  raw
}

///|
priv suberror FileError {
  FileError(String)
}

///|
fn write_cause(err : Error) -> Error {
  match err {
    @io.WriterError::TransportError(inner, ..) => inner
    other => other
  }
}

///|
async fn write_line(line : String) -> Unit {
  @stdio.stdout.text.write("\{line}\n") catch {
    err => raise FileError("cannot write standard output: \{write_cause(err)}")
  }
}

///|
async fn save(path : String, data : Bytes) -> Unit {
  // Only publish a complete file. Don't unlink the destination on failure:
  // it might belong to another process that won the race to write it.
  guard @env.rand(12) is Some(id) else {
    raise FileError("cannot create a temporary file for '\{path}'")
  }
  let dir = @path.Path(path).dirname()
  let tmp = "\{dir}\{@path.sep}.moondng-\{@hex.encode(id)}.tmp"
  let file = @fs.open(tmp, mode=WriteOnly, create_mode=CreateNew) catch {
    err => raise FileError("cannot open output for '\{path}': \{err}")
  }
  try {
    {
      defer file.close()
      file.write(data)
    }
    @fs.rename(tmp, path, replace=false)
  } catch {
    err => {
      let cause = write_cause(err)
      @fs.remove(tmp, allow_missing=true) catch {
        cleanup =>
          raise FileError(
            "cannot write '\{path}': \{cause}, cleanup failed: \{cleanup}",
          )
      }
      raise FileError("cannot write '\{path}': \{cause}")
    }
  }
}

///|
fn select_profile(raw : @dng.RawImage, value : String) -> @dng.RawImage raise {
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
fn image_index(text : String) -> Int32 raise Usage {
  let i = @string.parse_int(text) catch {
    _ => raise Usage("expected a zero-based auxiliary image index")
  }
  guard i >= 0 else { raise Usage("auxiliary image index must be nonnegative") }
  i
}

///|
async fn read_layer(path : String, index : Int32?) -> @dng.AuxiliaryImage {
  read_input(path, bytes => @dng.decode_auxiliary(bytes, index?), (size, read) => {
    @dng.decode_auxiliary_at(size, read, index?)
  })
}

///|
async fn extract(
  path : String,
  id : String,
  output : String,
  options : ArrayView[String],
) -> Unit {
  let index = if id == "preview" { None } else { Some(image_index(id)) }
  let suffix = output.to_lower()
  if suffix.has_suffix(".raw") {
    guard options.is_empty() else {
      raise Usage("raw auxiliary export takes no rendering options")
    }
    save(output, read_layer(path, index).data.to_le_bytes())
    return
  }
  let png = suffix.has_suffix(".png")
  guard png || suffix.has_suffix(".ppm") else {
    raise Usage("extract output must end in .raw, .png or .ppm")
  }
  let mut bits = 8
  let mut align = false
  let mut orientation = None
  for args = options {
    match args {
      [] => break
      ["--align", .. rest] => {
        align = true
        continue rest
      }
      ["--bits", value, .. rest] => {
        bits = match value {
          "8" => 8
          "16" => 16
          _ => raise Usage("expected 8 or 16 after --bits")
        }
        continue rest
      }
      ["--orientation", value, .. rest] => {
        let n = @string.parse_int(value) catch {
          _ => raise Usage("expected orientation 1 to 8")
        }
        guard n >= 1 && n <= 8 else {
          raise Usage("expected orientation 1 to 8")
        }
        orientation = Some(n)
        continue rest
      }
      [option, ..] =>
        raise Usage("invalid extract option or missing value '\{option}'")
    }
  }
  let image = read_layer(path, index).develop(bits~, orientation?, align~)
  save(output, if png { image.png() } else { image.ppm() })
}

///|
async fn develop(
  path : String,
  output : String,
  options : ArrayView[String],
) -> Unit {
  let suffix = output.to_lower()
  let png = suffix.has_suffix(".png")
  let pfm = suffix.has_suffix(".pfm")
  let jpeg = suffix.has_suffix(".jpg") || suffix.has_suffix(".jpeg")
  guard png || pfm || jpeg || suffix.has_suffix(".ppm") else {
    raise Usage("output filename must end in .ppm, .png, .pfm, .jpg or .jpeg")
  }
  let mut ultra = false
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
  guard ultra || (headroom is None && scale is None) else {
    raise Usage("--headroom and --gain-map-scale require --ultra-hdr")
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
  let raw = if layer_index is Some(i) {
    guard read_layer(path, Some(i)).camera_image is Some(raw) else {
      raise Usage("--image requires a reduced RAW or enhanced image")
    }
    raw
  } else {
    read_photo(path)
  }
  let raw = if selected is Some(name) { select_profile(raw, name) } else { raw }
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
      save(output, scene.pfm())
      return
    }
    Some(scene)
  } else {
    None
  }
  let mask = if mask_index is Some(i) {
    Some(read_layer(path, Some(i)))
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
  let data = if jpeg {
    @hdr.jpeg(image, linear?, quality~, headroom?, scale?)
  } else if png {
    image.png()
  } else {
    image.ppm()
  }
  save(output, data)
}

///|
async fn run(args : ArrayView[String]) -> Unit {
  match args {
    ["--help"] | ["-h"] => write_line(help)
    ["info", path] => {
      let info = read_input(path, @dng.inspect_dng, @dng.inspect_dng_at)
      write_line(info.info_json().stringify(indent=2))
    }
    ["check", path] => {
      let (report, checks) = read_input(path, @dng.check_dng, @dng.check_dng_at)
      let mismatch = checks.any(c => !c.matches)
      let status = if checks.is_empty() {
        "absent"
      } else if mismatch {
        "mismatch"
      } else {
        "match"
      }
      let json = ToJson::to_json(report)
      if json is Object(fields) {
        fields["image_digest"] = {
          "status": status,
          "checks": ToJson::to_json(checks),
        }
      }
      write_line(json.stringify(indent=2))
      if mismatch {
        @stdio.stderr.text.write("moondng: image digest mismatch\n")
      }
      if !report.issues.is_empty() {
        @stdio.stderr.text.write("moondng: DNG compatibility issues found\n")
      }
      if mismatch || !report.issues.is_empty() {
        @env.exit(1)
      }
    }
    ["verify", path] => {
      let checks = read_input(path, @dng.verify_digests, @dng.verify_digests_at)
      write_line(ToJson::to_json(checks).stringify(indent=2))
      if checks.is_empty() || checks.any(c => !c.matches) {
        let reason = if checks.is_empty() {
          "no stored digests"
        } else {
          "digest mismatch"
        }
        @stdio.stderr.text.write("moondng: \{reason}\n")
        @env.exit(1)
      }
    }
    ["original", path, output, .. opts] => {
      let part = match opts {
        [] => "raw"
        ["--part", "raw" | "resource" | "thm" | "thm-resource" as name] => name
        _ => raise Usage("expected --part raw, resource, thm or thm-resource")
      }
      let archive = read_input(
        path, @dng.embedded_original, @dng.embedded_original_at,
      )
      let bytes = match part {
        "resource" => archive.resource
        "thm" => archive.thm
        "thm-resource" => archive.thm_resource
        _ => archive.raw
      }
      guard !bytes.is_empty() else { raise Usage("missing embedded file part") }
      save(output, bytes)
    }
    ["tags", path] => {
      let tags = read_input(path, @dng.list_tags, @dng.list_tags_at)
      write_line(ToJson::to_json(tags).stringify(indent=2))
    }
    ["tag", path, dir, number, output] => {
      let tag = @string.parse_int(number) catch {
        _ => raise Usage("expected a numeric TIFF tag")
      }
      guard tag >= 0 && tag <= 65535 else {
        raise Usage("TIFF tag must be 0 to 65535")
      }
      let data = read_input(path, bytes => @dng.tag_bytes(bytes, dir, tag), (
        size,
        read,
      ) => @dng.tag_bytes_at(size, read, dir, tag))
      save(output, data)
    }
    ["develop", path, output, .. opts] => develop(path, output, opts)
    ["extract", path, id, output, .. opts] => extract(path, id, output, opts)
    ["raw", path, output, .. opts] if opts is [] || opts is ["--linearized"] => {
      guard output != "--linearized" else {
        raise Usage("raw expects an output path before --linearized")
      }
      let raw = read_photo(path)
      save(output, raw.to_le_bytes(linearized=!opts.is_empty()))
    }
    _ => {
      @stdio.stderr.text.write("\{help}\n")
      @env.exit(2)
    }
  }
}

///|
async fn main {
  run(@env.args()[1:]) catch {
    Usage(message) | @hdr.InvalidOption(message) => {
      @stdio.stderr.text.write("moondng: \{message}\n")
      @env.exit(2)
    }
    FileError(message) => {
      @stdio.stderr.text.write("moondng: \{message}\n")
      @env.exit(1)
    }
    e => {
      @stdio.stderr.text.write("moondng: \{e}\n")
      @env.exit(1)
    }
  }
}
