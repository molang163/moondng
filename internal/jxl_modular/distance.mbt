// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Annex C ranks short backward offsets first by squared distance, then
// by horizontal displacement. For equal magnitude try the left side first.
let offsets_2d : FixedArray[(Int32, Int32)] = {
  let out = FixedArray::make(120, (0, 0))
  let mut n = 0
  for radius in 1..<=113 {
    for x in 0..<=8 {
      for y in 0..<=7 {
        if x * x + y * y == radius {
          out[n] = (x, y)
          n += 1
          if x > 0 && x < 8 && y > 0 {
            out[n] = (-x, y)
            n += 1
          }
        }
      }
    }
  }
  out
}

///|
// The circular buffer can be smaller than the maximum distance for
// streams with a known, short output. Tokens stored here are residuals,
// not reconstructed pixels. Copying one at a time permits overlap.
priv struct Backrefs {
  data : FixedArray[Int32]
  stride : Int32
  mut next : Int32
  mut source : Int32
}

///|
fn Backrefs::new(n : Int32, stride : Int32) -> Backrefs {
  let size = 1 << (32 - (n.min(1048576) - 1).clz())
  { data: FixedArray::make(size, 0), stride, next: 0, source: 0, }
}

///|
fn Backrefs::read(
  self : Backrefs,
  s : Symbols,
  ctx : Int32,
) -> Int32 raise DecodeError {
  let c = s.code
  let mask = self.data.length() - 1
  if s.remaining == 0 {
    let id = c.contexts[ctx]
    let t = s.token(id)
    if t < c.first_run {
      let value = c.configs[id].expand(s.r, t)
      self.data[self.next & mask] = value
      self.next += 1
      return value
    }
    let len = c.length.expand(s.r, t - c.first_run)
    guard len <= MAX_SAMPLES - c.min_run else {
      raise LimitExceeded("copy length")
    }
    s.remaining = len + c.min_run
    let d = c.contexts[c.contexts.length() - 1]
    let index = c.configs[d].expand(s.r, s.token(d))
    let distance = if self.stride == 0 {
      index.min(1048576) + 1
    } else if index < 120 {
      let (x, y) = offsets_2d[index]
      (self.stride * y + x).max(1)
    } else {
      index - 119
    }
    self.source = self.next - distance.min(self.next).min(1048576)
  }
  let value = self.data[self.source & mask]
  self.data[self.next & mask] = value
  self.source += 1
  self.next += 1
  s.remaining -= 1
  value
}
