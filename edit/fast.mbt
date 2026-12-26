// SPDX-License-Identifier: Apache-2.0

///|
// Single-precision approximations for per-pixel work. The polynomials are
// least-squares fits on one octave with fixed end points, so neighbouring
// octaves join without a step. Errors are checked against Double in the tests.

///|
/// Base-2 logarithm of a positive normal number, within 1.1e-5.
fn log2f(x : Float) -> Float {
  let bits = x.reinterpret_as_int()
  let t = Float::reinterpret_from_int((bits & 0x7fffff) | 0x3f800000) - 1.0F
  let q = 0.44226724F +
    t * (-0.2730661F + t * (0.17399664F + t * (-0.08568791F + t * 0.02118443F)))
  Float::from_int((bits >> 23) - 127) + t + t * (1.0F - t) * q
}

///|
/// Two to the power x, within 5e-6 relative. Saturates outside ±126.
fn exp2f(x : Float) -> Float {
  let x = if x > 126.0F { 126.0F } else if x < -126.0F { -126.0F } else { x }
  let whole = x.floor()
  let t = x - whole
  let q = -0.30699512F + t * (-0.06545551F - t * 0.013689456F)
  let scale = Float::reinterpret_from_int((whole.to_int() + 127) << 23)
  scale * (1.0F + t + t * (1.0F - t) * q)
}

///|
/// Signed cube root. One Halley step from an exponent estimate, within 1e-4
/// relative. Zero and numbers too small for the estimate return zero.
fn cbrtf(x : Float) -> Float {
  let bits = x.reinterpret_as_int()
  let size = bits & 0x7fffffff
  if size < 0x01000000 {
    return 0.0F
  }
  let a = Float::reinterpret_from_int(size)
  let y = Float::reinterpret_from_int(size / 3 + 709921077)
  let cube = y * y * y
  let y = y * (cube + a + a) / (cube + cube + a)
  if bits < 0 {
    -y
  } else {
    y
  }
}

///|
/// Angle of (x, y) in turns, from 0 up to but not including 1.
fn turns(y : Float, x : Float) -> Float {
  let ax = x.abs()
  let ay = y.abs()
  let (small, large) = if ax > ay { (ay, ax) } else { (ax, ay) }
  if large == 0.0F {
    return 0.0F
  }
  let z = small / large
  let s = z * z
  // atan(z) / 2π
  let a = z *
    (
      0.15913564F +
      s *
      (
        -0.052585684F +
        s * (0.028713566F + s * (-0.0135931546F + s * 0.0033314013F))
      )
    )
  let a = if ay > ax { 0.25F - a } else { a }
  let a = if x < 0.0F { 0.5F - a } else { a }
  let a = if y < 0.0F { 1.0F - a } else { a }
  if a >= 1.0F {
    0.0F
  } else {
    a
  }
}

///|
/// Hermite ramp from 0 at low to 1 at high.
fn smoothstep(x : Float, low : Float, high : Float) -> Float {
  let t = (x - low) / (high - low)
  if t <= 0.0F {
    0.0F
  } else if t >= 1.0F {
    1.0F
  } else {
    t * t * (3.0F - 2.0F * t)
  }
}

///|
/// A function of a linear value in [0, 1], indexed by the bits of the float.
/// Every octave down to 2^-12 has 128 linear segments, so shadows keep the
/// precision of highlights. Below that the function is a line through its
/// value at zero.
priv struct ToneTable {
  values : FixedArray[Float]
  zero : Float
  slope : Float
}

///|
const ONE_BITS : Int32 = 0x3f800000

///|
/// 2^-12, inside the straight part of the sRGB curve.
const FLOOR_BITS : Int32 = 0x39800000

///|
const TONE_STEPS : Int32 = 1536

///|
fn ToneTable::new(f : (Double) -> Double) -> ToneTable {
  let values = FixedArray::makei(TONE_STEPS + 2, i => {
    let x = Float::reinterpret_from_int(FLOOR_BITS + (i << 16)).to_double()
    Float::from_double(f(x.min(1.0)))
  })
  let zero = Float::from_double(f(0.0))
  { values, zero, slope: (values[0] - zero) * 4096.0F, }
}

///|
/// Inputs outside [0, 1] take the nearest end.
fn ToneTable::at(self : ToneTable, x : Float) -> Float {
  let bits = x.reinterpret_as_int()
  if bits < FLOOR_BITS {
    // Negative numbers have the sign bit set and also arrive here.
    return if bits > 0 { self.zero + self.slope * x } else { self.zero }
  }
  if bits >= ONE_BITS {
    return self.values[TONE_STEPS]
  }
  let n = bits - FLOOR_BITS
  let i = n >> 16
  let a = self.values[i]
  a + Float::from_int(n & 0xffff) * (1.0F / 65536.0F) * (self.values[i + 1] - a)
}

///|
fn srgb_encode(x : Double) -> Double {
  if x <= 0.0031308 {
    12.92 * x
  } else {
    1.055 * @math.pow(x, 1.0 / 2.4) - 0.055
  }
}

///|
fn srgb_decode(x : Double) -> Double {
  if x <= 0.04045 {
    x / 12.92
  } else {
    @math.pow((x + 0.055) / 1.055, 2.4)
  }
}

///|
/// sRGB code value of a linear channel, clipped to [0, 1], within 2e-6.
let encode_table : ToneTable = ToneTable::new(srgb_encode)
