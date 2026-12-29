// Copyright (c) the JPEG XL Project Authors.
//
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file or at
// https://developers.google.com/open-source/licenses/bsd
//
// Copyright 2026 moondng contributors
// SPDX-License-Identifier: BSD-3-Clause
// See NOTICE for the full BSD license and disclaimer.
// Adapted from libjxl-tiny encoder/enc_xyb.cc.

///|
/// sRGB transfer function, sampled at every sixteenth input code.
let linear : FixedArray[Float] = FixedArray::makei(4097, i => {
  let x = (i * 16).to_double() / 65535.0
  Float::from_double(
    if x <= 0.04045 {
      x / 12.92
    } else {
      @math.pow((x + 0.055) / 1.055, 2.4)
    },
  )
})

///|
#inline
fn linearize(code : UInt16) -> Float {
  let i = code.to_int() >> 4
  let t = Float::from_int(code.to_int() & 15) * 0.0625F
  linear[i] + t * (linear[i + 1] - linear[i])
}

///|
/// The opsin bias bounds the cube-root input to [2^-9, 2). Use the high
/// eight mantissa bits per octave to retain precision near black.
const OPSIN_BASE : Int32 = 0x3b000000

///|
let roots : FixedArray[Float] = FixedArray::makei(10 * 256 + 1, i => {
  let x = Float::reinterpret_from_int(OPSIN_BASE + (i << 15))
  Float::from_double(@math.cbrt(x.to_double()) - 0.15595420054)
})

///|
#inline
fn opsin(v : Float) -> Float {
  let bits = (v + 0.0037930732552754493F).reinterpret_as_int() - OPSIN_BASE
  let i = bits >> 15
  let t = Float::from_int(bits & 32767) / 32768.0F
  roots[i] + t * (roots[i + 1] - roots[i])
}

///|
/// Fill a single block. Gray input has X = 0 and B = Y, so only Y is used.
fn to_xyb(
  data : FixedArray[UInt16],
  base : Int32,
  stride : Int32,
  gray : Bool,
  x : FixedArray[Float],
  y : FixedArray[Float],
  b : FixedArray[Float],
) -> Unit {
  for row in 0..<8 {
    let start = base + row * stride
    if gray {
      for col in 0..<8 {
        y[row * 8 + col] = opsin(linearize(data[start + col]))
      }
    } else {
      for col in 0..<8 {
        let i = start + 3 * col
        let r = linearize(data[i])
        let g = linearize(data[i + 1])
        let blue = linearize(data[i + 2])
        let rg = r - g
        let bg = blue - g
        let lm = g + 0.078F * bg
        let l = opsin(lm + 0.30F * rg)
        let m = opsin(lm + 0.23F * rg)
        let j = row * 8 + col
        x[j] = (l - m) * 0.5F
        y[j] = (l + m) * 0.5F
        b[j] = opsin(g + 0.24342268924547819F * rg + 0.5518098665095536F * bg)
      }
    }
  }
}
