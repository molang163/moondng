// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Each unshifted (luma) 8×8 block indexes the group's block grid.
// The corresponding Cb/Cr block is stored at its top left luma block.
fn VFrame::chroma_shift(self : VFrame) -> (Int32, Int32) {
  match self.sampling {
    4 => (1, 1)
    8 => (1, 0)
    12 => (0, 1)
    _ => (0, 0)
  }
}

///|
fn VFrame::grid(self : VFrame) -> (Int32, Int32) {
  let (sx, sy) = self.chroma_shift()
  (
    (((self.width + 7) >> 3) + sx) & (-1 - sx),
    (((self.height + 7) >> 3) + sy) & (-1 - sy),
  )
}

///|
// J.2. Keep the luma stride. First gather Cb/Cr into the top left of
// each plane, then expand from the far edge so the input stays live.
fn Planes::interpolate(self : Planes, frame : VFrame) -> Unit {
  let (sx, sy) = frame.chroma_shift()
  let stride = self.w
  let w = (frame.width + sx) >> sx
  let h = (frame.height + sy) >> sy
  for c in 1..<3 {
    let a = self.data[c]
    for y in 0..<h {
      let j = (((y & -8) << sy) + (y & 7)) * stride
      for x in 0..<w {
        a[y * stride + x] = a[j + ((x & -8) << sx) + (x & 7)]
      }
    }
    if sx != 0 {
      for y in 0..<h {
        let j = y * stride
        for x = frame.width - 1; x >= 0; x = x - 1 {
          let src = x >> 1
          let other = if (x & 1) == 0 {
            (src - 1).max(0)
          } else {
            (src + 1).min(w - 1)
          }
          a[j + x] = 0.75F * a[j + src] + 0.25F * a[j + other]
        }
      }
    }
    if sy != 0 {
      for y = frame.height - 1; y >= 0; y = y - 1 {
        let src = y >> 1
        let other = if (y & 1) == 0 {
          (src - 1).max(0)
        } else {
          (src + 1).min(h - 1)
        }
        for x in 0..<frame.width {
          a[y * stride + x] = 0.75F * a[src * stride + x] +
            0.25F * a[other * stride + x]
        }
      }
    }
  }
}
