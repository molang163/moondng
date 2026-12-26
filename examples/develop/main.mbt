// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
async fn main {
  guard @env.args()[1:] is [input, output] else {
    @stdio.stderr.text.write(
      "usage: moon run examples/develop --target wasm -- INPUT.dng OUTPUT.png\n",
    )
    @env.exit(2)
  }
  try {
    let photo = @dng.decode(@fs.read_binary(input))
    let image = photo.develop()
    @fs.write_binary(output, image.png(), create_mode=CreateNew)
    println(
      "\{photo.meta.model}  \{image.width} x \{image.height} -> \{output}",
    )
  } catch {
    e => {
      @stdio.stderr.text.write("develop: \{e}\n")
      @env.exit(1)
    }
  }
}
