// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Trace the top left pixel to the nearest site under the green-channel warp.
/// Sensor coordinates include masked margins. The mosaic starts at ActiveArea.
fn probe(data : Bytes) -> Unit raise @dng.DngError {
  let photo = @dng.decode(data)
  let meta = photo.meta
  guard photo.source_position(0, 0) is Some((x, y)) else { return }
  let i = (y * meta.width + x) * meta.samples_per_pixel
  println("\{meta.model}  \{meta.width}x\{meta.height}  \{meta.bayer}")
  if meta.bayer == NoCFA {
    let a = photo.samples
    println(
      "display (0, 0) -> sensor (\{x}, \{y})  RGB=(\{a[i]}, \{a[i+1]}, \{a[i+2]})",
    )
    return
  }
  let value = photo.samples[i]
  let sx = x - meta.active.x
  let sy = y - meta.active.y
  let channel = ["R", "G", "B"][meta.bayer.channel(sx, sy)]
  println("display (0, 0) -> sensor (\{x}, \{y})  \{channel}=\{value}")
  let mosaic = photo.linearize()
  if mosaic.bilinear(sx, sy) is Some((r, g, b)) {
    println(
      "bilinear camera RGB at this site before white balance = (\{r}, \{g}, \{b})",
    )
  }
}

///|
async fn main {
  guard @env.args()[1:] is [path] else {
    @stdio.stderr.text.write("usage: moon run examples/probe -- INPUT.dng\n")
    @env.exit(2)
  }
  probe(@fs.read_binary(path)) catch {
    e => {
      @stdio.stderr.text.write("probe: \{e}\n")
      @env.exit(1)
    }
  }
}
