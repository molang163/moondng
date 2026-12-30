// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// For bounded profile powers only. Split each octave into 128 intervals,
// so x = center * (1 + t), |t| < 0.004. For our exponents, the omitted
// terms after t^6 contribute less than 2e-18 relative. The result still
// includes floating-point rounding, so only use it with a final rounding
// check and an exact path for ambiguous pixels.
priv struct ProfilePower {
  exponent : Double
  centers : FixedArray[Double]
  c2 : Double
  c3 : Double
  c4 : Double
  c5 : Double
  c6 : Double
}

///|
fn ProfilePower::new(p : Double) -> ProfilePower {
  let c2 = p * (p - 1.0) / 2.0
  let c3 = c2 * (p - 2.0) / 3.0
  let c4 = c3 * (p - 3.0) / 4.0
  let c5 = c4 * (p - 4.0) / 5.0
  let c6 = c5 * (p - 5.0) / 6.0
  let centers = FixedArray::makei(16 * 128, i => {
    let bits = (111 << 23) + (i << 16) + 0x8000
    @math.pow(Float::reinterpret_from_int(bits).to_double(), p)
  })
  { exponent: p, centers, c2, c3, c4, c5, c6, }
}

///|
#inline
fn ProfilePower::value(self : ProfilePower, x : Double) -> Double {
  // High seven significand bits and the biased exponent. Outside
  // [2^-16, 1), including black and white, keep the library result.
  let hi = Float::from_double(x).reinterpret_as_int() >> 16
  let i = hi - (111 << 7)
  if i < 0 || i >= 16 * 128 {
    return @math.pow(x, self.exponent)
  }
  let center = Float::reinterpret_from_int((hi << 16) + 0x8000).to_double()
  let t = (x - center) / center
  let a = self.centers[i]
  let p = self.c4 + t * (self.c5 + t * self.c6)
  a + a * t * (self.exponent + t * (self.c2 + t * (self.c3 + t * p)))
}

///|
let encode22 : ProfilePower = ProfilePower::new(1.0 / 2.2)

///|
let decode22 : ProfilePower = ProfilePower::new(2.2)

///|
let encode24 : ProfilePower = ProfilePower::new(1.0 / 2.4)

///|
let decode24 : ProfilePower = ProfilePower::new(2.4)

///|
priv enum ProfileRounding {
  Exact
  SrgbByte
  SceneFloat
}

///|
// The gamma 2.2 RGB grids have <=31 intervals, samples in [0,1],
// decode slope <=2.2 and conversion matrices with row L1 norm <4.
// Allow 2e-12 in the final channel for the three interpolations,
// decoding, matrix and normalized weighted sum. Restrict this shortcut
// to SDR, non-sequential tables with bounded inputs and no later edits.
#inline
fn ProfileRounding::stable(
  self : ProfileRounding,
  x : Double,
  margin~ : Double = 2.0e-12,
) -> Bool {
  let lo = x - margin
  let hi = x + margin
  match self {
    Exact => false
    SrgbByte => srgb8(lo) == srgb8(hi)
    SceneFloat =>
      Float::from_double(lo).reinterpret_as_int() ==
      Float::from_double(hi).reinterpret_as_int()
  }
}
