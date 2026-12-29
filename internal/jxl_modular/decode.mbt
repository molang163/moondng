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
}

///|
fn Reader::group(
  self : Reader,
  shared : Model?,
  channels : Int32,
) -> Group raise DecodeError {
  let reuse = self.flag()
  guard self.flag() else { raise Unsupported("weighted predictor parameters") }
  let rct = match self.take(2) {
    0 => false
    1 => {
      guard self.take(2) == 0 else { raise Unsupported("Modular transform") }
      guard channels == 3 && self.take(7) == 0 else {
        raise Unsupported("RCT variant")
      }
      true
    }
    _ => raise Unsupported("multiple transforms")
  }
  let model = if reuse {
    guard shared is Some(m) else { raise Invalid("missing shared tree") }
    m
  } else {
    self.model()
  }
  { model, rct, }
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
  let symbols = self.model.code.start(r)
  for c in 0..<channels {
    let (ctx, predictor, offset, scale) = self.model.rule(c, stream)
    let base = c * w * h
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
        west = pred + offset + unpack_signed(symbols.read(ctx)) * scale
        planes[i] = west
      }
    }
  }
  symbols.finish()
  r.end_section()
}

///|
fn Image::store(
  self : Image,
  planes : FixedArray[Int32],
  x0 : Int32,
  y0 : Int32,
  w : Int32,
  h : Int32,
  rct : Bool,
) -> Unit raise DecodeError {
  let lim = 1 << self.header.bit_depth
  let size = w * h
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
      let (red, green, blue) = if rct {
        let t = a - (c >> 1)
        let blue = t - (b >> 1)
        (blue + b, t + c, blue)
      } else {
        (a, b, c)
      }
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
    global.end_section()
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
    main.reconstruct(global, 0, h.width, h.height, h.channels, planes)
    image.store(planes, 0, 0, h.width, h.height, main.rct)
  } else {
    for i in 0..<h.groups {
      let x = i % nx * side
      let y = i / nx * side
      let w = side.min(h.width - x)
      let rows = side.min(h.height - y)
      let r = Reader::new(f.section(group_start + i))
      let part = r.group(shared, h.channels)
      guard !part.rct || !main.rct else {
        raise Unsupported("nested colour transform")
      }
      part.reconstruct(r, group_start - 1 + i, w, rows, h.channels, planes)
      image.store(planes, x, y, w, rows, main.rct || part.rct)
    }
  }
  image
}
