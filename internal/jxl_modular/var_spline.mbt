// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// K.4. Keep a sequence of control points and four spectra. Build and
// discard the path of each stroke separately when drawing the frame.
#valtype
priv struct Knot {
  x : Double
  y : Double
}

///|
priv struct Stroke {
  points : Array[Knot]
  spectrum : FixedArray[Double]
}

///|
fn VFrame::read_splines(f : VFrame) -> Array[Stroke] raise DecodeError {
  let r = f.parts[0]
  let limit = (1024 + f.width * f.height / 4).min(16384)
  let bits = r.entropy(6, 0).start(r, size=limit * 135)
  let n = bits.read(2) + 1
  guard n > 0 && n <= limit else { raise Unsupported("spline count") }
  let mut x = 0
  let mut y = 0
  let starts : Array[Knot] = []
  for i in 0..<n {
    let a = bits.read(1)
    let b = bits.read(1)
    if i == 0 {
      x = a
      y = b
    } else {
      x += unpack_signed(a)
      y += unpack_signed(b)
    }
    guard x >= -1048576 && x <= 1048576 && y >= -1048576 && y <= 1048576 else {
      raise Unsupported("spline origin")
    }
    starts.push({ x: x.to_double(), y: y.to_double(), })
  }
  let q = unpack_signed(bits.read(0))
  guard q >= -4096 && q <= 4096 else {
    raise Unsupported("spline quantization")
  }
  let step = if q < 0 {
    1.0 - q.to_double() / 8.0
  } else {
    8.0 / (8.0 + q.to_double())
  }
  let strokes = []
  let mut left = limit - n
  for start in starts {
    let k = bits.read(3)
    guard k >= 0 && k <= left else { raise Unsupported("spline points") }
    left -= k
    let points = [start]
    let mut pos = start
    let mut dx = 0.0
    let mut dy = 0.0
    for _ in 0..<k {
      dx += unpack_signed(bits.read(4)).to_double()
      dy += unpack_signed(bits.read(4)).to_double()
      guard dx != 0.0 || dy != 0.0 else {
        raise Unsupported("repeated spline point")
      }
      pos = { x: pos.x + dx, y: pos.y + dy, }
      guard pos.x.abs() <= 1048576.0 && pos.y.abs() <= 1048576.0 else {
        raise Unsupported("spline extent")
      }
      points.push(pos)
    }
    let spectrum = FixedArray::make(128, 0.0)
    // Convert the DC and cosine terms directly to their contribution
    // at a point on the curve, before applying colour correlation.
    let units : FixedArray[Double] = [0.0042, 0.075, 0.07, 0.3333]
    for i in 0..<128 {
      let value = unpack_signed(bits.read(5))
      guard value >= -1048576 && value <= 1048576 else {
        raise Unsupported("spline coefficient")
      }
      let basis = if (i & 31) == 0 { 1.0 } else { 2.0.sqrt() }
      spectrum[i] = value.to_double() * units[i >> 5] * step * basis
    }
    strokes.push(Stroke::{ points, spectrum, })
  }
  bits.finish()
  strokes
}

///|
fn Knot::distance(self : Knot, other : Knot) -> Double {
  let dx = self.x - other.x
  let dy = self.y - other.y
  (dx * dx + dy * dy).sqrt()
}

///|
fn Knot::toward(self : Knot, next : Knot, u : Double) -> Knot {
  { x: self.x + (next.x - self.x) * u, y: self.y + (next.y - self.y) * u, }
}

///|
// Centripetal Catmull-Rom. Use local knot intervals so the time origin
// can be reset at the start of each cubic.
fn Stroke::path(self : Stroke) -> Array[Knot] {
  let points = self.points
  let path = [points[0]]
  for i in 1..<points.length() {
    let a = points[i - 1]
    let b = points[i]
    let prev = if i == 1 { a.toward(b, -1.0) } else { points[i - 2] }
    let next = if i + 1 == points.length() {
      b.toward(a, -1.0)
    } else {
      points[i + 1]
    }
    let before = a.distance(prev).sqrt()
    let span = a.distance(b).sqrt()
    let after = b.distance(next).sqrt()
    for j in 1..<16 {
      let u = j.to_double() / 16.0
      let t = span * u
      let mid = a.toward(b, u)
      let left = a.toward(prev, -t / before)
      let right = b.toward(next, (t - span) / after)
      let l = left.toward(mid, (t + before) / (span + before))
      let r = mid.toward(right, t / (span + after))
      path.push(l.toward(r, u))
    }
    path.push(b)
  }
  path
}

///|
// Radial pixel coverage. This is an approximation of erf in the
// reciprocal quartic family, fitted to unit segments (see VARDCT.md).
fn stroke_erf(v : Double) -> Double {
  let x = v.abs()
  if x > 12.0 {
    return if v < 0.0 { -1.0 } else { 1.0 }
  }
  let p = 1.0 +
    x * (0.2778211 + x * (0.2321182 + x * (0.00021005 + 0.07773614 * x)))
  let sq = p * p
  let r = 1.0 - 1.0 / (sq * sq)
  if v < 0.0 {
    -r
  } else {
    r
  }
}

///|
fn Planes::draw_splines(
  p : Planes,
  strokes : Array[Stroke],
  base_x : Float,
  base_b : Float,
) -> Unit raise DecodeError {
  if p.gray() {
    p.add_chroma()
  }
  let area = p.w * p.h
  let mut samples = (area + 1024).min(1000000)
  let mut work = 65536L + area.to_int64() * 64L
  let values = FixedArray::make(4, 0.0)
  for stroke in strokes {
    let path = stroke.path()
    let mut length = 0.0
    for i in 1..<path.length() {
      length += path[i - 1].distance(path[i])
    }
    if length == 0.0 {
      continue
    }
    guard length <= samples.to_double() else {
      raise Unsupported("spline length")
    }
    samples -= length.to_int() + 1
    let mut segment = 1
    let mut pos = 0.0
    let mut next = path[0].distance(path[1])
    let mut t = 0.0
    let mut step = 1.0
    while true {
      while (t > next || next == pos) && segment + 1 < path.length() {
        pos = next
        segment += 1
        next += path[segment - 1].distance(path[segment])
      }
      guard next > pos else { raise Unsupported("spline arc") }
      let centre = path[segment - 1].toward(
        path[segment],
        (t - pos) / (next - pos),
      )
      let phase = (0.5 + 31.0 * t / length) * (@math.PI / 32.0)
      for c in 0..<4 {
        values[c] = stroke.spectrum[c * 32]
      }
      for j in 1..<32 {
        let basis = @math.cos(phase * j.to_double())
        for c in 0..<4 {
          values[c] += basis * stroke.spectrum[c * 32 + j]
        }
      }
      values[0] += base_x.to_double() * values[1]
      values[2] += base_b.to_double() * values[1]
      let sigma = values[3]
      if sigma > 0.0 {
        guard sigma <= 1048576.0 else { raise Unsupported("spline width") }
        let reach = sigma * 5.0
        let x0 = (centre.x - reach).ceil().to_int().max(0)
        let y0 = (centre.y - reach).ceil().to_int().max(0)
        let x1 = ((centre.x + reach).floor().to_int() + 1).min(p.w)
        let y1 = ((centre.y + reach).floor().to_int() + 1).min(p.h)
        if x1 > x0 && y1 > y0 {
          work -= ((y1 - y0) * (x1 - x0)).to_int64()
          guard work >= 0 else { raise Unsupported("spline area") }
          for y in y0..<y1 {
            for x in x0..<x1 {
              let d = centre.distance({ x: x.to_double(), y: y.to_double(), })
              let half = 0.5.sqrt()
              let range = stroke_erf((d + half) / (2.0 * sigma)) -
                stroke_erf((d - half) / (2.0 * sigma))
              let weight = step * sigma * 0.25 * range * range
              let i = y * p.w + x
              p.data[0][i] += Float::from_double(weight * values[1])
              p.data[1][i] += Float::from_double(weight * values[0])
              p.data[2][i] += Float::from_double(weight * values[2])
            }
          }
        }
      }
      if t == length {
        break
      }
      let at = (t + 1.0).min(length)
      step = at - t
      t = at
    }
  }
}
