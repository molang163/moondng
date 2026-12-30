// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Reversible YCoCg-R (Modular RCT 6). Compute one signed channel at a
// time so the encoder never needs a full transformed RGB tile.
#inline
fn ycocg(data : FixedArray[UInt16], i : Int32, c : Int32) -> Int32 {
  let blue = data[i + 2].to_int()
  let co = data[i].to_int() - blue
  if c == 1 {
    return co
  }
  let tmp = blue + (co >> 1)
  let cg = data[i + 1].to_int() - tmp
  if c == 0 {
    tmp + (cg >> 1)
  } else {
    cg
  }
}

///|
// A group refers directly to its input rows. Predictions start afresh
// at each group boundary. The colour transform is shared by the frame.
priv struct Pixels {
  data : FixedArray[UInt16]
  width : Int32
  height : Int32
  channels : Int32
}

///|
#inline
fn Pixels::residuals(
  self : Pixels,
  group : Int32,
  rct : Bool,
  visit : (Int32, Int32, Int32) -> Unit,
) -> Unit {
  let nx = (self.width + 255) / 256
  let x0 = group % nx * 256
  let y0 = group / nx * 256
  let width = (self.width - x0).min(256)
  let height = (self.height - y0).min(256)
  let prev = FixedArray::make(width, 0)
  for c in 0..<self.channels {
    for y in 0..<height {
      let row = ((y0 + y) * self.width + x0) * self.channels
      let mut w = if y > 0 { prev[0] } else { 0 }
      let mut nw = w
      for x in 0..<width {
        let i = row + x * self.channels
        let n = prev[x]
        let prediction = if x == 0 || y == 0 {
          w
        } else {
          (w + n - nw).clamp(min=w.min(n), max=w.max(n))
        }
        nw = n
        w = if rct { ycocg(self.data, i, c) } else { self.data[i + c].to_int() }
        prev[x] = w
        let d = w - prediction
        let u = (d << 1) ^ (d >> 31)
        if u < 4 {
          visit(u, 0, 0)
        } else {
          let extra = 30 - u.clz()
          let token = 4 + 2 * (extra - 1) + ((u >> extra) & 1)
          visit(token, extra, u & ((1 << extra) - 1))
        }
      }
    }
  }
}

///|
priv struct Group {
  header : Bits
  code : Code
  size : Int32
}

///|
priv struct Frame {
  groups : FixedArray[Group]
  rct : Bool
  size : Int32
}

///|
// Count bytes before allocating the codestream. Only the small coding
// tables survive this pass, not the transformed samples or residuals.
fn Pixels::plan(self : Pixels, rct : Bool) -> Frame {
  let n = (self.width + 255) / 256 * ((self.height + 255) / 256)
  let mut total = 0
  let groups = FixedArray::makei(n, i => {
    let b = Bits::new()
    b.group_header(n == 1, n == 1 && rct)
    let count = FixedArray::make(if rct { 36 } else { 34 }, 0)
    self.residuals(i, rct, (token, _, _) => count[token] += 1)
    let code = b.prefix(count.copy())
    let mut bits = b.out.length() * 8 + b.used
    for token, freq in count {
      let extra = if token < 4 { 0 } else { (token >> 1) - 1 }
      bits += (code.depth[token] + extra) * freq
    }
    let size = (bits + 7) / 8
    total += size
    Group::{ header: b, code, size, }
  })
  { groups, rct, size: total, }
}

///|
fn Pixels::emit(self : Pixels, frame : Frame, header : Bytes) -> Bytes {
  let out = FixedArray::make(header.length() + frame.size, b'\x00')
  out.blit_from_bytes(0, header, 0, header.length())
  let mut pos = header.length()
  for i, group in frame.groups {
    let { header: h, code, size, } = group
    let b : Bits = {
      out: @buffer.Buffer(capacity=size),
      word: h.word,
      used: h.used,
    }
    b.out.write_bytesview(h.out.to_bytes())
    self.residuals(i, frame.rct, (token, extra, value) => {
      b.put(code.depth[token], code.bits[token])
      b.put(extra, value)
    })
    b.align()
    out.blit_from_bytes(pos, b.out.to_bytes(), 0, size)
    pos += size
  }
  // The private array has no other owners and is never mutated again.
  out.unsafe_reinterpret_as_bytes()
}
