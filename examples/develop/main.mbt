// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// adjust returns packed RGB8. A binary PPM only needs a header before it.
fn thumbnail(photo : @dng.RawImage) -> Bytes raise {
  guard photo.develop(preview_edge=320).preview is Some(view) else {
    fail("missing edit preview")
  }
  let ppm = @buffer.Buffer()
  ppm.write_string_utf8("P6\n\{view.width} \{view.height}\n255\n")
  ppm.write_bytesview(view.adjust(exposure=-0.5))
  ppm.to_bytes()
}

///|
async fn main {
  try {
    match @env.args()[1:] {
      ["--thumb", input, output] => {
        let photo = @dng.decode(@fs.read_binary(input))
        @fs.write_binary(output, thumbnail(photo), create_mode=CreateNew)
        println("\{photo.meta.model}  thumbnail -> \{output}")
      }
      [input, output] if input != "--thumb" => {
        let photo = @dng.decode(@fs.read_binary(input))
        let image = photo.develop()
        @fs.write_binary(output, image.png(), create_mode=CreateNew)
        println(
          "\{photo.meta.model}  \{image.width} x \{image.height} -> \{output}",
        )
      }
      _ => {
        @stdio.stderr.text.write(
          "usage: develop INPUT.dng OUTPUT.png\n       develop --thumb INPUT.dng OUTPUT.ppm\n",
        )
        @env.exit(2)
      }
    }
  } catch {
    e => {
      @stdio.stderr.text.write("develop: \{e}\n")
      @env.exit(1)
    }
  }
}
