// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// SMPTE ST 2084. The input has already been normalized by the
// image's display peak. The transfer operates on absolute luminance.
fn perceptual(relative : Double, peak : Double) -> Double {
  let v = relative * (peak / 10000.0)
  let t = @math.pow(v.abs(), 2610.0 / 16384.0)
  let a = (3424.0 / 4096.0 + 2413.0 / 128.0 * t) / (1.0 + 2392.0 / 128.0 * t)
  let out = @math.pow(a, 2523.0 / 32.0)
  // For dark colours, the two approximation intervals used by djxl
  // produce a small but measurable offset from analytical ST 2084.
  // Fit the residual in code values against an independent neutral ramp.
  let code = if relative.abs() >= 0.0001 &&
    v.abs() >= 0.0000005 &&
    v.abs() <= 0.0002 {
    let x = (0.00001 / v.abs()).sqrt().sqrt()
    let delta = (
        (
          (
            ((-1.35815230 * x + 18.24787633) * x - 86.97189072) * x +
            190.25979096
          ) *
          x -
          170.99526797
        ) *
        x +
        66.68262768
      ) *
      x -
      9.50027361
    out + delta / 65535.0
  } else {
    out
  }
  if v < 0 {
    -code
  } else {
    code
  }
}

///|
// BT.2100 HLG. Undo the display OOTF once per pixel, before the
// component-wise curve. The display peak determines the system gamma.
fn hlg(v : Double) -> Double {
  let t = v.abs()
  let out = if t <= 1.0 / 12.0 {
    (3.0 * t).sqrt()
  } else {
    0.17883277 * @math.ln(12.0 * t - 0.28466892) + 0.55991073
  }
  if v < 0 {
    -out
  } else {
    out
  }
}

///|
fn Planes::encode(self : Planes, enc : Appearance) -> Int32 raise DecodeError {
  let tag = enc.transfer
  let size = self.w * self.h
  let peak = enc.nits.to_double()
  // sRGB is deferred so integer output can use the precision-checked
  // lookup table and fuse it with the final interleaving step.
  if tag is (8 | 13) {
    return tag
  }
  if tag == 18 {
    let power = 1.0 / (1.2 * @math.pow(1.111, @math.log2(peak / 1000.0))) - 1.0
    let (cr, cg, cb) = match enc.primaries {
      9 => (0.2627, 0.6780, 0.0593)
      11 => (0.22897456, 0.69173852, 0.07928692)
      _ => (0.2126, 0.7152, 0.0722)
    }
    for i in 0..<size {
      let l = if enc.channels == 1 {
        self.data[0][i].to_double()
      } else {
        self.data[0][i].to_double() * cr +
        self.data[1][i].to_double() * cg +
        self.data[2][i].to_double() * cb
      }
      let ratio = if l > 0.0 { @math.pow(l, power) } else { 0.0 }
      for c in 0..<enc.channels {
        self.data[c][i] = Float::from_double(
          hlg(self.data[c][i].to_double() * ratio),
        )
      }
    }
    return 8
  }
  let gamma = if tag == 17 { 1.0 / 2.6 } else { (-tag).to_double() * 1.0e-7 }
  for c in 0..<enc.channels {
    let p = self.data[c]
    for i in 0..<size {
      let v = p[i].to_double()
      guard v.is_finite() else { raise Invalid("non-finite transfer input") }
      p[i] = Float::from_double(
        match tag {
          1 =>
            if v < 0.018 {
              4.5 * v
            } else {
              1.099 * @math.pow(v, 0.45) - 0.099
            }
          16 => perceptual(v, peak)
          _ => if v < 1.0e-5 { 0.0 } else { @math.pow(v, gamma) }
        },
      )
    }
  }
  8
}
