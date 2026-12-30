// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn Reader::aux(
  self : Reader,
  tree : Model?,
  stream : Int32,
  dims : FixedArray[(Int32, Int32)],
) -> FixedArray[FixedArray[Int32]] raise DecodeError {
  let global = self.flag()
  let weights = self.weights()
  guard self.take(2) == 0 else { raise Unsupported("auxiliary transform") }
  let model = if global {
    guard tree is Some(m) else { raise Invalid("missing global tree") }
    m
  } else {
    self.model()
  }
  let model = if weights is None { model } else { { ..model, weights, } }
  let mut size = 0
  let mut stride = 0
  for (w, h) in dims {
    size += w * h
    stride = stride.max(w)
  }
  let codes = model.code.start(self, size~, stride~)
  let planes : FixedArray[FixedArray[Int32]] = FixedArray::make(dims.length(), [])
  let before = []
  for c = 0; c < dims.length(); c = c + 1 {
    let (w, h) = dims[c]
    let data = FixedArray::make(w * h, 0)
    let channel = Channel::{ data, start: 0, w, h, shift: 0, }
    model.plane(codes, stream, before, channel)
    before.push(channel)
    planes[c] = data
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
  extra : Extras?,
) -> VRegion raise DecodeError {
  let r = self.parts[if self.parts.length() == 1 { 0 } else { 1 + index }]
  let across = (self.width + 2047) >> 11
  let (gw, gh) = self.grid()
  let w = gw - 256 * (index % across)
  let h = gh - 256 * (index / across)
  let width = w.min(256)
  let height = h.min(256)
  let precision = if self.base is None { r.take(2) } else { 0 }
  let (sx, sy) = self.chroma_shift()
  let dims = (width >> sx, height >> sy)
  let low = if self.base is None {
    r.aux(q.model, 1 + index, [(width, height), dims, dims])
  } else {
    []
  }
  if self.sampling != 0 {
    for c in 1..<3 {
      let src = low[c]
      low[c] = FixedArray::makei(width * height, i => {
        src[((i / width) >> sy) * (width >> sx) + ((i % width) >> sx)]
      })
    }
  }
  if extra is Some(e) {
    e.read_group(r, self, q.model, index, -1)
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
