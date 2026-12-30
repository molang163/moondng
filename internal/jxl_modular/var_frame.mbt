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
  let bits = self.take(16)
  let exp = (bits >> 10) & 31
  guard exp < 31 else { raise Invalid("non-finite weight") }
  let m = bits & 1023
  if exp == 0 {
    return Float::from_int(if bits < 32768 { m } else { -m }) *
      (1.0F / 16777216.0F)
  }
  Float::reinterpret_from_int(
    ((bits & 0x8000) << 16) | ((exp + 112) << 23) | (m << 13),
  )
}

///|
priv struct Ink {
  depth : Int32
  rgb : FixedArray[Float]
}

///|
fn Reader::extra_channel(self : Reader) -> Ink raise DecodeError {
  if self.flag() {
    return { depth: 8, rgb: [], }
  }
  let kind = self.enumeration()
  guard kind <= 3 && !self.flag() else {
    raise Unsupported("extra channel type")
  }
  let depth = match self.take(2) {
    0 => 8
    1 => 10
    2 => 12
    _ => 1 + self.take(6)
  }
  guard depth <= 16 && self.take(2) == 0 else {
    raise Unsupported("extra channel format")
  }
  self.skip_name()
  if kind == 0 {
    // The DNG output retains premultiplication. We do not blend with
    // another layer when reading extras.
    ignore(self.flag())
  }
  if kind == 2 {
    { depth, rgb: [self.half(), self.half(), self.half(), self.half()], }
  } else {
    { depth, rgb: [], }
  }
}

///|
priv struct Appearance {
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
  if extra {
    ignore(self.take(3)) // TIFF owns orientation
    if self.flag() {
      ignore(self.size())
    }
    guard self.take(2) == 0 else { raise Unsupported("preview or animation") }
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
  guard self.take(2) == 0 else { raise Unsupported("image extensions") }
  {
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
  save : Int32
  source : Int32
  last : Bool
  ycbcr : Bool
  scale : Int32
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
// F.6. Partial resolutions are display hints. A full decode uses every
// pass but still validates their order and the resolution schedule.
fn Reader::pass_shifts(self : Reader) -> FixedArray[Int32] raise DecodeError {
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
  for _ in 0..<ds {
    let level = self.take(2)
    guard level < prev else { raise Invalid("pass resolution order") }
    prev = level
  }
  prev = -1
  for _ in 0..<ds {
    let last = match self.take(2) {
      3 => self.take(3)
      x => x
    }
    guard last > prev && last < n else { raise Invalid("last pass index") }
    prev = last
  }
  shifts
}

///|
fn var_canvas(
  input : BytesView,
) -> (Reader, Int32, Int32, Appearance, Bytes?) raise DecodeError {
  guard input.length() <= MAX_INPUT else {
    raise Unsupported("codestream length")
  }
  let r = Reader::new(codestream(input), budget={ entries: 2097152, })
  guard r.take(16) == 0x0aff else { raise Invalid("codestream signature") }
  let (width, height) = r.size()
  guard (width + 7) >> 3 <= MAX_SAMPLES / 192 / ((height + 7) >> 3) else {
    raise Unsupported("XYB sample count")
  }
  let profile = r.appearance()
  guard r.flag() else { raise Unsupported("custom XYB transform") }
  let icc = if profile.icc { Some(r.icc()) } else { None }
  r.align()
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
) -> VFrame raise DecodeError {
  let mut save = 0
  let mut source = -1
  let mut last = true
  let mut ycbcr = false
  let mut scale = 1
  let mut sampling = 0
  let mut grain = false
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
    guard r.take(3) == 0 else { raise Unsupported("frame kind or encoding") }
    let flags = r.small_size()
    guard flags is (0 | 1 | 128 | 129) else { raise Unsupported("frame flags") }
    grain = (flags & 1) != 0
    ycbcr = !profile.xyb && r.flag()
    if ycbcr {
      sampling = r.take(6)
      guard sampling is (0 | 4 | 8 | 12) else {
        raise Unsupported("chroma subsampling")
      }
    }
    scale = 1 << r.take(2)
    for _ in profile.extra {
      guard scale == 1 && r.take(2) == 0 else {
        raise Unsupported("extra channel upsampling")
      }
    }
    let x = if profile.xyb { r.take(3) } else { 2 }
    let b = if profile.xyb { r.take(3) } else { 2 }
    let shifts = r.pass_shifts()
    guard !r.flag() else { raise Unsupported("cropped layer") }
    let op = r.take(2)
    guard op <= 1 else { raise Unsupported("blending mode \{op}") }
    if op == 1 {
      source = r.take(2)
    }
    for _ in profile.extra {
      guard r.take(2) == 0 else { raise Unsupported("extra channel blend") }
    }
    last = r.flag()
    if !last {
      save = r.take(2)
      guard op != 0 || !r.flag() else {
        raise Unsupported("pre-transform reference")
      }
    }
    r.skip_name()
    let filter = r.restoration()
    guard r.take(2) == 0 else { raise Unsupported("frame extensions") }
    (x, b, (flags & 128) == 0, filter, shifts)
  }
  let width = (width + scale - 1) / scale
  let height = (height + scale - 1) / scale
  if sampling != 0 {
    let w = (((width + 7) >> 3) + 1) & -2
    let h = (((height + 7) >> 3) + 1) & -2
    guard w <= MAX_SAMPLES / 192 / h else {
      raise Unsupported("padded chroma samples")
    }
  }
  let groups = ((width + 255) >> 8) * ((height + 255) >> 8)
  let low_groups = ((width + 2047) >> 11) * ((height + 2047) >> 11)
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
  let offsets = r.section_lengths(n, last~)
  r.bit = 8 * offsets[n]
  let parts = FixedArray::makei(n, i => {
    let j = order[i]
    Reader::new(r.input[offsets[j]:offsets[j + 1]], budget=r.budget)
  })
  {
    scale,
    save,
    source,
    last,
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
