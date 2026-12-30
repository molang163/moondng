// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0

///|
fn main {
  let rgb : FixedArray[UInt16] = [255, 0, 0, 0, 128, 255]
  let data = @jxl.encode(rgb, width=2, height=1, channels=3, bits=8)
  println(data[:].has_prefix(b"\xff\x0a"))
}
