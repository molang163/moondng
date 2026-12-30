// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn Model::channel_root(self : Model, plane : Int32, stream : Int32) -> Int32 {
  let mut i = 0
  while true {
    match self.nodes[i] {
      Split(0, v, j) => i = if plane > v { j } else { j + 1 }
      Split(1, v, j) => i = if stream > v { j } else { j + 1 }
      _ => return i
    }
  }
  i
}

///|
fn Model::all_weighted(self : Model, i : Int32) -> Bool {
  match self.nodes[i] {
    Split(15, _, j) => self.all_weighted(j) && self.all_weighted(j + 1)
    Leaf(_, 6, 0, 1) => true
    _ => false
  }
}

///|
fn Model::uses_history(self : Model, i : Int32) -> Bool {
  match self.nodes[i] {
    Split(15, _, _) | Leaf(_, 6, _, _) => true
    Split(_, _, j) => self.uses_history(j) || self.uses_history(j + 1)
    _ => false
  }
}

///|
// H.4.1. A property above 15 refers to the samples of earlier
// channels of equal dimensions. Palette tables have distinct shifts.
#valtype
priv struct Channel {
  data : FixedArray[Int32]
  start : Int32
  w : Int32
  h : Int32
  shift : Int32
}

///|
fn Channel::property(
  self : Channel,
  before : Array[Channel],
  index : Int32,
  x : Int32,
  y : Int32,
) -> Int32 {
  let mut skip = (index - 16) >> 2
  for k = before.length() - 1; k >= 0; k = k - 1 {
    let prev = before[k]
    if prev.w != self.w || prev.h != self.h || prev.shift != self.shift {
      continue
    }
    if skip > 0 {
      skip -= 1
      continue
    }
    let j = prev.start + y * self.w + x
    let a = prev.data
    let value = if (index & 2) == 0 {
      a[j]
    } else {
      let west = if x > 0 { a[j - 1] } else { 0 }
      let north = if y > 0 { a[j - self.w] } else { west }
      let nw = if x > 0 && y > 0 { a[j - self.w - 1] } else { west }
      a[j] - gradient(west, north, nw)
    }
    return if (index & 1) == 0 { value.abs() } else { value }
  }
  0
}

///|
// Delta palettes use the same neighbours and weighted history as the
// entropy-coded residuals, including the non-delta samples between them.
priv enum Residual {
  Coded(Symbols)
  Indexed(Palette, Int32, Int32)
}

///|
fn Model::predict(
  self : Model,
  residual : Residual,
  channel : Channel,
  before : Array[Channel],
  stream : Int32,
  first : Int32,
) -> Unit raise DecodeError {
  let plane = before.length()
  let { data: a, w, h, start, .. } = channel
  let mixed = match residual {
    Coded(_) => self.uses_history(first)
    Indexed(p, _, _) => p.predictor == 6
  }
  let errors = Weighted::new(if mixed { w } else { 0 }).errors
  for y in 0..<h {
    let row = start + y * w
    let mut previous = 0
    let mut left = errors[0]
    let mut last = left
    let row_start = 1 + (y & 1) * w
    let above = 2 + w - row_start
    for x in 0..<w {
      let i = row + x
      let west = if x > 0 { a[i - 1] } else if y > 0 { a[i - w] } else { 0 }
      let n = if y > 0 { a[i - w] } else { west }
      let nw = if x > 0 && y > 0 { a[i - w - 1] } else { west }
      let ne = if y > 0 && x + 1 < w { a[i - w + 1] } else { n }
      let nn = if y > 1 { a[i - 2 * w] } else { n }
      let ww = if x > 1 { a[i - 2] } else { west }
      let mut guess = errors[0]
      let mut error = 0
      if mixed {
        let pos = above + x
        let up = errors[pos]
        let ul = if x == 0 { up } else { errors[pos - 1] }
        let ur = if x + 1 == w { up } else { errors[pos + 1] }
        error = strongest(
          strongest(left.delta, up.delta),
          strongest(ul.delta, ur.delta),
        )
        guess = forecast(
          west << 3,
          n << 3,
          ne << 3,
          ul,
          up,
          ur,
          left,
          last,
          if x + 1 == w {
            1
          } else {
            0
          },
          self.weights,
          nw << 3,
          nn << 3,
        )
      }
      let mut mode = 0
      let mut value = 0
      match residual {
        Indexed(p, c, depth) => {
          let index = a[p.channel * w * h + y * w + x]
          value = p.entry(index, c, depth)
          if index < p.deltas {
            mode = p.predictor
          }
        }
        Coded(bits) => {
          let mut node = first
          while true {
            match self.nodes[node] {
              Split(p, t, c) => {
                let v = match p {
                  0 => plane
                  1 => stream
                  2 => y
                  3 => x
                  4 => n.abs()
                  5 => west.abs()
                  6 => n
                  7 => west
                  8 => west - previous
                  9 => west + n - nw
                  10 => west - nw
                  11 => nw - n
                  12 => n - ne
                  13 => n - nn
                  14 => west - ww
                  15 => error
                  _ => channel.property(before, p, x, y)
                }
                node = if v > t { c } else { c + 1 }
              }
              Leaf(ctx, p, bias, mul) => {
                value = unpack_signed(bits.read(ctx)) * mul + bias
                mode = p
                break
              }
            }
          }
        }
      }
      let pred = match mode {
        0 => 0
        1 => west
        2 => n
        3 => (west + n) / 2
        4 => if (n - nw).abs() < (west - nw).abs() { west } else { n }
        5 => gradient(west, n, nw)
        6 => (guess.delta + 3) >> 3
        7 => ne
        8 => nw
        9 => ww
        10 => (west + nw) / 2
        11 => (n + nw) / 2
        12 => (n + ne) / 2
        13 => {
          let nee = if y > 0 && x + 2 < w { a[i - w + 2] } else { ne }
          (6 * n - 2 * nn + 7 * west + ww + nee + 3 * ne + 8) / 16
        }
        _ => raise Unsupported("prediction mode")
      }
      a[i] = value + pred
      if mixed {
        guard a[i] >= -131071 && a[i] <= 131071 else {
          raise Unsupported("wide adaptive sample")
        }
        last = left
        left = guess.record(a[i] << 3)
        errors[row_start + x] = left
      }
      previous = west + n - nw
    }
  }
}
