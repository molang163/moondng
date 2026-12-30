// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// A palette inserts a metadata plane before all existing channels.
// Its columns are colours, with one row per reconstructed component.
priv struct Palette {
  channel : Int32
  count : Int32
  colors : Int32
  deltas : Int32
  predictor : Int32
  entries : FixedArray[Int32]
}

///|
fn Reader::palette(
  self : Reader,
  first : Int32,
  channels : Int32,
) -> Palette raise DecodeError {
  let count = match self.take(2) {
    0 => 1
    1 => 3
    2 => 4
    _ => 1 + self.take(13)
  }
  guard first >= 0 && count <= channels - first else {
    raise Unsupported("palette channels")
  }
  let colors = match self.take(2) {
    0 => self.take(8)
    1 => 256 + self.take(10)
    2 => 1280 + self.take(12)
    _ => 5376 + self.take(16)
  }
  let deltas = match self.take(2) {
    0 => 0
    1 => 1 + self.take(8)
    2 => 257 + self.take(10)
    _ => 1281 + self.take(16)
  }
  let predictor = self.take(4)
  guard colors > 0 && predictor <= 13 else {
    raise Unsupported("delta palette")
  }
  self.budget.reserve(count * colors)
  {
    channel: first,
    count,
    colors,
    deltas,
    predictor,
    entries: FixedArray::make(count * colors, 0),
  }
}

///|
priv enum Transform {
  Mix(Int32, Int32)
  Lookup(Palette)
  Squeeze(Array[SplitStep])
}

///|
fn Reader::transforms(
  self : Reader,
  channels : Int32,
) -> (Array[Palette], Array[Transform], Int32) raise DecodeError {
  let count = match self.take(2) {
    0 => 0
    1 => 1
    2 => 2 + self.take(4)
    _ => 18 + self.take(8)
  }
  guard count <= 8 else { raise Unsupported("transform count") }
  let palettes = []
  let transforms = []
  let mut planes = channels
  for i in 0..<count {
    let id = self.take(2)
    if id == 2 {
      guard i + 1 == count else { raise Unsupported("transform after squeeze") }
      transforms.push(Squeeze(self.squeeze_steps(palettes.length())))
      continue
    }
    guard id <= 1 else { raise Unsupported("Modular transform") }
    guard self.take(2) == 0 else { raise Unsupported("transform channel") }
    let first = self.take(3) - palettes.length()
    if id == 0 {
      let kind = match self.take(2) {
        0 => 6
        1 => self.take(2)
        2 => 2 + self.take(4)
        _ => 10 + self.take(6)
      }
      guard first >= 0 && first + 3 <= planes && kind < 42 else {
        raise Unsupported("RCT channels or type")
      }
      transforms.push(Mix(first, kind))
    } else {
      let palette = self.palette(first, planes)
      palettes.push(palette)
      transforms.push(Lookup(palette))
      planes -= palette.count - 1
    }
  }
  (palettes, transforms, planes)
}

///|
#valtype
priv struct Triple {
  red : Int32
  green : Int32
  blue : Int32
}

///|
#inline
fn unmix(y : Int32, co : Int32, cg : Int32) -> Triple {
  let t = y - (cg >> 1)
  let blue = t - (co >> 1)
  { red: blue + co, green: t + cg, blue, }
}

///|
// H.6.3. Decode the residuals before permuting the channels. For the
// average predictor the third value is already in the original domain.
fn undo_mix(
  data : FixedArray[Int32],
  size : Int32,
  first : Int32,
  id : Int32,
) -> Unit {
  let order = id / 7
  let op = id % 7
  let dst0 = (first + order % 3) * size
  let dst1 = (first + (order + 1 + order / 3) % 3) * size
  let dst2 = (first + (order + 2 - order / 3) % 3) * size
  for i in 0..<size {
    let j = first * size + i
    let a = data[j]
    let b = data[j + size]
    let c = data[j + 2 * size]
    if op == 6 {
      let rgb = unmix(a, b, c)
      data[dst0 + i] = rgb.red
      data[dst1 + i] = rgb.green
      data[dst2 + i] = rgb.blue
    } else {
      let last = if (op & 1) == 1 { a + c } else { c }
      let pred = match op / 2 {
        1 => a
        2 => (a + last) >> 1
        _ => 0
      }
      data[dst0 + i] = a
      data[dst1 + i] = b + pred
      data[dst2 + i] = last
    }
  }
}

///|
// H.6.4. Two virtual colour cubes follow the explicit entries.
// The first samples the centres of four bins; the second includes
// both endpoints and therefore has five levels per component.
fn implicit_colour(
  i : Int32,
  c : Int32,
  depth : Int32,
) -> Int32 raise DecodeError {
  guard i >= 0 && depth > 0 && c < 4 else {
    raise Unsupported("implicit palette entry")
  }
  let max = (1 << depth) - 1
  if i < 64 {
    return ((i >> (2 * c)) & 3) * max / 4 + (1 << (depth - 3).max(0))
  }
  let mut k = i - 64
  for _ in 0..<c {
    k /= 5
  }
  k % 5 * max / 4
}

///|
// ISO/IEC 18181-1 H.6.4. Pack each signed triplet with a bias
// of 128 in three 9-bit fields. Odd offsets use the positive sign.
// Four triplets differ in the public preview text. Their signed
// components follow the paired indices measured with djxl (VARDCT.md).
let delta_colours : FixedArray[Int32] = [
  0x2010080, 0x2110884, 0x201008b, 0x1cd0080, 0x200e880, 0x1d8ec76, 0x1b8dc6e, 0x194ca65,
  0x200dc6e, 0x1810080, 0x2010060, 0x16cb65b, 0x180c080, 0x2b53098, 0x2c964b2, 0x1a0d053,
  0x14ca668, 0x1a0d080, 0x200bc5e, 0x1a10068, 0x1a0a653, 0x30180c0, 0x1810060, 0x200c080,
  0x2810060, 0x1a0a668, 0x2b530ad, 0x14cd098, 0x260d053, 0x341a0d0, 0x20100c0, 0x1010080,
  0x1008080, 0x2b4d068, 0x381c0e0, 0x20180c0, 0x1a0d0ad, 0x200bca2, 0x3c1e0f0, 0x14ca698,
  0x1a15aad, 0x280c080, 0x2b4d098, 0x381c080, 0x260d0ad, 0x1a0a698, 0x260a668, 0x2008080,
  0x20100e0, 0x4020100, 0x30100c0, 0x4422110, 0x201c0e0, 0x290b85c, 0x14cd0ad, 0x1a0a6ad,
  0x0810080, 0x4020080, 0x201c080, 0x14d30ad, 0x2010000, 0x260a698, 0x14d3053, 0x10100c0,
  0x10080c0, 0x38100e0, 0x260a6ad, 0x14d5a98, 0x10180c0, 0x2020100, 0x0010080, 0x14d5a68,
]

///|
fn Palette::entry(
  p : Palette,
  index : Int32,
  c : Int32,
  depth : Int32,
) -> Int32 raise DecodeError {
  if index < 0 {
    if c >= 3 {
      return 0
    }
    guard depth > 0 else { raise Unsupported("delta bit depth") }
    let k = (index ^ -1) % 143
    let triplet = delta_colours[(k + 1) >> 1]
    let value = (((triplet >> (c * 9)) & 511) - 128) <<
      (depth.min(24) - 8).max(0)
    return if (k & 1) == 0 { -value } else { value }
  }
  if index < p.colors {
    return p.entries[index + p.colors * c]
  }
  implicit_colour(index - p.colors, c, depth)
}

///|
fn ModularGroup::expand(
  self : ModularGroup,
  data : FixedArray[Int32],
  w : Int32,
  h : Int32,
) -> Unit raise DecodeError {
  let size = w * h
  let mut n = self.planes
  for i = self.transforms.length() - 1; i >= 0; i = i - 1 {
    match self.transforms[i] {
      Mix(first, id) => undo_mix(data, size, first, id)
      Lookup(p) => {
        let base = size * p.channel
        // Move any following planes right, then restore the index plane last.
        if p.count > 1 {
          for j = n * size - 1; j >= base + size; j = j - 1 {
            data[j + (p.count - 1) * size] = data[j]
          }
          n += p.count - 1
        }
        for c = p.count - 1; c >= 0; c = c - 1 {
          let start = base + c * size
          if p.predictor == 0 {
            for j in 0..<size {
              data[start + j] = p.entry(data[base + j], c, self.depth)
            }
          } else {
            let dst : Channel = { data, start, w, h, shift: 0, }
            self.model.predict(Indexed(p, c, self.depth), dst, [], 0, 0)
          }
        }
      }
      Squeeze(_) => () // restored while reading the differently sized planes
    }
  }
}
