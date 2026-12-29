// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn reference_frame(paths : Array[String], name : String) -> Int32 raise Usage {
  let mut found = -1
  for i, path in paths {
    if path == name || @path.Path(path).basename() == name {
      guard found < 0 else {
        raise Usage("ambiguous --reference '\{name}', give the full input path")
      }
      found = i
    }
  }
  guard found >= 0 else { raise Usage("--reference must name an input file") }
  found
}

///|
async fn burst(args : ArrayView[String]) -> Unit {
  let mut selected = None
  let mut exposure = None
  let mut bracket = false
  let paths = []
  for rest = args {
    match rest {
      [] => break
      ["--bracket", .. tail] => {
        guard !bracket else { raise Usage("duplicate --bracket") }
        bracket = true
        continue tail
      }
      ["--reference", name, .. tail] if !name.has_prefix("--") &&
        !name.is_empty() => {
        guard selected is None else { raise Usage("duplicate --reference") }
        selected = Some(name)
        continue tail
      }
      ["--exposure", ev, .. tail] => {
        guard exposure is None else { raise Usage("duplicate --exposure") }
        let value = @string.parse_double(ev) catch {
          _ => raise Usage("expected a number after --exposure")
        }
        guard value >= -16.0 && value <= 16.0 else {
          raise Usage("--exposure must be between -16 and 16")
        }
        exposure = Some(value)
        continue tail
      }
      [path, .. tail] => {
        guard !path.has_prefix("--") else {
          raise Usage("invalid burst option or missing value '\{path}'")
        }
        paths.push(path)
        continue tail
      }
    }
  }
  guard paths.pop() is Some(output) &&
    paths.length() >= 1 &&
    paths.length() <= 15 else {
    raise Usage("expected 1 to 15 input files followed by an output path")
  }
  let suffix = output.to_lower()
  let png = suffix.has_suffix(".png")
  let dng = suffix.has_suffix(".dng")
  guard png || dng || suffix.has_suffix(".raw") else {
    raise Usage("burst output must end in .dng, .png or .raw")
  }
  guard png || exposure is None else {
    raise Usage("--exposure requires PNG output")
  }
  let reference = match selected {
    Some(name) => Some(reference_frame(paths, name))
    None => None
  }
  if @fs.exists(output) {
    raise FileError(
      "output '\{output}' already exists, put a new output path after the input files",
    )
  }
  let frames = []
  for path in paths {
    frames.push(read_photo(path))
  }
  fn render(raw : @dng.RawImage) -> Bytes raise @dng.DngError {
    if png {
      raw.develop(exposure=exposure.unwrap_or(0.0)).png()
    } else {
      raw.to_le_bytes()
    }
  }
  let (bytes, info, index) = if bracket {
    let result = @burst.bracket(frames, reference?)
    let bytes = if dng {
      result.dng(burst_source(paths[result.reference]))
    } else {
      render(result.raw)
    }
    (bytes, result.report(), result.reference)
  } else {
    let plan = @burst.prepare(frames, reference?)
    let raw = plan.finish(plan.rows(y=0, height=plan.height))
    let bytes = if dng {
      plan.dng(burst_source(paths[plan.reference]), raw.samples)
    } else {
      render(raw)
    }
    (bytes, plan.report(raw), plan.reference)
  }
  save(output, bytes)
  if info is Object(report) {
    report["reference"] = Json::string(
      @path.Path(paths[index]).basename().to_owned(),
    )
  }
  write_line(info.stringify())
}

///|
async fn burst_source(path : String) -> Bytes {
  read_input(path, bytes => bytes, (_, _) => {
    raise Usage("burst DNG output requires a reference file up to 512 MiB")
  })
}

///|
async fn denoise(
  path : String,
  output : String,
  args : ArrayView[String],
) -> Unit {
  guard output.to_lower().has_suffix(".dng") else {
    raise Usage("denoise output must end in .dng")
  }
  let strength = match args {
    [] => 1.0
    ["--strength", value] => {
      let amount = @string.parse_double(value) catch {
        _ => raise Usage("--strength needs a value in [0, 1]")
      }
      guard amount >= 0.0 && amount <= 1.0 else {
        raise Usage("--strength needs a value in [0, 1]")
      }
      amount
    }
    ["--strength"] => raise Usage("--strength needs a value in [0, 1]")
    _ => raise Usage("denoise expects INPUT.dng OUTPUT.dng [--strength 0..1]")
  }
  let result = read_input(path, bytes => @burst.denoise_dng(bytes, strength~), (
    _,
    _,
  ) => raise Usage("denoise input exceeds the 512 MiB CLI limit"))
  save(output, result)
}
