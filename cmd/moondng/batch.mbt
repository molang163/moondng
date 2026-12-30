// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Render one photograph at a time. The output file receives the same
/// header and ordered strips as the studio download, without a full raster.
async fn apply_recipe(
  settings : @recipe.Settings,
  source : String,
  target : String,
  hdr? : @output.HdrOptions,
  omitted_gain? : Ref[Bool],
) -> Unit {
  if @fs.exists(target) {
    raise FileError("output already exists: '\{target}'")
  }
  let raw = read_photo(source)
  let (header, count, encode) = @output.encoded_strips(
    raw,
    settings,
    hdr?,
    omitted_gain?,
  )
  save_with(target, file => {
    file.write(header)
    for index in 0..<count {
      file.write(encode(index))
    }
  })
}

///|
async fn read_recipe(recipe : String, output? : String) -> @recipe.Settings {
  let data = @fs.read_binary(recipe) catch {
    err => raise FileError("cannot read recipe '\{recipe}': \{err}")
  }
  let text = @recipe.decode(data) catch {
    _ =>
      raise Usage(
        "invalid recipe '\{recipe}': expected UTF-8 or UTF-16 with a BOM",
      )
  }
  match @recipe.Settings::parse(text, output?) {
    Ok(value) => value
    Err(message) => raise Usage("invalid recipe '\{recipe}': \{message}")
  }
}

///|
async fn batch(source : String, output : String, recipe : String) -> Unit {
  let settings = read_recipe(recipe)
  let names = @fs.readdir(source, include_hidden=false) catch {
    err => raise FileError("cannot list '\{source}': \{err}")
  }
  names.sort_by(String::lexical_compare)
  let mut count = 0
  let mut failed = 0
  for name in names {
    if !name.to_lower().has_suffix(".dng") {
      continue
    }
    let path = @path.Path(source).join(@path.Path(name)).to_string()
    // If stat fails (e.g. a broken symlink), the normal open below will
    // report it for just this input, without losing the rest of the batch.
    let kind = @fs.kind(path) catch { _ => Unknown }
    if !(kind is (Regular | Unknown)) {
      continue
    }
    if count == 0 {
      @fs.mkdir(output, recursive=true, allow_existing=true) catch {
        err => raise FileError("cannot create directory '\{output}': \{err}")
      }
    }
    count += 1
    let stem = name[:name.length() - 4]
    let target = @path.Path(output)
      .join(@path.Path("\{stem}.\{settings.format}"))
      .to_string()
    apply_recipe(settings, path, target) catch {
      err => {
        let reason = match err {
          FileError(message) | Usage(message) | Failure(message) => message
          other => "\{other}"
        }
        @stdio.stderr.text.write("moondng: \{name}: \{reason}\n")
        failed += 1
        continue
      }
    }
    write_line(target)
  }
  if count == 0 {
    raise FileError("no DNG files in '\{source}'")
  }
  if failed > 0 {
    raise FileError("batch failed for \{failed} of \{count} photos")
  }
}
