// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
async fn convert(
  path : String,
  output : String,
  opts : ArrayView[String],
) -> Unit {
  let compression : @write.Compression = match opts {
    [] | ["--compression", "auto"] => Auto
    ["--compression", "none"] => Uncompressed
    ["--compression", "jpeg"] => LosslessJPEG
    ["--compression", "deflate"] => Deflate
    _ => raise Usage("convert expects --compression auto|jpeg|deflate|none")
  }
  let source = read_input(path, data => data, (_, _) => {
    raise Usage("convert input exceeds the 512 MiB CLI limit")
  })
  let (enc, reader) = @write.transcode(source, compression~)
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
  @write.verify(source, file.at(0).read_exactly(size.to_int()))
  println("verified \{source.length()} -> \{size} bytes")
}
