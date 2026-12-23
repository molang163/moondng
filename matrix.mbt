// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Row-major product. The inner dimension is the number of camera planes
// when multiplying camera-space matrices, or 3 for XYZ and display RGB.
fn multiply(a : Array[Double], b : Array[Double], n : Int32) -> Array[Double] {
  if n == 3 {
    return mul3(a, b)
  }
  let cols = b.length() / n
  Array::makei(a.length() / n * cols, i => {
    let row = i / cols * n
    let col = i % cols
    let mut value = 0.0
    for k in 0..<n {
      value += a[row + k] * b[k * cols + col]
    }
    value
  })
}

///|
fn inverse_square(
  m : Array[Double],
  n : Int32,
  tag : String,
) -> Array[Double] raise DngError {
  if n == 3 {
    return inverse3(m, tag)
  }
  guard m.length() == n * n && m.all(x => x.is_finite()) else {
    raise Invalid("invalid \{tag} dimensions")
  }
  let a = m.copy()
  let inverse = Array::makei(n * n, i => if i / n == i % n { 1.0 } else { 0.0 })
  let scale = m.fold(init=0.0, (a, b) => a.max(b.abs()))
  for k in 0..<n {
    let mut pivot = k
    for row in (k + 1)..<n {
      if a[row * n + k].abs() > a[pivot * n + k].abs() {
        pivot = row
      }
    }
    let d = a[pivot * n + k]
    guard d.abs() > 1.0e-12 * scale else {
      raise Invalid("\{tag} is singular or ill-conditioned")
    }
    for j in 0..<n {
      let i = k * n + j
      let q = pivot * n + j
      let v = a[i]
      let w = inverse[i]
      a[i] = a[q] / d
      inverse[i] = inverse[q] / d
      if pivot != k {
        a[q] = v
        inverse[q] = w
      }
    }
    for row in 0..<n {
      if row == k {
        continue
      }
      let factor = a[row * n + k]
      for j in 0..<n {
        a[row * n + j] -= factor * a[k * n + j]
        inverse[row * n + j] -= factor * inverse[k * n + j]
      }
    }
  }
  inverse
}

///|
// Full-rank n x 3 pseudoinverse using thin QR. For two planes, factor
// the transpose and transpose its pseudoinverse back. Reorthogonalize
// each column to keep close sensor responses distinguishable without
// squaring the condition number through normal equations.
fn camera_inverse(
  m : Array[Double],
  tag : String,
) -> Array[Double] raise DngError {
  if m.length() == 9 {
    return inverse3(m, tag)
  }
  let planes = m.length() / 3
  guard planes >= 2 && m.length() == planes * 3 && m.all(x => x.is_finite()) else {
    raise Invalid("invalid \{tag} dimensions")
  }
  let n = planes.max(3)
  let cols = planes.min(3)
  let q = if planes == 2 {
    m.copy()
  } else {
    Array::makei(n * 3, i => m[i % n * 3 + i / n])
  }
  let r = Array::make(cols * cols, 0.0)
  let scale = m.fold(init=0.0, (a, b) => a.max(b.abs()))
  for col in 0..<cols {
    for _ in 0..<2 {
      for j in 0..<col {
        let mut dot = 0.0
        for i in 0..<n {
          dot += q[j * n + i] * q[col * n + i]
        }
        r[j * cols + col] += dot
        for i in 0..<n {
          q[col * n + i] -= dot * q[j * n + i]
        }
      }
    }
    let mut norm = 0.0
    for i in 0..<n {
      norm += q[col * n + i] * q[col * n + i]
    }
    norm = norm.sqrt()
    guard norm > 1.0e-12 * scale else {
      raise Invalid("\{tag} lacks \{cols} independent components")
    }
    r[col * cols + col] = norm
    for i in 0..<n {
      q[col * n + i] /= norm
    }
  }
  let inverse = multiply(inverse_square(r, cols, tag), q, cols)
  if planes == 2 {
    Array::makei(6, i => inverse[i % 2 * 3 + i / 2])
  } else {
    inverse
  }
}

///|
fn check_channels(
  values : Array[Double],
  n : Int32,
  tag : String,
) -> Unit raise DngError {
  guard values.length() == n && values.all(x => x.is_finite() && x > 0.0) else {
    raise Invalid(
      "\{tag} must contain one positive finite value per color plane",
    )
  }
}
