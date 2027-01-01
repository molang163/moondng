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
priv struct ModularGroup {
  depth : Int32
  model : Model
  transforms : Array[Transform]
  palettes : Array[Palette]
  planes : Int32
}

///|
fn Reader::group(
  self : Reader,
  shared : Model?,
  channels : Int32,
  depth~ : Int32 = 0,
  local_tables? : GroupTables,
) -> ModularGroup raise DecodeError {
  let reuse = self.flag()
  let weights = self.weights()
  let (palettes, transforms, planes) = self.transforms(channels)
  let model = if reuse {
    guard shared is Some(m) else { raise Invalid("missing shared tree") }
    m
  } else {
    self.model(local_tables?)
  }
  let model = if weights is None { model } else { { ..model, weights, } }
  { depth, model, transforms, palettes, planes, }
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
fn ModularGroup::reconstruct(
  self : ModularGroup,
  r : Reader,
  stream : Int32,
  w : Int32,
  h : Int32,
  channels : Int32,
  planes : FixedArray[Int32],
  end~ : Bool = true,
) -> Unit raise DecodeError {
  let mut size = w * h * channels
  let mut stride = w
  for p in self.palettes {
    size += p.entries.length()
    stride = stride.max(p.colors)
  }
  let code = self.model.code
  let repeat = if code.min_run > 0 && code.ans.is_empty() && end {
    let id = code.contexts[code.contexts.length() - 1]
    let table = code.tables[id].entries
    table.length() == 1 && table[0] >> 9 == 1
  } else {
    false
  }
  let symbols = if code.min_run != 0 && !repeat {
    code.start(r, size~, stride~)
  } else {
    code.start(r, pixels=true)
  }
  let before = []
  // Palette planes appear at the front in reverse transform order.
  for i in 0..<self.palettes.length() {
    let p = self.palettes[self.palettes.length() - 1 - i]
    let channel = Channel::{
      data: p.entries,
      start: 0,
      w: p.colors,
      h: p.count,
      shift: -1,
    }
    // An implicit-only palette still occupies a channel number (H.6.4).
    if p.colors > 0 {
      self.model.plane(symbols, stream, before, channel)
    }
    before.push(channel)
  }
  if self.transforms.last() is Some(Squeeze(steps)) {
    guard channels > 0 else { raise Unsupported("grouped squeeze") }
    self.model.squeezed(symbols, stream, before, w, h, channels, steps, planes)
  } else {
    for c in 0..<channels {
      let channel = Channel::{ data: planes, start: c * w * h, w, h, shift: 0, }
      self.model.plane(symbols, stream, before, channel)
      before.push(channel)
    }
  }
  // The older renderer accepts some damaged ANS + LZ77 tails.
  // Never return a partial reconstruction as a valid independent decode.
  if code.min_run != 0 && !code.ans.is_empty() && symbols.state != 0x130000 {
    raise Unsupported("noncanonical ANS/LZ77 termination")
  }
  symbols.finish()
  if end {
    r.end_section()
  }
}

///|
fn Model::plane(
  self : Model,
  symbols : Symbols,
  stream : Int32,
  before : Array[Channel],
  channel : Channel,
) -> Unit raise DecodeError {
  let { data: planes, w, h, start: base, .. } = channel
  let first = self.channel_root(before.length(), stream)
  if self.weights is None && self.all_weighted(first) {
    Weighted::new(w).plane(symbols, self, w, h, planes, base, root=first)
    return
  }
  guard self.nodes[first] is Leaf(ctx, predictor, offset, scale) &&
    (predictor == 5 || predictor == 9) else {
    self.predict(Coded(symbols), channel, before, stream, first)
    return
  }
  let code = symbols.code
  if predictor == 5 &&
    scale == 1 &&
    offset == 0 &&
    symbols.copies is None &&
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
        guard west >= -131071 && west <= 131071 else {
          raise Unsupported("wide prediction")
        }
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
      guard west >= -131071 && west <= 131071 else {
        raise Unsupported("wide prediction")
      }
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
  main : ModularGroup,
) -> Unit raise DecodeError {
  let lim = 1 << self.bit_depth
  let size = w * h
  let rct = main.transforms.length() == 1 && main.transforms[0] is Mix(0, 6)
  if !rct {
    main.expand(planes, w, h)
  }
  for y in 0..<h {
    let row = (y0 + y) * self.width + x0
    if self.channels == 1 {
      for x in 0..<w {
        let value = planes[y * w + x]
        if value >= 0 && value < lim {
          samples[row + x] = value.to_uint16()
        } else {
          guard !self.floating else {
            raise Unsupported("wide binary16 sample")
          }
          samples[row + x] = value.clamp(min=0, max=lim - 1).to_uint16()
        }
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
      let out = (row + x) * 3
      if max_bits < 0 || max_bits >= lim {
        guard !self.floating else { raise Unsupported("wide binary16 sample") }
        samples[out] = red.clamp(min=0, max=lim - 1).to_uint16()
        samples[out + 1] = green.clamp(min=0, max=lim - 1).to_uint16()
        samples[out + 2] = blue.clamp(min=0, max=lim - 1).to_uint16()
        continue
      }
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
  guard data.length() <= MAX_STREAM_BYTES && out.capacity() <= MAX_SAMPLES else {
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
fn[T : Output] ModularFrame::decode_pixels(
  f : ModularFrame,
  out : T,
) -> Unit raise DecodeError {
  let h = f.header
  let global = Reader::new(f.section(0))
  guard global.flag() else { raise Unsupported("LF dequantization") }
  let shared = if global.flag() { Some(global.model()) } else { None }
  let main = global.group(shared, h.channels, depth=h.bit_depth)
  let side = h.group_size
  let group_start = f.offsets.length() - 1 - h.groups
  main.tiles(
    global,
    shared,
    h.width,
    h.height,
    h.channels,
    side,
    h.groups,
    group_start,
    i => Reader::new(f.section(i), budget=global.budget),
    (planes, x, y, w, rows) => h.store(out, planes, x, y, w, rows, main),
  )
}

///|
// Property 1 counts streams, not TOC entries. Reserve the global
// stream, three per LF group and the 17 matrix parameter streams.
// Each refinement pass then gets a separate block of group numbers.
fn modular_stream(lf : Int32, index : Int32) -> Int32 {
  1 + 3 * lf + 17 + index
}

///|
// A palette in the global group applies after assembling the image.
// Its prediction can cross a tile boundary. Pointwise transforms can
// instead run on one tile at a time, even on very large photographs.
fn ModularGroup::tiles(
  main : ModularGroup,
  global : Reader,
  shared : Model?,
  width : Int32,
  height : Int32,
  channels : Int32,
  side : Int32,
  groups : Int32,
  start : Int32,
  section : (Int32) -> Reader,
  emit : (FixedArray[Int32], Int32, Int32, Int32, Int32) -> Unit raise DecodeError,
) -> Unit raise DecodeError {
  if groups > 1 {
    if main.transforms.last() is Some(Squeeze(steps)) {
      let data = main.decode_bands(
        steps, global, shared, width, height, channels, side, groups, start, section,
      )
      emit(data, 0, 0, width, height)
      return
    }
    main.reconstruct(global, 0, 0, 0, 0, [])
    for i in 1..<start {
      guard section(i).input.is_empty() else {
        raise Unsupported("LF group data")
      }
    }
  }
  let planes = FixedArray::make(
    width.min(side) * height.min(side) * channels,
    0,
  )
  if groups == 1 {
    main.reconstruct(global, 0, width, height, main.planes, planes)
    emit(planes, 0, 0, width, height)
    return
  }
  let assembled = if main.palettes.any(p => p.predictor != 0) {
    Some(FixedArray::make(width * height * channels, 0))
  } else {
    None
  }
  // Only one local group model is live at a time. Never lend its tables
  // to a global or shared tree, which may still be needed by later groups.
  let local_tables : GroupTables = {
    slots: FixedArray::make(16, []),
    ans: [],
    used: 0,
  }
  let nx = (width + side - 1) / side
  for i in 0..<groups {
    let x = i % nx * side
    let y = i / nx * side
    let w = side.min(width - x)
    let h = side.min(height - y)
    let r = section(start + i)
    local_tables.used = 0
    let part = r.group(shared, main.planes, depth=main.depth, local_tables~)
    part.reconstruct(r, modular_stream(start - 2, i), w, h, part.planes, planes)
    part.expand(planes, w, h)
    if assembled is Some(buf) {
      for c in 0..<main.planes {
        for j in 0..<h {
          planes.blit_to(
            buf,
            src_offset=(c * h + j) * w,
            dst_offset=(c * height + y + j) * width + x,
            len=w,
          )
        }
      }
    } else {
      emit(planes, x, y, w, h)
    }
  }
  if assembled is Some(buf) {
    emit(buf, 0, 0, width, height)
  }
}
