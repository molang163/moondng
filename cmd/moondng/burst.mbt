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
  let paths = []
  for rest = args {
    match rest {
      [] => break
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
  let plan = @burst.prepare(frames, reference?)
  let raw = plan.finish(plan.rows(y=0, height=plan.height))
  let m = raw.meta
  save(
    output,
    if png {
      raw.develop(exposure~).png()
    } else if dng {
      let source = read_input(paths[plan.reference], bytes => bytes, (_, _) => {
        raise Usage("burst DNG output requires a reference file up to 512 MiB")
      })
      plan.dng(source, raw.samples)
    } else {
      raw.to_le_bytes()
    },
  )
  let report : Json = {
    "reference": plan.reference,
    "aligned": plan.aligned,
    "used": ToJson::to_json(plan.alignments.map(a => a.usable)),
    "motion": ToJson::to_json(plan.alignments.map(a => a.global)),
    "width": m.width,
    "height": m.height,
    "white": m.white,
    "black": ToJson::to_json(m.black),
    "noise_profile": ToJson::to_json(m.hints.noise_profile),
  }
  println(report.stringify())
}
