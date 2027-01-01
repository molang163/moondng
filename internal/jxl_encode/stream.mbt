// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// JPEG XL fields are little-endian at bit level. At most 22 new bits
// plus the low 0-7 pending bits fit in a positive Int32.
priv struct Bits {
  out : @buffer.Buffer
  mut word : Int32
  mut used : Int32
}

///|
fn Bits::new() -> Bits {
  { out: @buffer.Buffer(), word: 0, used: 0, }
}

///|
#inline
fn Bits::put(self : Bits, n : Int32, value : Int32) -> Unit {
  let mut word = self.word | (value << self.used)
  let mut used = self.used + n
  while used >= 8 {
    self.out.write_byte(word.to_byte())
    word = word >> 8
    used -= 8
  }
  self.word = word
  self.used = used
}

///|
fn Bits::align(self : Bits) -> Unit {
  if self.used > 0 {
    self.put(8 - self.used, 0)
  }
}

///|
// The lossless Modular tiles carry the original linear samples. VarDCT
// tiles are XYB-encoded with an sRGB transfer function on output.
fn Bits::image_header(
  b : Bits,
  width : Int32,
  height : Int32,
  planes : Int32,
  bits : Int32,
  floating : Bool,
  xyb~ : Bool,
) -> Unit {
  b.put(16, 0x0aff)
  b.put(3, 0) // non-div8 size, 9-bit height
  b.put(9, height - 1)
  b.put(5, 0) // explicit width, also 9 bits
  b.put(9, width - 1)
  b.put(2, 0) // non-default image metadata, no extra fields
  // libjxl's integer output spans the entire destination type. Keep
  // 9-15 bit TIFF samples right-aligned in a 16-bit codestream.
  if floating {
    b.put(3, 3) // float, 16 bits
    b.put(4, 4) // five exponent bits
  } else if bits == 8 {
    b.put(3, 0)
  } else {
    b.put(3, 6) // integer, explicit depth
    b.put(6, 15)
  }
  b.put(3, 0) // 32-bit working buffers, no extra channels
  b.put(1, if xyb { 1 } else { 0 })
  b.put(2, 0) // explicit colour description without ICC
  b.put(2, if planes == 1 { 1 } else { 0 })
  b.put(2, 1) // D65
  if planes == 3 {
    b.put(2, 1) // sRGB primaries
  }
  b.put(1, 0)
  b.put(2, 2)
  b.put(4, if xyb { 11 } else { 6 }) // sRGB (CICP 13) or linear (CICP 8)
  b.put(2, 1) // relative intent
  b.put(2, 0) // extensions
  b.put(1, 1) // default transform data
  b.align()
}

///|
// The tile fits into one 256x256 group, with a single TOC entry.
fn Bits::finish_frame(b : Bits, group : Bytes) -> Bytes {
  b.put(5, 0) // one pass, no crop, replace
  b.put(1, 1) // last frame
  b.put(2, 0) // empty frame name
  b.put(6, 0) // restoration: no Gabor, no EPF, no extensions
  b.put(3, 0) // no frame extensions, no TOC permutation
  b.align()
  let size = group.length()
  if size < 1024 {
    b.put(2, 0)
    b.put(10, size)
  } else if size < 17408 {
    b.put(2, 1)
    b.put(14, size - 1024)
  } else {
    b.put(2, 2)
    b.put(22, size - 17408)
  }
  b.align()
  b.out.write_bytesview(group)
  b.out.to_bytes()
}

///|
// One bare, full-size, last Modular frame.
fn codestream(
  width : Int32,
  height : Int32,
  planes : Int32,
  bits : Int32,
  floating : Bool,
  group : Bytes,
) -> Bytes {
  let b = Bits::new()
  b.image_header(width, height, planes, bits, floating, xyb=false)
  b.put(3, 0) // regular frame with explicit parameters
  b.put(1, 1) // Modular
  b.put(5, 0) // no flags, no YCbCr, upsampling 1
  b.put(2, 1) // group size shift
  b.finish_frame(group)
}
