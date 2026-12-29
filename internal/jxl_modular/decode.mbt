// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Samples are interleaved, right-aligned and in stored order. When the
/// header indicates binary16, the samples contain the raw 16-bit words.
pub struct Image {
  header : Header
  samples : FixedArray[UInt16]
}

///|
priv struct Group {
  model : Model
  rct : Bool
  palettes : Array[Palette]
  planes : Int32
}

///|
fn Reader::group(
  self : Reader,
  shared : Model?,
  channels : Int32,
) -> Group raise DecodeError {
  let reuse = self.flag()
  guard self.flag() else { raise Unsupported("weighted predictor parameters") }
  let (palettes, rct, planes) = self.transforms(channels)
  let model = if reuse {
    guard shared is Some(m) else { raise Invalid("missing shared tree") }
    m
  } else {
    self.model()
  }
  { model, rct, palettes, planes, }
}

///|
fn Reader::end_section(self : Reader) -> Unit raise DecodeError {
  self.align()
  // Several camera encoders reserve an entire 1025-byte global
  // section and zero the part after the shared tables.
  for i in (self.bit >> 3)..<self.input.length() {
    guard self.input[i] == 0 else { raise Invalid("unused group bytes") }
  }
}

///|
#inline
fn gradient(west : Int32, north : Int32, nw : Int32) -> Int32 {
  if nw >= west.max(north) {
    west.min(north)
  } else if nw <= west.min(north) {
    west.max(north)
  } else {
    west + north - nw
  }
}

///|
fn Group::reconstruct(
  self : Group,
  r : Reader,
  stream : Int32,
  w : Int32,
  h : Int32,
  channels : Int32,
  planes : FixedArray[Int32],
) -> Unit raise DecodeError {
  let symbols = self.model.code.start(r, pixels=true)
  // Palette planes appear at the front in reverse transform order.
  let count = self.palettes.length()
  for i in 0..<count {
    let p = self.palettes[count - i - 1]
    self.plane(symbols, stream, i, p.colors, p.count, p.entries, 0)
  }
  for c in 0..<channels {
    self.plane(symbols, stream, c + count, w, h, planes, c * w * h)
  }
  symbols.finish()
  r.end_section()
}

///|
fn Group::plane(
  self : Group,
  symbols : Symbols,
  stream : Int32,
  c : Int32,
  w : Int32,
  h : Int32,
  planes : FixedArray[Int32],
  base : Int32,
) -> Unit raise DecodeError {
  let (ctx, predictor, offset, scale) = self.model.rule(c, stream)
  if predictor == 6 {
    guard scale == 1 && offset == 0 else {
      raise Unsupported("weighted scaling")
    }
    Weighted::new(w).plane(symbols, self.model, ctx, w, h, planes, base)
    return
  }
  for y in 0..<h {
    let row = base + y * w
    let mut west = if y == 0 { 0 } else { planes[row - w] }
    let mut nw = west
    for x in 0..<w {
      let i = row + x
      let north = if y == 0 { west } else { planes[i - w] }
      let pred = if predictor == 9 {
        if x < 2 {
          west
        } else {
          planes[i - 2]
        }
      } else if y == 0 || x == 0 {
        west
      } else {
        gradient(west, north, nw)
      }
      nw = north
      let residual = unpack_signed(symbols.read(ctx))
      if scale == 1 && offset == 0 {
        west = pred + residual
        guard west.abs() <= 131071 else {
          raise LimitExceeded("prediction range")
        }
      } else {
        let v = pred.to_int64() +
          offset.to_int64() +
          residual.to_int64() * scale.to_int64()
        guard v >= -131071 && v <= 131071 else {
          raise LimitExceeded("prediction range")
        }
        west = v.to_int()
      }
      planes[i] = west
    }
  }
}

///|
fn Image::store(
  self : Image,
  planes : FixedArray[Int32],
  x0 : Int32,
  y0 : Int32,
  w : Int32,
  h : Int32,
  main : Group,
) -> Unit raise DecodeError {
  let lim = 1 << self.header.bit_depth
  let size = w * h
  if !main.palettes.is_empty() {
    main.expand(planes, size)
  }
  let rct = main.rct && main.palettes.is_empty()
  for y in 0..<h {
    let row = (y0 + y) * self.header.width + x0
    if self.header.channels == 1 {
      for x in 0..<w {
        let value = planes[y * w + x]
        guard value >= 0 && value < lim else { raise Invalid("gray sample") }
        self.samples[row + x] = value.to_uint16()
      }
      continue
    }
    for x in 0..<w {
      let i = y * w + x
      let a = planes[i]
      let b = planes[i + size]
      let c = planes[i + 2 * size]
      let (red, green, blue) = if rct { unmix(a, b, c) } else { (a, b, c) }
      let max_bits = red | green | blue
      guard max_bits >= 0 && max_bits < lim else { raise Invalid("RGB sample") }
      let out = (row + x) * 3
      self.samples[out] = red.to_uint16()
      self.samples[out + 1] = green.to_uint16()
      self.samples[out + 2] = blue.to_uint16()
    }
  }
}

///|
/// Decode a complete, single-frame lossless Modular block.
pub fn decode(data : BytesView) -> Image raise DecodeError {
  let f = parse(data)
  let h = f.header
  let global = Reader::new(f.section(0))
  guard global.flag() else { raise Unsupported("LF dequantization") }
  let shared = if global.flag() { Some(global.model()) } else { None }
  let main = global.group(shared, h.channels)
  let side = h.group_size
  let nx = (h.width + side - 1) / side
  let group_start = f.offsets.length() - 1 - h.groups
  if h.groups > 1 {
    main.reconstruct(global, 0, 0, 0, 0, [])
    for i in 1..<group_start {
      guard f.section(i).is_empty() else { raise Unsupported("LF group data") }
    }
  }
  let image : Image = {
    header: h,
    samples: FixedArray::make(h.width * h.height * h.channels, 0),
  }
  let planes = FixedArray::make(
    h.width.min(side) * h.height.min(side) * h.channels,
    0,
  )
  if h.groups == 1 {
    main.reconstruct(global, 0, h.width, h.height, main.planes, planes)
    image.store(planes, 0, 0, h.width, h.height, main)
  } else {
    for i in 0..<h.groups {
      let x = i % nx * side
      let y = i / nx * side
      let w = side.min(h.width - x)
      let rows = side.min(h.height - y)
      let r = Reader::new(f.section(group_start + i), budget=global.budget)
      let part = r.group(shared, main.planes)
      guard !part.rct && part.palettes.is_empty() else {
        raise Unsupported("local group transform")
      }
      part.reconstruct(r, group_start - 1 + i, w, rows, main.planes, planes)
      image.store(planes, x, y, w, rows, main)
    }
  }
  image
}
