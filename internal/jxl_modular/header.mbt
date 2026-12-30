// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Stored dimensions and sample description, before any orientation.
/// A group at the right or bottom edge can be smaller than group_size.
#derive(Debug, Eq)
pub struct Header {
  width : Int32
  height : Int32
  channels : Int32
  bit_depth : Int32
  floating : Bool
  orientation : Int32
  group_size : Int32
  groups : Int32
}

///|
priv struct ModularFrame {
  header : Header
  stream : BytesView
  offsets : FixedArray[Int32]
}

///|
fn ModularFrame::section(self : ModularFrame, i : Int32) -> BytesView {
  self.stream[self.offsets[i]:self.offsets[i + 1]]
}

///|
fn Reader::dimension(self : Reader, small : Bool) -> Int32 raise DecodeError {
  if small {
    return 8 * (self.take(5) + 1)
  }
  let width = match self.take(2) {
    0 => 9
    1 => 13
    2 => 18
    _ => 30
  }
  self.take(width) + 1
}

///|
fn ratio_width(h : Int32, ratio : Int32) -> Int32 {
  match ratio {
    1 => h
    2 => h * 12 / 10
    3 => h * 4 / 3
    4 => h * 3 / 2
    5 => h * 16 / 9
    6 => h * 5 / 4
    _ => h * 2
  }
}

///|
fn Reader::size(self : Reader) -> (Int32, Int32) raise DecodeError {
  let small = self.flag()
  let h = self.dimension(small)
  guard h <= 1048576 else { raise LimitExceeded("height") }
  let ratio = self.take(3)
  let w = if ratio == 0 { self.dimension(small) } else { ratio_width(h, ratio) }
  guard w <= 1048576 else { raise LimitExceeded("width") }
  (w, h)
}

///|
fn Reader::enumeration(self : Reader) -> Int32 raise DecodeError {
  match self.take(2) {
    2 => 2 + self.take(4)
    3 => 18 + self.take(6)
    v => v
  }
}

///|
// Reconstruct original codes, not a display colour space. There is no
// colour conversion in this subset, but the profile determines how many
// channels are present and where the frame starts.
fn Reader::channel_count(self : Reader) -> Int32 raise DecodeError {
  if self.flag() {
    return 3
  }
  guard !self.flag() else { raise Unsupported("embedded ICC") }
  let channels = match self.enumeration() {
    0 => 3
    1 => 1
    _ => raise Unsupported("colour space")
  }
  guard self.enumeration() is (1 | 10 | 11) else {
    raise Unsupported("white point")
  }
  if channels == 3 && !(self.enumeration() is (1 | 9 | 11)) {
    raise Unsupported("primaries")
  }
  if self.flag() {
    ignore(self.take(24))
  } else {
    ignore(self.enumeration())
  }
  guard self.enumeration() <= 3 else { raise Invalid("rendering intent") }
  channels
}

///|
fn Reader::frame_size(self : Reader) -> Int32 raise DecodeError {
  guard !self.flag() && self.take(2) == 0 && self.flag() else {
    raise Unsupported("VarDCT or non-regular frame")
  }
  guard self.take(2) == 0 else { raise Unsupported("frame flags") }
  guard !self.flag() && self.take(2) == 0 else {
    raise Unsupported("YCbCr or upsampling")
  }
  let side = 128 << self.take(2)
  guard self.take(2) == 0 else { raise Unsupported("multiple passes") }
  guard !self.flag() && self.take(2) == 0 && self.flag() else {
    raise Unsupported("cropping, blending or multiple frames")
  }
  guard self.take(2) == 0 else { raise Unsupported("frame name") }
  // The default restoration filter enables Gabor and EPF, so the
  // lossless path requires explicit zero values for both filters.
  guard !self.flag() && !self.flag() && self.take(2) == 0 else {
    raise Unsupported("restoration filter")
  }
  guard self.take(2) == 0 && self.take(2) == 0 else {
    raise Unsupported("frame extensions")
  }
  side
}

///|
fn Reader::directory(
  self : Reader,
  entries : Int32,
  groups : Int32,
) -> FixedArray[Int32] raise DecodeError {
  guard !self.flag() else { raise Unsupported("permuted table of contents") }
  self.section_lengths(entries, modular_groups=groups)
}

///|
fn Reader::section_lengths(
  self : Reader,
  entries : Int32,
  modular_groups~ : Int32 = 0,
  last~ : Bool = true,
) -> FixedArray[Int32] raise DecodeError {
  self.align()
  let offsets = FixedArray::make(entries + 1, 0)
  let mut sum = 0
  for i in 0..<entries {
    let n = match self.take(2) {
      0 => self.take(10)
      1 => 1024 + self.take(14)
      2 => 17408 + self.take(22)
      _ => 4211712 + self.take(30)
    }
    guard n <= self.input.length() - sum else {
      raise Truncated("section size")
    }
    guard n <= MAX_SECTION_BYTES else { raise LimitExceeded("section bytes") }
    // LF and HF metadata sections can be empty. The global stream and
    // each full-resolution group always have a Modular header.
    // A VarDCT group can cost zero bits if its prefix alphabet is
    // constant and its histogram selector does not consume any bits.
    guard modular_groups == 0 ||
      n > 0 ||
      (i > 0 && i < entries - modular_groups) else {
      raise Invalid("empty Modular section")
    }
    offsets[i] = sum
    sum += n
  }
  self.align()
  let start = self.bit >> 3
  guard sum <= self.input.length() - start else {
    raise Truncated("frame data")
  }
  guard !last || sum == self.input.length() - start else {
    raise Invalid("trailing frame data")
  }
  offsets[entries] = sum
  for i in 0..<=entries {
    offsets[i] += start
  }
  offsets
}

///|
const MAX_SAMPLES : Int32 = 160_000_000

///|
fn parse(data : BytesView) -> ModularFrame raise DecodeError {
  let stream = codestream(data)
  let r = Reader::new(stream)
  guard r.take(16) == 0x0aff else { raise Invalid("codestream signature") }
  let (width, height) = r.size()
  guard !r.flag() else { raise Unsupported("default XYB image") }
  let extra = r.flag()
  let orientation = if extra {
    let o = 1 + r.take(3)
    if r.flag() {
      ignore(r.size())
    }
    guard !r.flag() && !r.flag() else {
      raise Unsupported("preview or animation")
    }
    o
  } else {
    1
  }
  let floating = r.flag()
  let bit_depth = match (floating, r.take(2)) {
    (false, 0) => 8
    (false, 1) => 10
    (false, 2) => 12
    (true, 1) => 16
    (_, 3) => 1 + r.take(6)
    _ => raise Unsupported("floating point depth")
  }
  guard 8 <= bit_depth &&
    bit_depth <= 16 &&
    (!floating || (bit_depth == 16 && r.take(4) == 4)) else {
    raise Unsupported("sample depth")
  }
  ignore(r.flag()) // modular_16bit_buffers is an encoder guarantee.
  guard r.take(2) == 0 else { raise Unsupported("extra channels") }
  guard !r.flag() else { raise Unsupported("XYB") }
  let channels = r.channel_count()
  guard width <= MAX_SAMPLES / channels / height else {
    raise LimitExceeded("sample count")
  }
  if extra && !r.flag() {
    raise Unsupported("tone mapping")
  }
  guard r.take(2) == 0 && r.flag() else {
    raise Unsupported("image extensions or transform data")
  }
  r.align()
  let group_size = r.frame_size()
  let nx = (width + group_size - 1) / group_size
  let ny = (height + group_size - 1) / group_size
  let groups = nx * ny
  let lf = (nx + 7) / 8 * ((ny + 7) / 8)
  let entries = if groups == 1 { 1 } else { 2 + lf + groups }
  let offsets = r.directory(entries, groups)
  let header = {
    width,
    height,
    channels,
    bit_depth,
    floating,
    orientation,
    group_size,
    groups,
  }
  { header, stream, offsets, }
}

///|
/// Read one bare or boxed lossless Modular stream. Checks all section
/// extents without allocating a pixel array or decoding the payloads.
pub fn read_header(data : BytesView) -> Header raise DecodeError {
  parse(data).header
}
