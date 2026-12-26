// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Keep the DNG, warm-up samples and block index outside each timed decode.
async fn main {
  guard @env.args()[1:] is [input, index] else {
    @stdio.stderr.text.write("usage: benchmark_jxl INPUT.dng NEW-INDEX.txt\n")
    @env.exit(2)
  }
  let data = @fs.read_binary(input)
  let first = @dng.decode(data)
  guard first.meta.compression == 52546 && first.meta.sample_format == 1 else {
    @stdio.stderr.text.write("expected an integer JPEG XL main image\n")
    @env.exit(1)
  }
  let index_text = StringBuilder()
  let blocks = first.blocks()
  for block in blocks {
    index_text.write_string("\{block.offset} \{block.length}\n")
  }
  @fs.write_text(index, index_text.to_string(), create_mode=CreateNew)
  let times : Array[UInt64] = []
  for _ in 0..<3 {
    let start = @env.now()
    let photo = @dng.decode(data)
    times.push(@env.now() - start)
    guard photo.samples == first.samples else {
      @stdio.stderr.text.write("moondng samples differ from warm-up\n")
      @env.exit(1)
    }
  }
  println(
    "moondng \{blocks.length()} blocks, \{first.samples.length()} samples",
  )
  println("times (ms) \{times[0]} \{times[1]} \{times[2]}")
  times.sort()
  println("median \{times[1]} ms")
}
