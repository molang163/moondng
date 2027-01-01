// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// H.6.2. A step halves a range of planes along one axis. The matching
// detail bands either follow that range or go at the end of the stream.
#valtype
priv struct SplitStep {
  horizontal : Bool
  adjacent : Bool
  first : Int32
  count : Int32
}

///|
fn Reader::squeeze_steps(
  r : Reader,
  meta : Int32,
) -> Array[SplitStep] raise DecodeError {
  let n = match r.take(2) {
    0 => 0
    1 => 1 + r.take(4)
    2 => 9 + r.take(6)
    _ => 41 + r.take(8)
  }
  guard n <= 32 else { raise Unsupported("squeeze sequence length") }
  Array::makei(n, _ => {
    let horizontal = r.flag()
    let adjacent = r.flag()
    let start = match r.take(2) {
      0 => r.take(3)
      1 => 8 + r.take(6)
      2 => 72 + r.take(10)
      _ => 1096 + r.take(13)
    }
    let count = match r.take(2) {
      3 => 4 + r.take(4)
      k => k + 1
    }
    { horizontal, adjacent, first: start - meta, count, }
  })
}

///|
fn standard_steps(w : Int32, h : Int32, n : Int32) -> Array[SplitStep] {
  let steps : Array[SplitStep] = []
  if n > 2 {
    for axis in [true, false] {
      steps.push({ horizontal: axis, adjacent: false, first: 1, count: 2, })
    }
  }
  let pair : SplitStep = {
    horizontal: false,
    adjacent: true,
    first: 0,
    count: n,
  }
  let mut rows = h
  let mut cols = w
  if rows >= cols && rows > 8 {
    steps.push(pair)
    rows = (rows + 1) >> 1
  }
  while rows > 8 || cols > 8 {
    if cols > 8 {
      steps.push({ ..pair, horizontal: true, })
      cols = (cols + 1) >> 1
    }
    if rows > 8 {
      steps.push(pair)
      rows = (rows + 1) >> 1
    }
  }
  steps
}

///|
// On a monotone run the two differences have the same sign. The
// permitted magnitude is odd on the previous side and even on the next.
fn tendency(prev : Int32, mid : Int32, next : Int32) -> Int32 {
  let a = prev - mid
  let b = mid - next
  if (a < 0 && b > 0) || (a > 0 && b < 0) {
    return 0
  }
  let u = a.abs()
  let v = b.abs()
  let m = ((4 * u + 3 * v + 6) / 12).min(2 * u + 1).min(2 * v)
  if a < 0 || b < 0 {
    -m
  } else {
    m
  }
}

///|
// Iterate along the split axis. An odd tail has no detail value.
fn Channel::join(
  low : Channel,
  high : Channel,
  horizontal : Bool,
) -> Channel raise DecodeError {
  let w = if horizontal { low.w + high.w } else { low.w }
  let h = if horizontal { low.h } else { low.h + high.h }
  let data = FixedArray::make(w * h, 0)
  let step = if horizontal { 1 } else { w }
  let lanes = if horizontal { h } else { w }
  let count = if horizontal { high.w } else { high.h }
  let odd = if horizontal { high.w != low.w } else { high.h != low.h }
  for lane in 0..<lanes {
    let dst = if horizontal { lane * w } else { lane }
    let a = if horizontal { lane * low.w } else { lane }
    let b = if horizontal { lane * high.w } else { lane }
    let mut prev = low.data[a]
    for i in 0..<count {
      let j = a + i * step
      let avg = low.data[j]
      let next = if odd || i + 1 < count { low.data[j + step] } else { avg }
      let residual = high.data[b + i * step]
      let diff = residual + tendency(prev, avg, next)
      let first = avg + diff / 2
      prev = first - diff
      guard first >= -67108863 &&
        first <= 67108863 &&
        prev >= -67108863 &&
        prev <= 67108863 else {
        raise Unsupported("squeeze dynamic range")
      }
      data[dst + 2 * i * step] = first
      data[dst + (2 * i + 1) * step] = prev
    }
    if odd {
      data[dst + 2 * count * step] = low.data[a + count * step]
    }
  }
  {
    data,
    start: 0,
    w,
    h,
    shift: low.shift - (if horizontal { 1 } else { 256 }),
  }
}

///|
fn split_bands(
  instructions : Array[SplitStep],
  w : Int32,
  h : Int32,
  n : Int32,
) -> (Array[SplitStep], Array[Channel]) raise DecodeError {
  let steps = if instructions.is_empty() {
    standard_steps(w, h, n)
  } else {
    instructions
  }
  let bands : Array[Channel] = Array::make(n, {
    data: [],
    start: 0,
    w,
    h,
    shift: 0,
  })
  for s in steps {
    let stop = s.first + s.count
    guard s.first >= 0 &&
      stop <= bands.length() &&
      bands.length() + s.count <= 256 else {
      raise Unsupported("squeeze channel range")
    }
    let pos = if s.adjacent { stop } else { bands.length() }
    for i in 0..<s.count {
      let a = bands[s.first + i]
      guard a.w > 0 && a.h > 0 else { raise Invalid("empty squeeze plane") }
      let low = if s.horizontal {
        Channel::{ ..a, w: (a.w + 1) >> 1, shift: a.shift + 1, }
      } else {
        { ..a, h: (a.h + 1) >> 1, shift: a.shift + 256, }
      }
      bands[s.first + i] = low
      let high = if s.horizontal {
        Channel::{ ..low, w: a.w >> 1, }
      } else {
        { ..low, h: a.h >> 1, }
      }
      bands.insert(pos + i, high)
    }
  }
  for i, band in bands {
    bands[i] = { ..band, data: FixedArray::make(band.w * band.h, 0), }
  }
  (steps, bands)
}

///|
fn restore_bands(
  steps : Array[SplitStep],
  bands : Array[Channel],
  dest : FixedArray[Int32],
  w : Int32,
  h : Int32,
) -> Unit raise DecodeError {
  for i = steps.length() - 1; i >= 0; i = i - 1 {
    let s = steps[i]
    let at = if s.adjacent {
      s.first + s.count
    } else {
      bands.length() - s.count
    }
    for j in s.first..<(s.first + s.count) {
      let high = bands.remove(at)
      bands[j] = bands[j].join(high, s.horizontal)
    }
  }
  for i, band in bands {
    band.data.blit_to(dest, src_offset=0, dst_offset=i * w * h, len=w * h)
  }
}

///|
fn Model::squeezed(
  self : Model,
  symbols : Symbols,
  stream : Int32,
  before : Array[Channel],
  w : Int32,
  h : Int32,
  n : Int32,
  instructions : Array[SplitStep],
  dest : FixedArray[Int32],
) -> Unit raise DecodeError {
  let (steps, bands) = split_bands(instructions, w, h, n)
  for band in bands {
    if band.w > 0 && band.h > 0 {
      self.plane(symbols, stream, before, band)
    }
    before.push(band)
  }
  restore_bands(steps, bands, dest, w, h)
}

///|
// A group's channel numbers start at zero, including when its channels
// are cropped pieces of different subbands.
fn Model::read_bands(
  self : Model,
  r : Reader,
  stream : Int32,
  bands : Array[Channel],
) -> Unit raise DecodeError {
  let mut size = 0
  let mut stride = 0
  for band in bands {
    size += band.w * band.h
    stride = stride.max(band.w)
  }
  let symbols = self.code.start(r, size~, stride~)
  let before = []
  for band in bands {
    if band.w > 0 && band.h > 0 {
      self.plane(symbols, stream, before, band)
    }
    before.push(band)
  }
  symbols.finish()
}

///|
// Section 0 carries the coarse bands in LF groups. Sections 1...n
// carry progressively finer detail in the n display passes.
priv struct BandGrid {
  steps : Array[SplitStep]
  bands : Array[Channel]
  sections : FixedArray[Array[Channel]]
}

///|
// G.1.3, G.2.3 and G.4.2. Small leading planes are read globally.
// For all remaining channels the smaller shift determines the pass.
fn ModularGroup::open_bands(
  main : ModularGroup,
  instructions : Array[SplitStep],
  global : Reader,
  w : Int32,
  h : Int32,
  n : Int32,
  side : Int32,
  passes : Int32,
  schedule : FixedArray[Int32],
  shift : Int32,
) -> BandGrid raise DecodeError {
  guard main.palettes.is_empty() && w * h <= MAX_SAMPLES / n / 4 else {
    raise Unsupported("grouped squeeze storage or palette")
  }
  let (steps, bands) = split_bands(instructions, w, h, n)
  let prefix = []
  let sections : FixedArray[Array[Channel]] = FixedArray::makei(1 + passes, _ => {
    []
  })
  for i, band in bands {
    if i == prefix.length() && band.w <= side && band.h <= side {
      prefix.push(band)
    } else {
      let level = shift + (band.shift & 255).min(band.shift >> 8)
      let section = if level >= 3 { 0 } else { 1 + schedule[level] }
      sections[section].push(band)
    }
  }
  main.model.read_bands(global, 0, prefix)
  { steps, bands, sections, }
}

///|
fn BandGrid::read(
  self : BandGrid,
  r : Reader,
  shared : Model?,
  depth : Int32,
  section : Int32,
  stream : Int32,
  w : Int32,
  step : Int32,
  i : Int32,
) -> Unit raise DecodeError {
  let set = self.sections[section]
  if set.is_empty() {
    return
  }
  let nx = (w + step - 1) / step
  let pieces = set.map(band => {
    let sx = band.shift & 255
    let sy = band.shift >> 8
    guard sx < 31 && sy < 31 && step >> sx > 0 && step >> sy > 0 else {
      raise Unsupported("anisotropic squeeze")
    }
    let dx = step >> sx
    let dy = step >> sy
    let x = i % nx * dx
    let y = i / nx * dy
    let cols = (band.w - x).clamp(min=0, max=dx)
    let rows = (band.h - y).clamp(min=0, max=dy)
    Channel::{
      w: cols,
      h: rows,
      data: FixedArray::make(cols * rows, 0),
      start: 0,
      shift: band.shift,
    }
  })
  // An odd right or bottom edge can leave only some high bands empty.
  // Only nonempty rectangles receive group-local channel numbers. Keep
  // the original indices in pieces for copying back to the global bands.
  let active = if pieces.any(p => p.w == 0 || p.h == 0) {
    pieces.filter(p => p.w > 0 && p.h > 0)
  } else {
    pieces
  }
  if active.is_empty() {
    return
  }
  let part = r.group(shared, active.length(), depth~)
  guard part.transforms.is_empty() else {
    raise Unsupported("local squeeze transforms")
  }
  part.model.read_bands(r, stream, active)
  for j, src in pieces {
    if src.w == 0 || src.h == 0 {
      continue
    }
    let dest = set[j]
    let left = i % nx * (step >> (src.shift & 255))
    let top = i / nx * (step >> (src.shift >> 8))
    for row in 0..<src.h {
      src.data.blit_to(
        dest.data,
        src_offset=row * src.w,
        dst_offset=(top + row) * dest.w + left,
        len=src.w,
      )
    }
  }
}

///|
fn BandGrid::restore(
  self : BandGrid,
  w : Int32,
  h : Int32,
  n : Int32,
) -> FixedArray[Int32] raise DecodeError {
  let result = FixedArray::make(w * h * n, 0)
  restore_bands(self.steps, self.bands, result, w, h)
  result
}

///|
fn ModularGroup::decode_bands(
  main : ModularGroup,
  instructions : Array[SplitStep],
  global : Reader,
  shared : Model?,
  w : Int32,
  h : Int32,
  n : Int32,
  side : Int32,
  groups : Int32,
  start : Int32,
  section : (Int32) -> Reader,
) -> FixedArray[Int32] raise DecodeError {
  let grid = main.open_bands(
    instructions,
    global,
    w,
    h,
    n,
    side,
    1,
    [0, 0, 0],
    0,
  )
  global.end_section()
  let lf = start - 2
  for i in 0..<lf {
    let r = section(1 + i)
    grid.read(r, shared, main.depth, 0, lf + 1 + i, w, 8 * side, i)
    r.end_section()
  }
  for i in 0..<groups {
    let r = section(start + i)
    grid.read(r, shared, main.depth, 1, modular_stream(lf, i), w, side, i)
    r.end_section()
  }
  grid.restore(w, h, n)
}
