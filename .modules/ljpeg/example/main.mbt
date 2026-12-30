// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0

///|
fn main {
  let gray : FixedArray[UInt16] = [0, 1024, 65535, 42, 32768, 60000]
  let data = @ljpeg.encode(gray, width=3, height=2, channels=1, bits=16)
  let h = @ljpeg.read_header(data)
  let image = @ljpeg.decode(data)
  println(h == image.header && gray == image.samples)
}
