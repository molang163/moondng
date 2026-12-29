// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Test-only file adapter. The Python driver supplies fresh output paths
// and checks both directions independently with external decoders.
async fn main {
  guard @env.args()[1:] is [src, raw, dest, mode] &&
    (mode == "same" || mode == "auto") else {
    @stdio.stderr.text.write(
      "usage: verify_ljpeg INPUT.jpg NEW.u16le NEW.jpg same|auto\n",
    )
    @env.exit(2)
  }
  let data = @fs.read_binary(src)
  let image = @ljpeg.decode(data) catch {
    e => {
      @stdio.stderr.text.write("\{e}\n")
      @env.exit(1)
    }
  }
  let h = @ljpeg.read_header(data)
  guard h == image.header else { abort("inconsistent JPEG header") }
  let pixels = @buffer.Buffer(capacity=image.samples.length() * 2)
  for v in image.samples {
    pixels.write_uint16_le(v)
  }
  @fs.write_binary(raw, pixels.to_bytes(), create_mode=CreateNew)
  let predictor = if mode == "same" { Some(h.predictor) } else { None }
  let stream = @ljpeg.encode(
    image.samples,
    width=h.width,
    height=h.height,
    channels=h.channels,
    bits=h.bits,
    predictor?,
  )
  @fs.write_binary(dest, stream, create_mode=CreateNew)
  println(
    "\{h.width} \{h.height} \{h.channels} \{h.bits} \{h.predictor} \{h.restart_interval}",
  )
}
