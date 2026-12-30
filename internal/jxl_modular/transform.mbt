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
  // An index can replace one channel or the entire set. Partial
  // multi-channel palettes would require moving the trailing planes.
  guard first >= 0 &&
    count <= channels - first &&
    (count == 1 || count == channels) else {
    raise Unsupported("palette channels")
  }
  let colors = match self.take(2) {
    0 => self.take(8)
    1 => 256 + self.take(10)
    2 => 1280 + self.take(12)
    _ => 5376 + self.take(16)
  }
  guard colors > 0 && self.take(2) == 0 && self.take(4) == 0 else {
    raise Unsupported("delta palette")
  }
  self.budget.reserve(count * colors)
  {
    channel: first,
    count,
    colors,
    entries: FixedArray::make(count * colors, 0),
  }
}

///|
fn Reader::transforms(
  self : Reader,
  channels : Int32,
) -> (Array[Palette], Bool, Int32) raise DecodeError {
  let count = match self.take(2) {
    0 => 0
    1 => 1
    2 => 2 + self.take(4)
    _ => 18 + self.take(8)
  }
  guard count <= 4 else { raise Unsupported("transform count") }
  let palettes = []
  let mut rct = false
  let mut planes = channels
  for i in 0..<count {
    let id = self.take(2)
    guard id <= 1 else { raise Unsupported("Modular transform") }
    guard self.take(2) == 0 else { raise Unsupported("transform channel") }
    let first = self.take(3) - palettes.length()
    if id == 0 {
      guard first == 0 && planes == 3 && self.take(2) == 0 && i + 1 == count else {
        raise Unsupported("RCT variant or order")
      }
      rct = true
    } else {
      let palette = self.palette(first, planes)
      guard palette.count == 1 || palettes.is_empty() else {
        raise Unsupported("nested multi-channel palette")
      }
      palettes.push(palette)
      planes -= palette.count - 1
    }
  }
  (palettes, rct, planes)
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
fn Group::expand(
  self : Group,
  data : FixedArray[Int32],
  size : Int32,
) -> Unit raise DecodeError {
  if self.rct {
    for i in 0..<size {
      let rgb = unmix(data[i], data[size + i], data[2 * size + i])
      data[i] = rgb.red
      data[size + i] = rgb.green
      data[2 * size + i] = rgb.blue
    }
  }
  for i = self.palettes.length() - 1; i >= 0; i = i - 1 {
    let p = self.palettes[i]
    let base = size * p.channel
    for j in base..<(base + size) {
      let index = data[j]
      guard index >= 0 && index < p.colors else {
        raise Unsupported("implicit palette entry")
      }
      data[j] = p.entries[index]
      for c in 1..<p.count {
        data[j + size * c] = p.entries[index + p.colors * c]
      }
    }
  }
}
