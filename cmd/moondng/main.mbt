// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
let help =
  #|moondng — read and write CFA and LinearRaw DNG files
  #|
  #|  moondng info INPUT.dng
  #|  moondng check INPUT.dng   (compatibility and image digests, exit 1 on issues or mismatch)
  #|  moondng verify INPUT.dng  (fails for a mismatch or no stored digests)
  #|  moondng camera-look INPUT.dng  (print edits matching the camera preview or null)
  #|  moondng convert INPUT.dng OUTPUT.dng [--compression auto|jpeg|jxl|deflate|none | --lossy [--distance N]] [--recipe FILE.json]
  #|    auto keeps compressed images where possible. jpeg and jxl re-encode losslessly.
  #|    --lossy uses auto for known lossy images. Otherwise it uses Bayer/gray at 0.2
  #|    or RGB at 0.5 only if smaller than auto. Unsupported layouts use auto.
  #|    --distance 0.1..3 forces lossy encoding. A recipe replaces rendered previews.
  #|  moondng recipe INPUT.dng   (print the embedded moondng JSON recipe or null)
  #|  moondng original INPUT.dng OUTPUT [--part raw|resource|thm|thm-resource]
  #|  moondng tags INPUT.dng
  #|  moondng tag INPUT.dng DIRECTORY TAG OUTPUT
  #|    Use a directory and decimal tag number from tags, e.g. ifd0 700 for XMP.
  #|  moondng export-profile INPUT.dng OUTPUT.dcp [--camera-profile NAME|INDEX]
  #|  moondng denoise INPUT.dng OUTPUT.dng [--strength 0..1]
  #|  moondng burst INPUT.dng ... OUTPUT.dng|OUTPUT.png|OUTPUT.raw [--bracket] [--reference FILE] [--exposure EV]
  #|    Merge up to 15 equal-exposure Bayer frames. Use an input path or unique filename as the reference (default auto).
  #|    --bracket merges different exposures into a Float32 mosaic using a shortest reference.
  #|    --exposure affects PNG development only. RAW levels and shifts are printed as JSON.
  #|  moondng raw INPUT.dng OUTPUT.raw [--linearized]
  #|  moondng batch INPUT_DIR OUTPUT_DIR --recipe SETTINGS.moondng.json
  #|    Apply the studio edits to each DNG in INPUT_DIR, without descending into subfolders.
  #|    The recipe selects JPEG, PNG or PPM, size, quality and bit depth.
  #|  moondng extract INPUT.dng INDEX|preview OUTPUT.raw|OUTPUT.png|OUTPUT.ppm [options]
  #|    --align       Map a mask or depth image to the developed crop
  #|    --bits 8|16   Image output only. Use --orientation 1 for stored axes.
  #|  moondng develop INPUT.dng OUTPUT.png|OUTPUT.ppm|OUTPUT.pfm|OUTPUT.jpg [options]
  #|  --recipe FILE   Apply a studio recipe or edit JSON. Match the saved format.
  #|    Only --ultra-hdr and its three options below may accompany a recipe.
  #|    HDR needs JPEG output and keeps the recipe's size, quality and sampling.
  #|    PNG and PPM recipes cannot switch to JPEG. Use --ultra-hdr --rgb-gain-map
  #|    to match a studio HDR export with the same JPEG recipe.
  #|  --quality N     JPEG quality, 1 to 100 (default 92)
  #|  --ultra-hdr     Include a gain map in an sRGB JPEG (.jpg or .jpeg)
  #|  --headroom N    HDR peak as a multiple of SDR white, 1.01 to 32 (default 4)
  #|  --gain-map-scale N   Divide both dimensions by 1, 2, 4 (default) or 8
  #|  --rgb-gain-map  Repeat the gain in RGB for viewers without grayscale texture support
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
  #|  --camera-profile NAME  Embedded name, zero-based index or external FILE.dcp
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
async fn[A, E : Error] read_input(
  path : String,
  small : (Bytes) -> A raise E,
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
      raise FileError("input exceeds the 512 MiB CLI limit")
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
  warn_precision(read_input(path, @dng.decode, @dng.decode_at))
}

///|
async fn warn_precision(raw : @dng.RawImage) -> @dng.RawImage {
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
async fn save(path : String, data : Bytes, header? : Bytes) -> Unit {
  save_with(path, file => {
    if header is Some(prefix) {
      file.write(prefix)
    }
    file.write(data)
  })
}

///|
async fn[T] save_with(
  path : String,
  write : async (@fs.File) -> T,
  mode~ : @fs.Mode = WriteOnly,
  publish~ : (T) -> Bool = _ => true,
) -> T {
  // Only publish a complete file. Don't unlink the destination on failure:
  // it might belong to another process that won the race to write it.
  guard @env.rand(12) is Some(id) else {
    raise FileError("cannot create a temporary file for '\{path}'")
  }
  let dir = @path.Path(path).dirname()
  let tmp = "\{dir}\{@path.sep}.moondng-\{@hex.encode(id)}.tmp"
  let file = @fs.open(tmp, mode~, create_mode=CreateNew) catch {
    err => raise FileError("cannot open output for '\{path}': \{err}")
  }
  try {
    let result = {
      defer file.close()
      write(file)
    }
    if publish(result) {
      @fs.rename(tmp, path, replace=false)
    } else {
      @fs.remove(tmp)
    }
    result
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
async fn save_image(path : String, image : @dng.Image, png : Bool) -> Unit {
  if png {
    save(path, image.png())
  } else {
    save(path, image.pixels, header=image.ppm_header())
  }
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
  let index = if id == "preview" {
    None
  } else {
    Some(@develop.image_index(id))
  }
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
  save_image(output, image, png)
}

///|
async fn develop(
  path : String,
  output : String,
  options : ArrayView[String],
) -> Unit {
  let omitted_gain = Ref(false)
  match @develop.plan(output, options) {
    Recipe(file, hdr) =>
      apply_recipe(
        read_recipe(file, output~),
        path,
        output,
        hdr?,
        omitted_gain~,
      )
    Develop(plan) => {
      let raw = read_for_develop(path, plan.image, plan.selected)
      let mask = if plan.mask is Some(i) {
        Some(read_layer(path, Some(i)))
      } else {
        None
      }
      let (data, header) = (plan.encode)(raw, mask, omitted_gain)
      save(output, data, header?)
    }
  }
  if omitted_gain.val {
    @stdio.stderr.text.write(
      "moondng: no HDR highlights to store, saved a standard JPEG\n",
    )
  }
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
        _ => raise Usage("TIFF tag must be 0 to 65535")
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
    ["camera-look", path] => {
      let data = read_input(path, bytes => bytes, (_, _) => {
        raise FileError("camera-look input exceeds the 512 MiB CLI limit")
      })
      let raw = warn_precision(@dng.decode(data))
      match @output.camera_look(raw, data) {
        Some(edits) => write_line(edits.to_json().stringify())
        None => write_line("null")
      }
    }
    ["recipe", path] => {
      let edits = read_input(path, @write.read_recipe, (_, _) => {
        raise FileError("recipe input exceeds the 512 MiB CLI limit")
      })
      write_line(
        match edits {
          Some((e, sampling)) => @recipe.stored(e, sampling).stringify()
          None => "null"
        },
      )
    }
    ["export-profile", path, output, .. args] =>
      export_profile(path, output, args)
    ["denoise", path, output, .. args] => denoise(path, output, args)
    ["burst", .. args] => burst(args)
    ["convert", path, output, .. opts] => convert(path, output, opts)
    ["batch", source, output, "--recipe", recipe] if !recipe.has_prefix("--") &&
      !recipe.is_empty() => batch(source, output, recipe)
    ["batch", ..] =>
      raise Usage("batch expects INPUT_DIR OUTPUT_DIR --recipe FILE")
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
    Usage(message) | @develop.Usage(message) | @hdr.InvalidOption(message) => {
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
