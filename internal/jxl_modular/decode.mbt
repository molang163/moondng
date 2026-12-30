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
/// Interleaved sample storage. The capacity counts values, not bytes.
/// A decoder failure can leave a partially written buffer.
pub(open) trait Output {
  fn capacity(Self) -> Int32
  fn op_set(Self, Int32, UInt16) -> Unit
}

///|
pub impl Output for FixedArray[UInt16] with fn capacity(self) {
  self.length()
}

///|
pub impl Output for FixedArray[UInt16] with fn op_set(self, i, value) {
  self[i] = value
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
  general~ : Bool = false,
) -> Group raise DecodeError {
  let reuse = self.flag()
  guard self.flag() else { raise Unsupported("weighted predictor parameters") }
  let (palettes, rct, planes) = self.transforms(channels)
  let model = if reuse {
    guard shared is Some(m) else { raise Invalid("missing shared tree") }
    m
  } else {
    self.model(general~)
  }
  { model, rct, palettes, planes, }
}

///|
fn Reader::end_section(self : Reader) -> Unit raise DecodeError {
  // Several camera encoders reserve an entire 1025-byte global
  // section and zero the part after the shared tables. Leave other
  // section tails to the general reader. Header alignment stays strict.
  guard self.take(-self.bit & 7) == 0 else {
    raise Unsupported("nonzero group padding")
  }
  for i in (self.bit >> 3)..<self.input.length() {
    guard self.input[i] == 0 else { raise Unsupported("unused group bytes") }
  }
}

///|
#inline
fn gradient(west : Int32, north : Int32, nw : Int32) -> Int32 {
  (west + north - nw).max(west.min(north)).min(west.max(north))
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
  let code = symbols.code
  if predictor == 5 &&
    scale == 1 &&
    offset == 0 &&
    !code.tables.is_empty() &&
    code.configs[code.contexts[ctx]].split == 0 {
    symbols.gradient_plane(ctx, w, h, planes, base)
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
        guard west.abs() <= 131071 else { raise Unsupported("wide prediction") }
      } else {
        let v = pred.to_int64() +
          offset.to_int64() +
          residual.to_int64() * scale.to_int64()
        guard v >= -131071 && v <= 131071 else {
          raise Unsupported("wide prediction")
        }
        west = v.to_int()
      }
      planes[i] = west
    }
  }
}

///|
// With a zero HybridUint split a literal's token is its bit length.
// Keep enough bits for a ten-bit prefix and up to 16 following bits.
// Longer prefixes, runs and larger integers use the regular reader.
fn Symbols::gradient_plane(
  self : Symbols,
  ctx : Int32,
  w : Int32,
  h : Int32,
  planes : FixedArray[Int32],
  base : Int32,
) -> Unit raise DecodeError {
  let code = self.code
  let table = code.tables[code.contexts[ctx]].entries
  // A short code occupies every suffix in the table. Look at the first
  // 1024 slots to keep the common entries hot, and read longer codes from
  // the full table using the regular decoder.
  let mask = (table.length() - 1).min(1023)
  let fast = code.first_run.min(18)
  let src = self.r.input
  let mut pos = self.r.bit
  let mut last = self.last
  let mut remaining = self.remaining
  let mut window = 0UL
  let mut available = 0
  for y in 0..<h {
    let row = base + y * w
    let mut west = if y == 0 { 0 } else { planes[row - w] }
    let mut nw = west
    for i in row..<(row + w) {
      if remaining > 0 {
        remaining -= 1
      } else {
        if available < 26 {
          let byte = pos >> 3
          let word = if byte <= src.length() - 8 {
            src.unsafe_read_uint64_le(byte)
          } else {
            tail_word(src, byte)
          }
          window = word >> (pos & 7)
          available = 64 - (pos & 7)
        }
        let bits = window.to_int()
        // The power-of-two table has a slot for every masked index.
        let entry = table.unsafe_get(bits & mask)
        let token = entry >> 9
        let prefix = (entry >> 5) & 15
        if token < fast && prefix <= 10 {
          let top = 1 << token >> 1
          last = top | ((bits >> prefix) & (top - 1).max(0))
          let used = entry & 31
          pos += used
          window = window >> used
          available -= used
        } else {
          self.r.bit = pos
          self.remaining = 0
          self.last = last
          last = self.read(ctx)
          pos = self.r.bit
          available = 0
          remaining = self.remaining
        }
      }
      let north = if y == 0 { west } else { planes[i - w] }
      west = gradient(west, north, nw) + unpack_signed(last)
      guard west.abs() <= 131071 else { raise Unsupported("wide prediction") }
      planes[i] = west
      nw = north
    }
    guard pos <= src.length() * 8 else { raise Truncated("gradient row") }
  }
  self.r.bit = pos
  self.last = last
  self.remaining = remaining
}

///|
fn[T : Output] Header::store(
  self : Header,
  samples : T,
  planes : FixedArray[Int32],
  x0 : Int32,
  y0 : Int32,
  w : Int32,
  h : Int32,
  main : Group,
) -> Unit raise DecodeError {
  let lim = 1 << self.bit_depth
  let size = w * h
  if !main.palettes.is_empty() {
    main.expand(planes, size)
  }
  let rct = main.rct && main.palettes.is_empty()
  for y in 0..<h {
    let row = (y0 + y) * self.width + x0
    if self.channels == 1 {
      for x in 0..<w {
        let value = planes[y * w + x]
        guard value >= 0 && value < lim else {
          raise Unsupported("gray sample needs clipping")
        }
        samples[row + x] = value.to_uint16()
      }
      continue
    }
    for x in 0..<w {
      let i = y * w + x
      let a = planes[i]
      let b = planes[i + size]
      let c = planes[i + 2 * size]
      let { red, green, blue, } = if rct {
        unmix(a, b, c)
      } else {
        Triple::{ red: a, green: b, blue: c, }
      }
      let max_bits = red | green | blue
      guard max_bits >= 0 && max_bits < lim else {
        raise Unsupported("RGB sample needs clipping")
      }
      let out = (row + x) * 3
      samples[out] = red.to_uint16()
      samples[out + 1] = green.to_uint16()
      samples[out + 2] = blue.to_uint16()
    }
  }
}

///|
/// Decode a complete, single-frame lossless Modular block.
pub fn decode(data : BytesView) -> Image raise DecodeError {
  let f = parse(data)
  let h = f.header
  let samples : FixedArray[UInt16] = FixedArray::make(
    h.width * h.height * h.channels,
    0,
  )
  f.decode_pixels(samples)
  { header: h, samples, }
}

///|
/// Decode into exactly one stored raster. A successful call overwrites
/// every value. Discard the contents on error, including Unsupported.
pub fn[T : Output] decode_into(
  data : BytesView,
  out : T,
) -> Header raise DecodeError {
  // The caller already owns a bounded output. Larger rasters and codestreams
  // can be handled by a reader with wider offsets or different group limits.
  guard data.length() <= MAX_INPUT && out.capacity() <= MAX_SAMPLES else {
    raise Unsupported("block size")
  }
  let f = parse(data)
  let h = f.header
  guard out.capacity() == h.width * h.height * h.channels else {
    raise Invalid("output length")
  }
  f.decode_pixels(out)
  h
}

///|
fn[T : Output] Frame::decode_pixels(
  f : Frame,
  out : T,
) -> Unit raise DecodeError {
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
  let planes = FixedArray::make(
    h.width.min(side) * h.height.min(side) * h.channels,
    0,
  )
  if h.groups == 1 {
    main.reconstruct(global, 0, h.width, h.height, main.planes, planes)
    h.store(out, planes, 0, 0, h.width, h.height, main)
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
      h.store(out, planes, x, y, w, rows, main)
    }
  }
}
