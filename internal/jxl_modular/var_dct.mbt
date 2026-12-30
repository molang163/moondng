// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Split a cosine series into even terms and odd terms. Multiplication
// of the odd series by 2 cos(t) turns it into a shorter even series
// whose coefficients are sums of adjacent odd terms. The samples at
// t and pi-t are then the sum and difference of the two halves.
let fold_scale : FixedArray[Float] = FixedArray::makei(256, i => {
  if i < 4 {
    return 1.0F
  }
  let m = 1 << (31 - i.clz())
  let t = 3.141592653589793 * (0.5 + (i - m).to_double()) / (m * 2).to_double()
  Float::from_double(0.5 / @math.cos(t))
})

///|
#inline
fn mul_add(a : Float, b : Float, c : Float) -> Float {
  Float::from_double(a.to_double() * b.to_double() + c.to_double())
}

///|
#valtype
priv struct Four {
  a : Float
  b : Float
  c : Float
  d : Float
}

///|
#inline
fn cosine4(dc : Float, p : Float, q : Float, r : Float, odd~ : Bool) -> Four {
  let even = if odd { mul_add(dc, 1.41421356F, q) } else { dc + q }
  let other = if odd { mul_add(dc, 1.41421356F, -q) } else { dc - q }
  let hi = p + r
  let a = mul_add(p, 1.41421356F, hi)
  let b = mul_add(p, 1.41421356F, -hi)
  {
    a: mul_add(a, 0.5411961F, even),
    b: mul_add(b, 1.306562965F, other),
    c: mul_add(b, -1.306562965F, other),
    d: mul_add(a, -0.5411961F, even),
  }
}

///|
#valtype
priv struct Eight {
  a : Float
  b : Float
  c : Float
  d : Float
  e : Float
  f : Float
  g : Float
  h : Float
}

///|
#inline
fn cosine8(
  a : Float,
  b : Float,
  c : Float,
  d : Float,
  e : Float,
  f : Float,
  g : Float,
  h : Float,
) -> Eight {
  let u = cosine4(a, c, e, g, odd=false)
  let v = cosine4(b, b + d, d + f, f + h, odd=true)
  {
    a: mul_add(v.a, 0.50979558F, u.a),
    b: mul_add(v.b, 0.60134489F, u.b),
    c: mul_add(v.c, 0.89997622F, u.c),
    d: mul_add(v.d, 2.56291545F, u.d),
    e: mul_add(v.d, -2.56291545F, u.d),
    f: mul_add(v.c, -0.89997622F, u.c),
    g: mul_add(v.b, -0.60134489F, u.b),
    h: mul_add(v.a, -0.50979558F, u.a),
  }
}

///|
// The larger transforms use two short series per eight frequencies.
// Combine equal products before the sum and the difference. The
// standalone eight-point transform above instead rounds both fused
// operations to retain precision for near-black nonlinear colors.
#inline
fn fold8(
  a : Float,
  b : Float,
  c : Float,
  d : Float,
  e : Float,
  f : Float,
  g : Float,
  h : Float,
) -> Eight {
  let j = 1.41421356F * c
  let x = (j + (c + g)) * 0.5411961F
  let y = (j - (c + g)) * 1.306562965F
  let e0 = a + e + x
  let e3 = a + e - x
  let e1 = a - e + y
  let e2 = a - e - y
  let k = (b + d) * 1.41421356F
  let v = b + d + (f + h)
  let s = (k + v) * 0.5411961F
  let t = (k - v) * 1.306562965F
  let m = b * 1.41421356F + (d + f)
  let n = b * 1.41421356F - (d + f)
  let o0 = (m + s) * 0.50979558F
  let o1 = (n + t) * 0.60134489F
  let o2 = (n - t) * 0.89997622F
  let o3 = (m - s) * 2.56291545F
  {
    a: e0 + o0,
    b: e1 + o1,
    c: e2 + o2,
    d: e3 + o3,
    e: e3 - o3,
    f: e2 - o2,
    g: e1 - o1,
    h: e0 - o0,
  }
}

///|
// The inner kernels operate only on fixed power-of-two rectangles.
// Recursive work starts one rectangle past the current level. Each
// additional level needs half as many rows. idct_rect checks that both
// axes, scratch space and the last destination row fit before entry.
#inline
fn short_idct(
  a : FixedArray[Float],
  from : Int32,
  n : Int32,
  step : Int32,
  dst : FixedArray[Float],
  start : Int32,
  stride : Int32,
) -> Unit {
  if n == 8 {
    for i in from..<(from + step) {
      let v = cosine8(
        a.unsafe_get(i),
        a.unsafe_get(i + 1 * step),
        a.unsafe_get(i + 2 * step),
        a.unsafe_get(i + 3 * step),
        a.unsafe_get(i + 4 * step),
        a.unsafe_get(i + 5 * step),
        a.unsafe_get(i + 6 * step),
        a.unsafe_get(i + 7 * step),
      )
      dst.unsafe_set(start + i - from, v.a)
      dst.unsafe_set(start + i - from + 1 * stride, v.b)
      dst.unsafe_set(start + i - from + 2 * stride, v.c)
      dst.unsafe_set(start + i - from + 3 * stride, v.d)
      dst.unsafe_set(start + i - from + 4 * stride, v.e)
      dst.unsafe_set(start + i - from + 5 * stride, v.f)
      dst.unsafe_set(start + i - from + 6 * stride, v.g)
      dst.unsafe_set(start + i - from + 7 * stride, v.h)
    }
    return
  }
  if n == 16 {
    for i in from..<(from + step) {
      let even = fold8(
        a.unsafe_get(i),
        a.unsafe_get(i + 2 * step),
        a.unsafe_get(i + 4 * step),
        a.unsafe_get(i + 6 * step),
        a.unsafe_get(i + 8 * step),
        a.unsafe_get(i + 10 * step),
        a.unsafe_get(i + 12 * step),
        a.unsafe_get(i + 14 * step),
      )
      let p0 = a.unsafe_get(i + 1 * step)
      let p1 = a.unsafe_get(i + 3 * step)
      let p2 = a.unsafe_get(i + 5 * step)
      let p3 = a.unsafe_get(i + 7 * step)
      let p4 = a.unsafe_get(i + 9 * step)
      let p5 = a.unsafe_get(i + 11 * step)
      let p6 = a.unsafe_get(i + 13 * step)
      let p7 = a.unsafe_get(i + 15 * step)
      let odd = fold8(
        p0 * 1.41421356F,
        p0 + p1,
        p1 + p2,
        p2 + p3,
        p3 + p4,
        p4 + p5,
        p5 + p6,
        p6 + p7,
      )
      let q0 = odd.a * 0.5024192862F
      dst.unsafe_set(start + i - from, even.a + q0)
      dst.unsafe_set(start + i - from + 15 * stride, even.a - q0)
      let q1 = odd.b * 0.5224986149F
      dst.unsafe_set(start + i - from + 1 * stride, even.b + q1)
      dst.unsafe_set(start + i - from + 14 * stride, even.b - q1)
      let q2 = odd.c * 0.5669440348F
      dst.unsafe_set(start + i - from + 2 * stride, even.c + q2)
      dst.unsafe_set(start + i - from + 13 * stride, even.c - q2)
      let q3 = odd.d * 0.6468217834F
      dst.unsafe_set(start + i - from + 3 * stride, even.d + q3)
      dst.unsafe_set(start + i - from + 12 * stride, even.d - q3)
      let q4 = odd.e * 0.7881546235F
      dst.unsafe_set(start + i - from + 4 * stride, even.e + q4)
      dst.unsafe_set(start + i - from + 11 * stride, even.e - q4)
      let q5 = odd.f * 1.060677686F
      dst.unsafe_set(start + i - from + 5 * stride, even.f + q5)
      dst.unsafe_set(start + i - from + 10 * stride, even.f - q5)
      let q6 = odd.g * 1.722447098F
      dst.unsafe_set(start + i - from + 6 * stride, even.g + q6)
      dst.unsafe_set(start + i - from + 9 * stride, even.g - q6)
      let q7 = odd.h * 5.101148619F
      dst.unsafe_set(start + i - from + 7 * stride, even.h + q7)
      dst.unsafe_set(start + i - from + 8 * stride, even.h - q7)
    }
    return
  }
  if n == 4 {
    for i in from..<(from + step) {
      let v = cosine4(
        a.unsafe_get(i),
        a.unsafe_get(i + step),
        a.unsafe_get(i + 2 * step),
        a.unsafe_get(i + 3 * step),
        odd=false,
      )
      dst.unsafe_set(start + i - from, v.a)
      dst.unsafe_set(start + i - from + stride, v.b)
      dst.unsafe_set(start + i - from + 2 * stride, v.c)
      dst.unsafe_set(start + i - from + 3 * stride, v.d)
    }
    return
  }
}

///|
// Two levels of even/odd separation reduce a 32-point line to four
// eight-point series. Keeping those series together saves a trip
// through the temporary rectangle for every coefficient.
fn line32(
  a : FixedArray[Float],
  from : Int32,
  step : Int32,
  dst : FixedArray[Float],
  start : Int32,
  stride : Int32,
) -> Unit {
  for i in from..<(from + step) {
    let p0 = a.unsafe_get(i)
    let p2 = a.unsafe_get(i + 2 * step)
    let p4 = a.unsafe_get(i + 4 * step)
    let p6 = a.unsafe_get(i + 6 * step)
    let p8 = a.unsafe_get(i + 8 * step)
    let p10 = a.unsafe_get(i + 10 * step)
    let p12 = a.unsafe_get(i + 12 * step)
    let p14 = a.unsafe_get(i + 14 * step)
    let p16 = a.unsafe_get(i + 16 * step)
    let p18 = a.unsafe_get(i + 18 * step)
    let p20 = a.unsafe_get(i + 20 * step)
    let p22 = a.unsafe_get(i + 22 * step)
    let p24 = a.unsafe_get(i + 24 * step)
    let p26 = a.unsafe_get(i + 26 * step)
    let p28 = a.unsafe_get(i + 28 * step)
    let p30 = a.unsafe_get(i + 30 * step)
    let ee = fold8(p0, p4, p8, p12, p16, p20, p24, p28)
    let eo = fold8(
      p2 * 1.41421356F,
      p2 + p6,
      p6 + p10,
      p10 + p14,
      p14 + p18,
      p18 + p22,
      p22 + p26,
      p26 + p30,
    )
    let p1 = a.unsafe_get(i + 1 * step)
    let p3 = a.unsafe_get(i + 3 * step)
    let p5 = a.unsafe_get(i + 5 * step)
    let p7 = a.unsafe_get(i + 7 * step)
    let p9 = a.unsafe_get(i + 9 * step)
    let p11 = a.unsafe_get(i + 11 * step)
    let p13 = a.unsafe_get(i + 13 * step)
    let p15 = a.unsafe_get(i + 15 * step)
    let p17 = a.unsafe_get(i + 17 * step)
    let p19 = a.unsafe_get(i + 19 * step)
    let p21 = a.unsafe_get(i + 21 * step)
    let p23 = a.unsafe_get(i + 23 * step)
    let p25 = a.unsafe_get(i + 25 * step)
    let p27 = a.unsafe_get(i + 27 * step)
    let p29 = a.unsafe_get(i + 29 * step)
    let p31 = a.unsafe_get(i + 31 * step)
    let q0 = p1 * 1.41421356F
    let q1 = p1 + p3
    let q2 = p3 + p5
    let q3 = p5 + p7
    let q4 = p7 + p9
    let q5 = p9 + p11
    let q6 = p11 + p13
    let q7 = p13 + p15
    let q8 = p15 + p17
    let q9 = p17 + p19
    let q10 = p19 + p21
    let q11 = p21 + p23
    let q12 = p23 + p25
    let q13 = p25 + p27
    let q14 = p27 + p29
    let q15 = p29 + p31
    let oe = fold8(q0, q2, q4, q6, q8, q10, q12, q14)
    let oo = fold8(
      q1 * 1.41421356F,
      q1 + q3,
      q3 + q5,
      q5 + q7,
      q7 + q9,
      q9 + q11,
      q11 + q13,
      q13 + q15,
    )
    let e0 = eo.a * 0.5024192862F
    let o0 = oo.a * 0.5024192862F
    let a0 = ee.a + e0
    let b0 = (oe.a + o0) * 0.5006029982F
    dst.unsafe_set(start + i - from, a0 + b0)
    dst.unsafe_set(start + i - from + 31 * stride, a0 - b0)
    let a15 = ee.a - e0
    let b15 = (oe.a - o0) * 10.19000812F
    dst.unsafe_set(start + i - from + 15 * stride, a15 + b15)
    dst.unsafe_set(start + i - from + 16 * stride, a15 - b15)
    let e1 = eo.b * 0.5224986149F
    let o1 = oo.b * 0.5224986149F
    let a1 = ee.b + e1
    let b1 = (oe.b + o1) * 0.5054709599F
    dst.unsafe_set(start + i - from + 1 * stride, a1 + b1)
    dst.unsafe_set(start + i - from + 30 * stride, a1 - b1)
    let a14 = ee.b - e1
    let b14 = (oe.b - o1) * 3.407608418F
    dst.unsafe_set(start + i - from + 14 * stride, a14 + b14)
    dst.unsafe_set(start + i - from + 17 * stride, a14 - b14)
    let e2 = eo.c * 0.5669440348F
    let o2 = oo.c * 0.5669440348F
    let a2 = ee.c + e2
    let b2 = (oe.c + o2) * 0.5154473099F
    dst.unsafe_set(start + i - from + 2 * stride, a2 + b2)
    dst.unsafe_set(start + i - from + 29 * stride, a2 - b2)
    let a13 = ee.c - e2
    let b13 = (oe.c - o2) * 2.05778101F
    dst.unsafe_set(start + i - from + 13 * stride, a13 + b13)
    dst.unsafe_set(start + i - from + 18 * stride, a13 - b13)
    let e3 = eo.d * 0.6468217834F
    let o3 = oo.d * 0.6468217834F
    let a3 = ee.d + e3
    let b3 = (oe.d + o3) * 0.5310425911F
    dst.unsafe_set(start + i - from + 3 * stride, a3 + b3)
    dst.unsafe_set(start + i - from + 28 * stride, a3 - b3)
    let a12 = ee.d - e3
    let b12 = (oe.d - o3) * 1.484164616F
    dst.unsafe_set(start + i - from + 12 * stride, a12 + b12)
    dst.unsafe_set(start + i - from + 19 * stride, a12 - b12)
    let e4 = eo.e * 0.7881546235F
    let o4 = oo.e * 0.7881546235F
    let a4 = ee.e + e4
    let b4 = (oe.e + o4) * 0.553103896F
    dst.unsafe_set(start + i - from + 4 * stride, a4 + b4)
    dst.unsafe_set(start + i - from + 27 * stride, a4 - b4)
    let a11 = ee.e - e4
    let b11 = (oe.e - o4) * 1.169439933F
    dst.unsafe_set(start + i - from + 11 * stride, a11 + b11)
    dst.unsafe_set(start + i - from + 20 * stride, a11 - b11)
    let e5 = eo.f * 1.060677686F
    let o5 = oo.f * 1.060677686F
    let a5 = ee.f + e5
    let b5 = (oe.f + o5) * 0.5829349682F
    dst.unsafe_set(start + i - from + 5 * stride, a5 + b5)
    dst.unsafe_set(start + i - from + 26 * stride, a5 - b5)
    let a10 = ee.f - e5
    let b10 = (oe.f - o5) * 0.9725682379F
    dst.unsafe_set(start + i - from + 10 * stride, a10 + b10)
    dst.unsafe_set(start + i - from + 21 * stride, a10 - b10)
    let e6 = eo.g * 1.722447098F
    let o6 = oo.g * 1.722447098F
    let a6 = ee.g + e6
    let b6 = (oe.g + o6) * 0.622504123F
    dst.unsafe_set(start + i - from + 6 * stride, a6 + b6)
    dst.unsafe_set(start + i - from + 25 * stride, a6 - b6)
    let a9 = ee.g - e6
    let b9 = (oe.g - o6) * 0.8393496454F
    dst.unsafe_set(start + i - from + 9 * stride, a9 + b9)
    dst.unsafe_set(start + i - from + 22 * stride, a9 - b9)
    let e7 = eo.h * 5.101148619F
    let o7 = oo.h * 5.101148619F
    let a7 = ee.h + e7
    let b7 = (oe.h + o7) * 0.6748083415F
    dst.unsafe_set(start + i - from + 7 * stride, a7 + b7)
    dst.unsafe_set(start + i - from + 24 * stride, a7 - b7)
    let a8 = ee.h - e7
    let b8 = (oe.h - o7) * 0.744536271F
    dst.unsafe_set(start + i - from + 8 * stride, a8 + b8)
    dst.unsafe_set(start + i - from + 23 * stride, a8 - b8)
  }
}

///|
fn synthesize(
  a : FixedArray[Float],
  from : Int32,
  n : Int32,
  step : Int32,
  scratch : Int32,
  precise : Bool,
  dst : FixedArray[Float],
  start : Int32,
  stride : Int32,
) -> Unit {
  if n <= 8 || (!precise && n == 16) {
    short_idct(a, from, n, step, dst, start, stride)
    return
  }
  if !precise && n == 32 {
    line32(a, from, step, dst, start, stride)
    return
  }
  let half = n >> 1
  let odd = scratch + half * step
  for x in 0..<step {
    a.unsafe_set(scratch + x, a.unsafe_get(from + x))
    a.unsafe_set(odd + x, a.unsafe_get(from + step + x) * 1.41421356F)
  }
  for y in 1..<half {
    let i = from + 2 * y * step
    for x in 0..<step {
      a.unsafe_set(scratch + y * step + x, a.unsafe_get(i + x))
      a.unsafe_set(
        odd + y * step + x,
        a.unsafe_get(i + x - step) + a.unsafe_get(i + x + step),
      )
    }
  }
  let free = scratch + n * step
  synthesize(a, scratch, half, step, free, precise, a, scratch, step)
  synthesize(a, odd, half, step, free, precise, a, odd, step)
  for y in 0..<half {
    let factor = fold_scale[half + y]
    for x in 0..<step {
      let i = y * step + x
      let f = a.unsafe_get(scratch + i)
      let g = a.unsafe_get(odd + i)
      dst.unsafe_set(start + y * stride + x, mul_add(g, factor, f))
      dst.unsafe_set(start + (n - y - 1) * stride + x, mul_add(g, -factor, f))
    }
  }
}

///|
fn transpose_rect(
  src : FixedArray[Float],
  target : FixedArray[Float],
  w : Int32,
  h : Int32,
) -> Unit {
  for y in 0..<h {
    for x in 0..<w {
      target.unsafe_set(x * h + y, src.unsafe_get(y * w + x))
    }
  }
}

///|
// The frequency domain always has its longer dimension horizontal.
// A square stores vertical frequencies in the contiguous dimension.
fn idct_rect(
  coeff : FixedArray[Float],
  tmp : FixedArray[Float],
  w : Int32,
  h : Int32,
  dst : FixedArray[Float],
  start : Int32,
  row : Int32,
  precise~ : Bool = false,
) -> Unit {
  let area = w * h
  let capacity = if w > 8 || h > 8 { 3 * area } else { area }
  guard coeff.length() >= capacity &&
    tmp.length() >= capacity &&
    start >= 0 &&
    row >= w &&
    start + (h - 1) * row + w <= dst.length() else {
    abort("internal transform extent")
  }
  let wide = w > h
  let t = if wide { tmp } else { coeff }
  let v = if wide { coeff } else { tmp }
  if wide {
    transpose_rect(coeff, t, w, h)
  }
  synthesize(t, 0, w, h, area, precise, t, 0, h)
  transpose_rect(t, v, h, w)
  synthesize(v, 0, h, w, area, precise, dst, start, row)
}

///|
// Analysis of the reduced image followed by compensation for the
// three 2:1 box filters in each direction. Index k is measured on
// the full (8*n) grid, while the DCT itself only has n samples.
let dc_basis : FixedArray[FixedArray[Float]] = FixedArray::makei(6, log => {
  let n = 1 << log
  FixedArray::makei(n * n, i => {
    let k = i / n
    let t = 3.141592653589793 * k.to_double() / n.to_double()
    let dc = if k == 0 { 1.0 } else { 1.4142135623730951 }
    let scale = @math.cos(t / 16.0) * @math.cos(t / 8.0) * @math.cos(t / 4.0)
    Float::from_double(
      dc * @math.cos(t * ((i % n).to_double() + 0.5)) / (n.to_double() * scale),
    )
  })
})

///|
fn dc_frequencies(
  low : FixedArray[Float],
  at : Int32,
  step : Int32,
  w : Int32,
  h : Int32,
  a : FixedArray[Float],
  tmp : FixedArray[Float],
) -> Unit {
  if w * h == 1 {
    a[0] = low[at]
    return
  }
  let bx = dc_basis[w.ctz()]
  let by = dc_basis[h.ctz()]
  for k in 0..<h {
    for x in 0..<w {
      let mut sum = 0.0F
      if h >= 8 {
        for j in 0..<(h / 2) {
          let v = low[at + j * step + x]
          let b = low[at + (h - 1 - j) * step + x]
          sum = mul_add(
            if (k & 1) == 0 {
              v + b
            } else {
              v - b
            },
            by[k * h + j],
            sum,
          )
        }
      } else {
        for j in 0..<h {
          sum += low[at + j * step + x] * by[k * h + j]
        }
      }
      tmp[k * w + x] = sum
    }
  }
  for y in 0..<h {
    for k in 0..<w {
      let mut sum = 0.0F
      if w >= 8 {
        for j in 0..<(w / 2) {
          let v = tmp[y * w + j]
          let b = tmp[y * w + (w - 1 - j)]
          sum = mul_add(
            if (k & 1) == 0 {
              v + b
            } else {
              v - b
            },
            bx[k * w + j],
            sum,
          )
        }
      } else {
        for j in 0..<w {
          sum += tmp[y * w + j] * bx[k * w + j]
        }
      }
      a[if w > h { y * w * 8 + k } else { k * h * 8 + y }] = sum
    }
  }
}
