// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
async fn convert(
  path : String,
  output : String,
  opts : ArrayView[String],
) -> Unit {
  let mut mode = None
  let mut recipe = None
  for i = 0; i < opts.length(); i = i + 2 {
    guard i + 1 < opts.length() else {
      raise Usage("missing convert option value")
    }
    match opts[i] {
      "--compression" if mode is None => mode = Some(opts[i + 1])
      "--edits" if recipe is None => recipe = Some(opts[i + 1])
      _ => raise Usage("unknown or repeated convert option: \{opts[i]}")
    }
  }
  let compression : @write.Compression = match mode {
    None | Some("auto") => Auto
    Some("none") => Uncompressed
    Some("jpeg") => LosslessJPEG
    Some("jxl") => LosslessJPEGXL
    Some("deflate") => Deflate
    _ => raise Usage("convert expects --compression auto|jpeg|jxl|deflate|none")
  }
  let edits = match recipe {
    None => None
    Some(name) =>
      Some(
        read_input(name, @write.parse_edits, (_, _) => {
          raise Usage("edit recipe exceeds the 512 MiB CLI limit")
        }),
      )
  }
  let source = read_input(path, data => data, (_, _) => {
    raise Usage("convert input exceeds the 512 MiB CLI limit")
  })
  let (enc, reader) = @write.transcode(source, compression~, edits?)
  let file = @fs.open(output, mode=ReadWrite, create_mode=CreateNew)
  errdefer @fs.remove(output, allow_missing=true)
  defer file.close()
  let pixels = file.at(enc.header_size.to_int64())
  while enc.rows_needed() > 0 {
    for chunk in enc.push(reader.read(enc.rows_needed())) {
      pixels.write(chunk)
    }
  }
  let header = enc.finish()
  let size = file.size()
  guard header.length() == enc.header_size && size <= 0x7fffffffL else {
    raise @dng.Unsupported("converted image exceeds the CLI verification limit")
  }
  file.at(0).write(header)
  let check = @write.Verifier::new(
    source,
    file.at(0).read_exactly(enc.header_size),
    size.to_int(),
    edits?,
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
  println("verified \{source.length()} -> \{size} bytes")
}
