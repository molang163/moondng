// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
async fn convert(
  path : String,
  output : String,
  opts : ArrayView[String],
) -> Unit {
  guard !output.is_empty() && !output.has_prefix("--") else {
    raise Usage("convert expects an output path before options")
  }
  let mut mode = None
  let mut recipe = None
  let mut lossy = false
  let mut distance = None
  for i = 0; i < opts.length(); {
    if opts[i] == "--lossy" && !lossy {
      lossy = true
      continue i + 1
    }
    guard i + 1 < opts.length() &&
      !opts[i + 1].has_prefix("--") &&
      !opts[i + 1].is_empty() else {
      raise Usage("missing convert option value")
    }
    match opts[i] {
      "--compression" if mode is None => mode = Some(opts[i + 1])
      "--distance" if distance is None =>
        distance = Some(@develop.number("--distance", opts[i + 1], 0.1, 3.0))
      "--recipe" if recipe is None => recipe = Some(opts[i + 1])
      _ => raise Usage("unknown or repeated convert option: \{opts[i]}")
    }
    continue i + 2
  }
  if mode is Some(_) && (lossy || distance is Some(_)) {
    raise Usage("cannot combine --compression with --lossy or --distance")
  }
  let compression : @write.Compression = if distance is Some(d) {
    LossyJPEGXL(d)
  } else if lossy {
    AutoLossyJPEGXL
  } else {
    match mode {
      None | Some("auto") => Auto
      Some("none") => Uncompressed
      Some("jpeg") => LosslessJPEG
      Some("jxl") => LosslessJPEGXL
      Some("deflate") => Deflate
      _ =>
        raise Usage("convert expects --compression auto|jpeg|jxl|deflate|none")
    }
  }
  let (edits, sampling) = match recipe {
    None => (None, @edit.Sampling::default())
    Some(name) => {
      let (controls, view) = read_input(
        name,
        data => {
          @write.parse_recipe(data) catch {
            err => raise Usage("invalid recipe '\{name}': \{err}")
          }
        },
        (_, _) => raise FileError("edit recipe exceeds the 512 MiB CLI limit"),
      )
      (Some(controls), view)
    }
  }
  let source = read_input(path, data => data, (_, _) => {
    raise FileError("convert input exceeds the 512 MiB CLI limit")
  })
  let mut pair = @write.transcode(source, compression~, edits?, sampling~)
  let mut fallback = false
  // Reporting a verified file can fail independently of writing it.
  let size = for ;; {
    let (enc, reader) = pair
    let written = save_with(
      output,
      file => {
        let pixels = file.at(enc.header_size.to_int64())
        while enc.rows_needed() > 0 {
          for chunk in enc.pull(reader) {
            pixels.write(chunk)
          }
        }
        if enc.smaller_lossless() is Some(next) {
          pair = next
          fallback = true
          return None
        }
        let header = enc.finish()
        let size = file.size()
        guard header.length() == enc.header_size && size <= 0x7fffffffL else {
          raise @dng.Unsupported(
            "converted image exceeds the CLI verification limit",
          )
        }
        file.at(0).write(header)
        // Previews and other frames can dwarf the main image. Check them too,
        // then reuse the verified header instead of keeping a second copy.
        let disk = file.at(0)
        for pos = 0; pos < header.length(); {
          let n = (header.length() - pos).min(1024 * 1024)
          guard header[pos:pos + n] == disk.read_exactly(n)[:] else {
            raise @dng.Invalid("DNG header mismatch in block at byte \{pos}")
          }
          continue pos + n
        }
        let check = @write.Verifier::new(
          source,
          header,
          size.to_int(),
          edits?,
          sampling~,
          lossy_jxl?=enc.lossy_distance(),
          kept_original=enc.kept_original(),
        )
        while check.next_range() is Some((offset, count)) {
          check.push(
            if count == 0 {
              b""
            } else {
              file.at(offset.to_int64()).read_exactly(count)
            },
          )
        }
        check.finish()
        Some(size)
      },
      mode=ReadWrite,
      publish=result => result is Some(_),
    )
    if written is Some(size) {
      break size
    }
  }
  if size * 20L > source.length().to_int64() * 21L {
    @stdio.stderr.text.write(
      "moondng: output is more than 5% larger than the input\n",
    )
  }
  if pair.0.preview_rebuilt {
    @stdio.stderr.text.write(
      "moondng: unreadable camera preview, rebuilt from RAW\n",
    )
  }
  if pair.0.lossy_unavailable {
    @stdio.stderr.text.write(
      "moondng: this photo cannot use lossy compression, saved losslessly\n",
    )
  } else if fallback {
    write_line("lossless is smaller here, verified decoding and digest")
  } else if pair.0.kept_original() {
    write_line("kept original compressed image")
  } else if pair.0.lossy_distance() is Some(distance) {
    write_line(
      "lossy JPEG XL distance \{distance}, verified decoding and digest",
    )
  }
  write_line("verified \{source.length()} -> \{size} bytes")
}
