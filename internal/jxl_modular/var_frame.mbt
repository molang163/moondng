// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// The same permutation coding is used for section locations and the
// frequency scan. Each live element contributes one to a Fenwick tree.
// Selecting and removing a rank costs log(size) even for a reversed TOC.
fn Symbols::permutation(
  self : Symbols,
  size : Int32,
  skip : Int32,
) -> FixedArray[Int32] raise DecodeError {
  let end = skip + self.read((32 - size.clz()).min(7))
  guard end >= skip && end <= size else { raise Invalid("permutation length") }
  if end == skip {
    return FixedArray::makei(size, i => i)
  }
  let live = FixedArray::makei(size + 1, i => i & -i)
  let out = FixedArray::make(size, 0)
  let mut rank = 0
  for i in 0..<end {
    rank = if i >= skip { self.read((32 - rank.clz()).min(7)) } else { 0 }
    guard rank >= 0 && rank < size - i else {
      raise Invalid("permutation index")
    }
    let mut k = 0
    let mut rest = rank
    for step = 1 << (31 - size.clz()); step > 0; step = step >> 1 {
      let n = k + step
      if n <= size && live[n] <= rest {
        rest -= live[n]
        k = n
      }
    }
    out[i] = k
    for n = k + 1; n <= size; n = n + (n & -n) {
      live[n] -= 1
    }
  }
  // Unwritten Lehmer digits are zero. Append all remaining indices
  // in order, reusing the non-negative Fenwick counts as flags.
  if end < size {
    for i in 0..<end {
      live[out[i] + 1] = -1
    }
    let mut dst = end
    for i in 0..<size {
      if live[i + 1] >= 0 {
        out[dst] = i
        dst += 1
      }
    }
  }
  out
}

///|
fn Reader::half(self : Reader) -> Float raise DecodeError {
  binary16(self.take(16), "non-finite weight")
}

///|
fn binary16(bits : Int32, error : String) -> Float raise DecodeError {
  let exp = (bits >> 10) & 31
  guard exp < 31 else { raise Invalid(error) }
  let m = bits & 1023
  if exp == 0 {
    if bits == 32768 {
      return -0.0F
    }
    return Float::from_int(if bits < 32768 { m } else { -m }) *
      (1.0F / 16777216.0F)
  }
  Float::reinterpret_from_int(
    ((bits & 0x8000) << 16) | ((exp + 112) << 23) | (m << 13),
  )
}

///|
priv struct Ink {
  alpha : Bool
  associated : Bool
  floating : Bool
  depth : Int32
  rgb : FixedArray[Float]
}

///|
fn Reader::extra_channel(self : Reader) -> Ink raise DecodeError {
  if self.flag() {
    return {
      depth: 8,
      rgb: [],
      alpha: true,
      associated: false,
      floating: false,
    }
  }
  let kind = self.enumeration()
  guard kind is (0 | 1 | 2 | 3 | 4 | 5 | 6 | 16) else {
    raise Unsupported("extra channel type")
  }
  let floating = self.flag()
  let depth = match self.take(2) {
    1 if floating => 16
    0 => 8
    1 => 10
    2 => 12
    _ => 1 + self.take(6)
  }
  guard depth <= 16 &&
    (!floating || (kind != 2 && depth == 16 && self.take(4) == 4)) &&
    self.take(2) == 0 else {
    raise Unsupported("extra channel format")
  }
  self.skip_name()
  let alpha = kind == 0
  let associated = alpha && self.flag()
  if kind == 5 {
    // CFA component index, independent of the DNG colour mosaic.
    match self.take(2) {
      1 => ignore(self.take(2))
      2 => ignore(self.take(4))
      3 => ignore(self.take(8))
      _ => ()
    }
  }
  if kind == 2 {
    {
      depth,
      alpha,
      associated,
      floating,
      rgb: [self.half(), self.half(), self.half(), self.half()],
    }
  } else {
    { depth, alpha, associated, floating, rgb: [], }
  }
}

///|
// D.3.3. Preview dimensions use a different set of U32 selectors
// from the main image. Their three-bit aspect ratios are shared.
fn Reader::preview_extent(
  r : Reader,
  multiple : Bool,
) -> Int32 raise DecodeError {
  let code = r.take(2)
  if multiple {
    8 *
    (match code {
      0 => 16
      1 => 32
      2 => 1 + r.take(5)
      _ => 33 + r.take(9)
    })
  } else {
    match code {
      0 => 1 + r.take(6)
      1 => 65 + r.take(8)
      2 => 321 + r.take(10)
      _ => 1345 + r.take(12)
    }
  }
}

///|
fn Reader::animation_header(r : Reader) -> Bool raise DecodeError {
  // The frame duration matters for storing references. Wall-clock
  // timing and the loop count do not affect the final raster.
  let numerator = r.take(2)
  if numerator >= 2 {
    ignore(r.take(if numerator == 2 { 10 } else { 30 }))
  }
  let denominator = r.take(2)
  if denominator >= 2 {
    ignore(r.take(if denominator == 2 { 8 } else { 10 }))
  }
  match r.take(2) {
    0 => ()
    1 => ignore(r.take(3))
    2 => ignore(r.take(16))
    _ => ignore(r.take(32))
  }
  r.flag()
}

///|
priv struct Placement {
  x : Int32
  y : Int32
  w : Int32
  h : Int32
  colour : Blend
  mask : Blend
}

///|
priv struct Blend {
  mode : Int32
  clamp : Bool
  slot : Int32
}

///|
let replace : Blend = { mode: 0, clamp: false, slot: -1, }

///|
// F.7. The source also supplies pixels outside a cropped layer.
fn Reader::blend(
  r : Reader,
  extra : FixedArray[Ink],
  full : Bool,
) -> Blend raise DecodeError {
  let mode = match r.take(2) {
    3 => 3 + r.take(2)
    n => n
  }
  guard mode <= 4 else { raise Invalid("blending mode") }
  if mode == 2 || mode == 3 {
    guard extra.length() == 1 && extra[0].alpha && r.take(2) == 0 else {
      raise Unsupported("alpha selection")
    }
  }
  let clamp = !extra.is_empty() && mode >= 2 && r.flag()
  let slot = if mode != 0 || !full { r.take(2) } else { -1 }
  { mode, clamp, slot, }
}

///|
fn Reader::extent(r : Reader) -> Int32 raise DecodeError {
  match r.take(2) {
    0 => r.take(8)
    1 => 256 + r.take(11)
    2 => 2304 + r.take(14)
    _ => 18688 + r.take(30)
  }
}

///|
// L.2.1. Custom inverse XYB coefficients are shared by all frames.
priv struct Opsin {
  inverse : FixedArray[Double]
  bias : FixedArray[Double]
  weights : FixedArray[Float]
  numerator : Float
}

///|
fn Reader::opsin(self : Reader) -> Opsin raise DecodeError {
  let inverse = FixedArray::makei(9, _ => self.half().to_double())
  let bias = FixedArray::makei(3, _ => self.half().to_double())
  // Quantization biases are signalled as X, Y, B. Coefficients use Y, X, B.
  let x = self.half()
  let weights : FixedArray[Float] = [self.half(), x, self.half()]
  { inverse, bias, weights, numerator: self.half(), }
}

///|
priv struct Appearance {
  kernels : FixedArray[FixedArray[Float]]
  opsin : Opsin?
  preview : (Int32, Int32)?
  animation : Bool?
  custom : Gamut?
  extra : FixedArray[Ink]
  xyb : Bool
  channels : Int32
  depth : Int32
  floating : Bool
  primaries : Int32
  transfer : Int32
  nits : Float
  icc : Bool
}

///|
fn Reader::appearance(self : Reader) -> Appearance raise DecodeError {
  if self.flag() {
    return {
      preview: None,
      kernels: [],
      opsin: None,
      animation: None,
      custom: None,
      extra: [],
      xyb: true,
      channels: 3,
      depth: 8,
      floating: false,
      primaries: 1,
      transfer: 13,
      nits: 255,
      icc: false,
    }
  }
  let extra = self.flag()
  let mut preview = None
  let mut animation = None
  if extra {
    ignore(self.take(3)) // TIFF owns orientation
    if self.flag() {
      ignore(self.size())
    }
    if self.flag() {
      let multiple = self.flag()
      let h = self.preview_extent(multiple)
      let ratio = self.take(3)
      let w = if ratio == 0 {
        self.preview_extent(multiple)
      } else {
        ratio_width(h, ratio)
      }
      guard w <= 4096 && h <= 4096 else {
        raise Unsupported("preview dimensions")
      }
      preview = Some((w, h))
    }
    if self.flag() {
      animation = Some(self.animation_header())
    }
  }
  let floating = self.flag()
  let depth = match (floating, self.take(2)) {
    (false, 0) => 8
    (false, 1) => 10
    (false, 2) => 12
    (true, 1) => 16
    (_, 3) => 1 + self.take(6)
    _ => raise Unsupported("floating point depth")
  }
  guard depth >= 8 &&
    depth <= 16 &&
    (!floating || (depth == 16 && self.take(4) == 4)) else {
    raise Unsupported("sample depth")
  }
  ignore(self.flag())
  let count = match self.take(2) {
    2 => 2 + self.take(4)
    3 => 1 + self.take(12)
    n => n
  }
  guard count <= 16 else { raise Unsupported("extra channel count") }
  let extras = FixedArray::makei(count, _ => self.extra_channel())
  let xyb = self.flag()
  let mut icc = false
  let (channels, primaries, transfer, custom) = if self.flag() {
    (3, 1, 13, None)
  } else {
    icc = self.flag()
    let gray = self.enumeration()
    if icc {
      guard gray <= 1 else { raise Unsupported("embedded ICC colour space") }
      (if gray == 0 { 3 } else { 1 }, 1, 8, None)
    } else {
      let (pr, tr, custom) = self.colours(gray)
      guard tr is (1 | 8 | 13 | 16 | 17 | 18) ||
        (tr < 0 && tr >= -10000000) ||
        (!xyb && tr == 2) else {
        raise Unsupported("transfer function")
      }
      (if gray == 0 { 3 } else { 1 }, pr, tr, custom)
    }
  }
  let nits : Float = if extra && !self.flag() {
    let peak = self.half()
    let floor = self.half()
    let relative = self.flag()
    let below = self.half()
    guard peak > 0 &&
      floor >= 0 &&
      floor <= peak &&
      below >= 0 &&
      (!relative || below <= 1) else {
      raise Invalid("tone mapping bounds")
    }
    peak
  } else {
    255
  }
  self.skip_extensions()
  {
    preview,
    kernels: [],
    opsin: None,
    animation,
    custom,
    extra: extras,
    xyb,
    channels,
    depth,
    floating,
    primaries,
    transfer,
    nits,
    icc,
  }
}

///|
priv struct VFrame {
  splines : Bool
  patches : Bool
  raw_reference : Bool
  level : Int32
  base : Planes?
  region : Placement
  modular_side : Int32
  save : Int32
  source : Int32
  last : Bool
  visible : Bool
  ycbcr : Bool
  scale : Int32
  extra_scale : Int32
  extra_passes : FixedArray[Int32]
  sampling : Int32
  icc : Bytes?
  profile : Appearance
  width : Int32
  height : Int32
  x_scale : Int32
  b_scale : Int32
  smooth : Bool
  grain : Bool
  filter : Restoration
  groups : Int32
  shifts : FixedArray[Int32]
  low_groups : Int32
  parts : FixedArray[Reader]
}

///|
// F.6, G.4.2. HF coefficients can span all passes. An extra channel
// belongs to the first pass that completes its resolution level.
fn Reader::pass_shifts(
  self : Reader,
  schedule : FixedArray[Int32],
) -> FixedArray[Int32] raise DecodeError {
  let n = match self.take(2) {
    0 => return [0]
    1 => 2
    2 => 3
    _ => 4 + self.take(3)
  }
  let ds = match self.take(2) {
    3 => 3 + self.take(1)
    x => x
  }
  guard ds < n else { raise Invalid("too many downsampling levels") }
  let shifts = FixedArray::make(n, 0)
  for i in 0..<(n - 1) {
    shifts[i] = self.take(2)
  }
  let mut prev = 4
  let resolutions = FixedArray::make(ds, 0)
  for i in 0..<ds {
    let level = self.take(2)
    guard level < prev else { raise Invalid("pass resolution order") }
    resolutions[i] = level
    prev = level
  }
  prev = -1
  schedule.fill(n - 1)
  for i in 0..<ds {
    let last = match self.take(2) {
      3 => self.take(3)
      x => x
    }
    guard last > prev && last < n else { raise Invalid("last pass index") }
    for level in resolutions[i]..<schedule.length() {
      schedule[level] = schedule[level].min(last)
    }
    prev = last
  }
  shifts
}

///|
// B.2. All lengths precede all data. Subtract from the remaining
// input at each step so even an overlong list of sizes cannot wrap.
fn Reader::skip_extensions(r : Reader) -> Unit raise DecodeError {
  let mut mask = r.small_size()
  let mut total = 0
  while mask != 0 {
    let count = r.small_size()
    guard count <= r.bit_limit - r.bit - total else {
      raise Truncated("extension data")
    }
    total += count
    mask = mask & (mask - 1)
  }
  r.bit += total
}

///|
/// Extract the codestream from a TIFF block. Allow padding outside
/// the last box and report it to the DNG reader.
pub fn tiff_codestream(
  data : BytesView,
  padded? : Ref[Bool],
) -> BytesView raise DecodeError {
  unbox(data, tiff=true, padded~)
}

///|
fn var_canvas(
  input : BytesView,
) -> (Reader, Int32, Int32, Appearance, Bytes?) raise DecodeError {
  guard input.length() <= MAX_SECTION_BYTES else {
    raise Unsupported("codestream length")
  }
  let r = Reader::new(codestream(input), budget={ entries: 2097152, })
  guard r.take(16) == 0x0aff else { raise Invalid("codestream signature") }
  let (width, height) = r.size()
  guard (width + 7) >> 3 <= MAX_SAMPLES / 192 / ((height + 7) >> 3) else {
    raise Unsupported("XYB sample count")
  }
  let profile = r.appearance()
  let profile = if r.flag() {
    profile
  } else {
    let opsin = if profile.xyb && !r.flag() { Some(r.opsin()) } else { None }
    let mask = r.take(3)
    let kernels = FixedArray::makei(3, i => {
      if (mask & (1 << i)) != 0 {
        let n = 5 << i
        // The stream supplies the upper triangle row by row. Store
        // the reflection used by the default phase kernels.
        let table = FixedArray::make(n * (n + 1) / 2, 0.0F)
        for y in 0..<n {
          for x in y..<n {
            table[x * (x + 1) / 2 + y] = r.half()
          }
        }
        table
      } else {
        []
      }
    })
    { ..profile, kernels, opsin, }
  }
  let icc = if profile.icc { Some(r.icc()) } else { None }
  r.align()
  if profile.preview is Some((w, h)) {
    // The auxiliary codestream has its own TOC. Do not run any
    // inverse transforms or allocate its sample buffers.
    ignore(r.layer(w, h, profile, icc, preview=true, levels=0))
  }
  (r, width, height, profile, icc)
}

///|
fn Reader::skip_name(r : Reader) -> Unit raise DecodeError {
  let n = match r.take(2) {
    0 => 0
    1 => r.take(4)
    2 => 16 + r.take(5)
    _ => 48 + r.take(10)
  }
  for _ in 0..<n {
    ignore(r.take(8))
  }
}

///|
fn Reader::layer(
  r : Reader,
  width : Int32,
  height : Int32,
  profile : Appearance,
  icc : Bytes?,
  preview~ : Bool = false,
  pyramid? : FixedArray[Planes?],
  levels? : Int32,
) -> VFrame raise DecodeError {
  let mut region = Placement::{
    x: 0,
    y: 0,
    w: width,
    h: height,
    colour: replace,
    mask: replace,
  }
  let mut level = 0
  let mut linked = false
  let mut splines = false
  let mut patches = false
  let mut raw_reference = false
  let mut save = -1
  let mut source = -1
  let mut last = true
  let mut visible = true
  let mut ycbcr = false
  let mut scale = 1
  let mut extra_scale = 1
  let extra_passes : FixedArray[Int32] = [0, 0, 0]
  let mut sampling = 0
  let mut grain = false
  let mut modular_side = 0
  let (x_scale, b_scale, smooth, filter, shifts) = if r.flag() {
    (
      if profile.xyb {
        3
      } else {
        2
      },
      2,
      true,
      default_filter,
      FixedArray::make(1, 0),
    )
  } else {
    let kind = r.take(2)
    guard !preview || kind == 0 else { raise Unsupported("frame kind") }
    let normal = kind == 0 || kind == 3
    let modular = r.flag()
    let flags = r.small_size()
    splines = (flags & 16) != 0
    patches = (flags & 2) != 0
    guard (flags & 179) == flags else { raise Unsupported("frame flags") }
    linked = (flags & 32) != 0
    guard !linked || !modular else { raise Unsupported("Modular LF link") }
    grain = (flags & 1) != 0
    ycbcr = !profile.xyb && r.flag()
    if ycbcr && !linked {
      sampling = r.take(6)
      guard sampling is (0 | 4 | 8 | 12) else {
        raise Unsupported("chroma subsampling")
      }
    }
    if !linked {
      scale = 1 << r.take(2)
      extra_scale = scale
      for i, _ in profile.extra {
        let factor = 1 << r.take(2)
        guard factor >= scale &&
          (i == 0 || factor == extra_scale) &&
          (!modular || factor == scale) else {
          raise Unsupported("mixed channel resolutions")
        }
        extra_scale = factor
      }
    }
    if modular {
      modular_side = 128 << r.take(2)
      guard sampling == 0 else { raise Unsupported("Modular subsampling") }
    }
    let x = if profile.xyb && !modular { r.take(3) } else { 2 }
    let b = if profile.xyb && !modular { r.take(3) } else { 2 }
    let shifts = if kind == 2 {
      FixedArray::make(1, 0)
    } else {
      r.pass_shifts(extra_passes)
    }
    if kind == 1 {
      level = 1 + r.take(2)
      let step = 1 << (3 * level)
      region = {
        ..region,
        w: (width + step - 1) / step,
        h: (height + step - 1) / step,
      }
    } else if r.flag() {
      guard !preview else { raise Unsupported("preview crop") }
      let x0 = if normal { unpack_signed(r.extent()) } else { 0 }
      let y0 = if normal { unpack_signed(r.extent()) } else { 0 }
      let w = r.extent()
      let h = r.extent()
      guard w > 0 &&
        h > 0 &&
        w <= 1048576 &&
        h <= 1048576 &&
        (w + 7) >> 3 <= MAX_SAMPLES / 192 / ((h + 7) >> 3) else {
        raise Unsupported("layer dimensions")
      }
      region = { x: x0, y: y0, w, h, colour: replace, mask: replace, }
    }
    let full = region.x <= 0 &&
      region.y <= 0 &&
      region.x + region.w >= width &&
      region.y + region.h >= height
    let mut duration = 0
    if normal {
      let colour = r.blend(profile.extra, full)
      source = colour.slot
      let mut mask = replace
      for extra in profile.extra {
        let mix = r.blend(profile.extra, full)
        if extra.alpha && profile.extra.length() == 1 {
          mask = mix
        } else {
          guard mix.mode == 0 else { raise Unsupported("extra channel blend") }
        }
      }
      region = { ..region, colour, mask, }
      if profile.animation is Some(timed) && !preview {
        duration = match r.take(2) {
          2 => r.take(8)
          3 => r.take(32)
          v => v
        }
        if timed {
          ignore(r.take(32))
        }
      }
      last = r.flag()
    } else {
      last = false
    }
    visible = last || duration != 0
    if !last && level == 0 {
      guard !preview else { raise Unsupported("preview sequence") }
      let slot = r.take(2)
      if slot != 0 || duration == 0 {
        save = slot
        raw_reference = (!normal || source < 0) && r.flag()
      }
      guard normal || raw_reference || (region.w == width && region.h == height) else {
        raise Unsupported("reference dimensions")
      }
    }
    r.skip_name()
    let filter = r.restoration(modular)
    r.skip_extensions()
    (x, b, (flags & 128) == 0, filter, shifts)
  }
  let width = (region.w + scale - 1) / scale
  let height = (region.h + scale - 1) / scale
  if sampling != 0 {
    let w = (((width + 7) >> 3) + 1) & -2
    let h = (((height + 7) >> 3) + 1) & -2
    guard w <= MAX_SAMPLES / 192 / h else {
      raise Unsupported("padded chroma samples")
    }
  }
  let base = if linked && levels is Some(mask) {
    guard (mask & (1 << level)) != 0 else { raise Invalid("missing LF frame") }
    None
  } else if linked {
    guard pyramid is Some(low) &&
      level < low.length() &&
      low[level] is Some(scales) &&
      scales.w == (width + 7) >> 3 &&
      scales.h == (height + 7) >> 3 else {
      raise Unsupported("LF frame reference")
    }
    Some(scales)
  } else {
    None
  }
  let side = if modular_side == 0 { 256 } else { modular_side }
  let groups = (width + side - 1) / side * ((height + side - 1) / side)
  let low_groups = (width + 8 * side - 1) /
    (8 * side) *
    ((height + 8 * side - 1) / (8 * side))
  let sections = groups * shifts.length()
  let n = if sections == 1 { 1 } else { 2 + low_groups + sections }
  let order = if r.flag() {
    let codes = r.entropy(8, 0).start(r)
    let indices = codes.permutation(n, 0)
    codes.finish()
    indices
  } else {
    FixedArray::makei(n, i => i)
  }
  let offsets = r.section_lengths(n, last=last && !preview)
  r.bit = 8 * offsets[n]
  let parts = FixedArray::makei(if levels is None { n } else { 0 }, i => {
    let j = order[i]
    Reader::new(r.input[offsets[j]:offsets[j + 1]], budget=r.budget)
  })
  {
    patches,
    splines,
    raw_reference,
    level,
    base,
    region,
    modular_side,
    scale,
    extra_scale,
    extra_passes,
    save,
    source,
    last,
    visible,
    ycbcr,
    sampling,
    icc,
    profile,
    width,
    height,
    x_scale,
    b_scale,
    smooth,
    grain,
    filter,
    groups,
    shifts,
    low_groups,
    parts,
  }
}

///|
/// Canvas metadata in stored order. Compression is considered lossy if
/// XYB is enabled or any non-preview frame uses VarDCT.
pub struct StreamInfo {
  width : Int32
  height : Int32
  channels : Int32
  bit_depth : Int32
  floating : Bool
  lossy : Bool
}

///|
/// Validate image metadata, all frame headers and all section extents
/// without allocating pixel buffers. The last frame must end at EOF.
pub fn inspect_stream(
  input : BytesView,
  accept_frame~ : (Int32, Int32) -> Bool,
) -> StreamInfo raise DecodeError {
  let (r, width, height, profile, icc) = var_canvas(input)
  let mut levels = 0
  let mut lossy = profile.xyb
  while true {
    let f = r.layer(width, height, profile, icc, levels~)
    guard accept_frame(f.region.w, f.region.h) else {
      raise Unsupported("layer dimensions")
    }
    if f.level > 0 {
      levels = levels | (1 << (f.level - 1))
    }
    lossy = lossy || f.modular_side == 0
    if f.last {
      break
    }
  }
  {
    width,
    height,
    channels: profile.channels,
    bit_depth: profile.depth,
    floating: profile.floating,
    lossy,
  }
}
