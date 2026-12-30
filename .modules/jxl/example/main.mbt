// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0

///|
fn main {
  let rgb : FixedArray[UInt16] = [0, 128, 4095, 7, 3600, 1024]
  let data = @jxl.encode(rgb, width=2, height=1, channels=3, bits=12)
  let header = @jxl.read_header(data)
  let image = @jxl.decode(data)
  println(header == image.header && image.samples == rgb)
}
