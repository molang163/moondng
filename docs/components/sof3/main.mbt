// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn main {
  let gray : FixedArray[UInt16] = [0, 1024, 65535, 42, 32768, 60000]
  let data = @ljpeg.encode(gray, width=3, height=2, channels=1, bits=16)
  let h = @ljpeg.read_header(data)
  let image = @ljpeg.decode(data)
  guard image.header == h && image.samples == gray else {
    abort("lossless JPEG mismatch")
  }
  println(
    "\{h.width}x\{h.height}, \{h.bits} bits, \{gray.length()} samples match",
  )
}
