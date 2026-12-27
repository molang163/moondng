// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
async fn burst(output : String, args : ArrayView[String]) -> Unit {
  let suffix = output.to_lower()
  let png = suffix.has_suffix(".png")
  let dng = suffix.has_suffix(".dng")
  guard png || dng || suffix.has_suffix(".raw") else {
    raise Usage("burst output must end in .dng, .png or .raw")
  }
  let mut reference = None
  let mut exposure = 0.0
  let mut bracket = false
  let paths = []
  for rest = args {
    match rest {
      [] => break
      ["--bracket", .. tail] => {
        bracket = true
        continue tail
      }
      ["--reference", n, .. tail] => {
        reference = Some(
          @string.parse_int(n) catch {
            _ =>
              raise Usage(
                "expected a zero-based frame number after --reference",
              )
          },
        )
        continue tail
      }
      ["--exposure", ev, .. tail] => {
        guard png else { raise Usage("--exposure requires PNG output") }
        exposure = @string.parse_double(ev) catch {
          _ => raise Usage("expected a number after --exposure")
        }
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
  guard paths.length() >= 1 && paths.length() <= 15 else {
    raise Usage("expected 1 to 15 input files")
  }
  if reference is Some(i) && (i < 0 || i >= paths.length()) {
    raise Usage("burst reference index out of range")
  }
  let frames = []
  for path in paths {
    frames.push(read_photo(path))
  }
  fn render(raw : @dng.RawImage) -> Bytes raise @dng.DngError {
    if png {
      raw.develop(exposure~).png()
    } else {
      raw.to_le_bytes()
    }
  }
  let (bytes, info) = if bracket {
    let result = @burst.bracket(frames, reference?)
    let bytes = if dng {
      result.dng(burst_source(paths[result.reference]))
    } else {
      render(result.raw)
    }
    (bytes, result.report())
  } else {
    let plan = @burst.prepare(frames, reference?)
    let raw = plan.finish(plan.rows(y=0, height=plan.height))
    let bytes = if dng {
      plan.dng(burst_source(paths[plan.reference]), raw.samples)
    } else {
      render(raw)
    }
    (bytes, plan.report(raw))
  }
  save(output, bytes)
  println(info.stringify())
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
    ["--strength", value] =>
      @string.parse_double(value) catch {
        _ => raise Usage("expected a number after --strength")
      }
    _ => raise Usage("denoise expects INPUT.dng OUTPUT.dng [--strength 0..1]")
  }
  let result = read_input(path, bytes => @burst.denoise_dng(bytes, strength~), (
    _,
    _,
  ) => raise Usage("denoise input exceeds the 512 MiB CLI limit"))
  save(output, result)
}
