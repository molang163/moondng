// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn Reader::coordinate(self : Reader) -> Double raise DecodeError {
  let n = match self.take(2) {
    0 => self.take(19)
    1 => 524288 + self.take(19)
    2 => 1048576 + self.take(20)
    _ => 2097152 + self.take(21)
  }
  unpack_signed(n).to_double() * 0.000001
}

///|
fn Reader::point(self : Reader) -> (Double, Double) raise DecodeError {
  (self.coordinate(), self.coordinate())
}

///|
fn Reader::white(self : Reader) -> (Double, Double) raise DecodeError {
  match self.enumeration() {
    1 => (0.3127, 0.3290)
    2 => self.point()
    10 => (1.0 / 3.0, 1.0 / 3.0)
    11 => (0.314, 0.351)
    _ => raise Unsupported("white point")
  }
}

///|
priv struct Gamut {
  white : (Double, Double)
  r : (Double, Double)
  g : (Double, Double)
  b : (Double, Double)
}

///|
fn Reader::colours(
  self : Reader,
  gray : Int32,
) -> (Int32, Int32, Gamut?) raise DecodeError {
  guard gray <= 1 else { raise Unsupported("colour space") }
  let white = self.white()
  let pr = if gray == 0 { self.enumeration() } else { 1 }
  let (r, g, b) = match pr {
    1 =>
      (
        (0.639998686, 0.330010138),
        (0.300003784, 0.600003357),
        (0.150002046, 0.059997204),
      )
    2 => (self.point(), self.point(), self.point())
    9 => ((0.708, 0.292), (0.170, 0.797), (0.131, 0.046))
    11 => ((0.680, 0.320), (0.265, 0.690), (0.150, 0.060))
    _ => raise Unsupported("primaries")
  }
  let transfer = if self.flag() { -self.take(24) } else { self.enumeration() }
  let intent = self.enumeration()
  guard intent <= 3 else { raise Invalid("rendering intent") }
  let custom = if (white.0 != 0.3127 || white.1 != 0.329 || pr == 2) &&
    gray == 0 {
    Some({ white, r, g, b, })
  } else {
    None
  }
  (pr, transfer, custom)
}

///|
// Solve for the three primary gains using luminance-one XYZ for the
// white. The individual primary columns need no normalization.
priv struct Basis(FixedArray[Double])

///|
fn Basis::times(self : Basis, b : Basis) -> Basis {
  Basis(
    FixedArray::makei(9, i => {
      let row = i / 3 * 3
      let k = i % 3
      self.0[row] * b.0[k] +
      self.0[row + 1] * b.0[k + 3] +
      self.0[row + 2] * b.0[k + 6]
    }),
  )
}

///|
fn Basis::inverse(self : Basis) -> Basis raise DecodeError {
  let m = self.0
  let cofactors = FixedArray::makei(9, i => {
    let x = i / 3
    let y = i % 3
    let u = (x + 1) % 3
    let v = (x + 2) % 3
    let a = (y + 1) % 3 * 3
    let b = (y + 2) % 3 * 3
    m[a + u] * m[b + v] - m[a + v] * m[b + u]
  })
  let det = m[0] * cofactors[0] + m[1] * cofactors[3] + m[2] * cofactors[6]
  guard det.abs() > 1.0e-12 else {
    raise Unsupported("singular primary matrix")
  }
  Basis(cofactors.map(t => t / det))
}

///|
fn Basis::scale(
  self : Basis,
  white : (Double, Double),
) -> FixedArray[Double] raise DecodeError {
  let (x, y) = white
  guard y > 0.0 else { raise Unsupported("invalid white point") }
  FixedArray::makei(3, j => {
    let i = j * 3
    (self.0[i] * x + self.0[i + 1] * y + self.0[i + 2] * (1.0 - x - y)) / y
  })
}

///|
fn Basis::normalize(
  self : Basis,
  v : FixedArray[Double],
) -> Basis raise DecodeError {
  for t in v {
    guard t.abs() > 1.0e-12 else { raise Unsupported("singular white balance") }
  }
  Basis(FixedArray::makei(9, i => self.0[i] / v[i / 3]))
}

///|
fn Gamut::rows(
  self : Gamut,
  inverse : Basis,
) -> FixedArray[Double] raise DecodeError {
  let (rx, ry) = self.r
  let (gx, gy) = self.g
  let (bx, by) = self.b
  let primary = Basis([
    rx,
    gx,
    bx,
    ry,
    gy,
    by,
    1 - rx - ry,
    1 - gx - gy,
    1 - bx - by,
  ]).inverse()
  let output = primary.normalize(primary.scale(self.white))
  // E.5 sRGB primaries, not the rounded coordinates used in displays.
  let rgb = Basis([
    0.41238358, 0.35758636, 0.18048599, 0.21264225, 0.71516770, 0.07219005, 0.01932483,
    0.11918544, 0.95054748,
  ])
  let mut matrix = rgb.times(inverse)
  // The raw samples describe the tagged space. Rendering intent applies
  // when mapping that space to a display, not to the opponent transform.
  if self.white.0 != 0.3127 || self.white.1 != 0.329 {
    // Bradford adaptation for a relative output white.
    let cones = Basis([
      0.8951, 0.2664, -0.1614, -0.7502, 1.7135, 0.0367, 0.0389, -0.0685, 1.0296,
    ])
    let from = cones.normalize(cones.scale((0.3127, 0.3290)))
    let to = cones.normalize(cones.scale(self.white))
    matrix = to.inverse().times(from).times(matrix)
  }
  output.times(matrix).0
}
