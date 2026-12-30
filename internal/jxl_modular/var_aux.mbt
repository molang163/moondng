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
fn Model::aux_plane(
  self : Model,
  bits : Symbols,
  w : Int32,
  h : Int32,
  plane : Int32,
  stream : Int32,
) -> FixedArray[Int32] raise DecodeError {
  let a = FixedArray::make(w * h, 0)
  let first = self.channel_root(plane, stream)
  if self.all_weighted(first) {
    Weighted::new(w).plane(bits, self, -1, w, h, a, 0, root=first)
    return a
  }
  let mixed = self.uses_history(first)
  let errors = Weighted::new(if mixed { w } else { 0 }).errors
  for y in 0..<h {
    let row = y * w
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
        )
      }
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
              _ => raise Unsupported("auxiliary property \{p}")
            }
            node = if v > t { c } else { c + 1 }
          }
          Leaf(ctx, p, bias, mul) => {
            let pred = match p {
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
            a[i] = unpack_signed(bits.read(ctx)) * mul + bias + pred
            break
          }
        }
      }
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
  a
}

///|
fn Reader::aux(
  self : Reader,
  tree : Model?,
  stream : Int32,
  dims : FixedArray[(Int32, Int32)],
) -> FixedArray[FixedArray[Int32]] raise DecodeError {
  let global = self.flag()
  guard self.flag() else { raise Unsupported("custom auxiliary weights") }
  guard self.take(2) == 0 else { raise Unsupported("auxiliary transform") }
  let model = if global {
    guard tree is Some(m) else { raise Invalid("missing global tree") }
    m
  } else {
    self.model(general=true)
  }
  let mut size = 0
  let mut stride = 0
  for (w, h) in dims {
    size += w * h
    stride = stride.max(w)
  }
  let codes = model.code.start(self, size~, stride~)
  let planes : FixedArray[FixedArray[Int32]] = FixedArray::make(dims.length(), [])
  for c = 0; c < dims.length(); c = c + 1 {
    let (w, h) = dims[c]
    planes[c] = model.aux_plane(codes, w, h, c, stream)
  }
  codes.finish()
  planes
}

///|
priv struct VRegion {
  width : Int32
  height : Int32
  precision : Int32
  low : FixedArray[FixedArray[Int32]]
  meta : FixedArray[FixedArray[Int32]]
}

///|
fn VFrame::region(
  self : VFrame,
  q : VQuant,
  index : Int32,
) -> VRegion raise DecodeError {
  let r = self.parts[if self.parts.length() == 1 { 0 } else { 1 + index }]
  let across = (self.width + 2047) >> 11
  let (gw, gh) = self.grid()
  let w = gw - 256 * (index % across)
  let h = gh - 256 * (index / across)
  let width = w.min(256)
  let height = h.min(256)
  let precision = r.take(2)
  let (sx, sy) = self.chroma_shift()
  let dims = (width >> sx, height >> sy)
  let low = r.aux(q.model, 1 + index, [(width, height), dims, dims])
  if self.sampling != 0 {
    for c in 1..<3 {
      let src = low[c]
      low[c] = FixedArray::makei(width * height, i => {
        src[((i / width) >> sy) * (width >> sx) + ((i % width) >> sx)]
      })
    }
  }
  let count = 1 + r.take(32 - (width * height - 1).clz())
  guard count <= width * height else { raise Invalid("varblock count") }
  let cf = ((width + 7) >> 3, (height + 7) >> 3)
  let meta = r.aux(q.model, 1 + 2 * self.low_groups + index, [
    cf,
    cf,
    (count, 2),
    (width, height),
  ])
  if self.parts.length() > 1 {
    r.end_section()
  }
  { width, height, precision, low, meta, }
}
