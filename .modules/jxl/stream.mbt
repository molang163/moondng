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
fn Bits::dimension(b : Bits, size : Int32) -> Unit {
  if size <= 512 {
    b.put(2, 0)
    b.put(9, size - 1)
  } else if size <= 8192 {
    b.put(2, 1)
    b.put(13, size - 1)
  } else {
    b.put(2, 2)
    b.put(18, size - 1)
  }
}

///|
// Bare codestream, one full-size Modular frame. The transfer function
// describes the input. It does not change the integer codes.
fn Bits::image_header(
  b : Bits,
  image : Pixels,
  bits : Int32,
  linear : Bool,
) -> Unit {
  b.put(16, 0x0aff)
  b.put(1, 0)
  b.dimension(image.height)
  b.put(3, 0)
  b.dimension(image.width)
  b.put(2, 0) // explicit metadata, no extras
  match bits {
    8 => b.put(3, 0)
    10 => b.put(3, 2)
    12 => b.put(3, 4)
    _ => {
      b.put(3, 6)
      b.put(6, bits - 1)
    }
  }
  b.put(4, 0) // wide working buffers, no extra channels, no XYB
  b.put(2, 0) // explicit colour description without ICC
  b.put(2, if image.channels == 1 { 1 } else { 0 })
  b.put(2, 1) // D65
  if image.channels == 3 {
    b.put(2, 1) // sRGB primaries
  }
  b.put(1, 0)
  b.put(2, 2)
  b.put(4, if linear { 6 } else { 11 }) // linear (CICP 8) or sRGB (CICP 13)
  b.put(2, 1) // relative intent
  b.put(2, 0)
  b.put(1, 1)
  b.align()
  b.put(3, 0) // regular frame with explicit parameters
  b.put(1, 1) // Modular
  b.put(5, 0) // no flags, no YCbCr, upsampling 1
  b.put(2, 1) // 256-pixel groups
  b.put(5, 0) // one pass, no crop, replace
  b.put(1, 1) // last frame
  b.put(2, 0) // empty frame name
  b.put(6, 0) // no restoration filters
  b.put(3, 0) // no extensions or TOC permutation
  b.align()
}

///|
// Each 256 x 256 group fits in the first three TOC ranges, even at
// three channels and 31 bits per Huffman symbol including extra bits.
fn Bits::section_length(b : Bits, size : Int32) -> Unit {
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
}

///|
// In a single group the LF global header also carries the samples.
// Otherwise it specifies the frame-wide colour transform, with an
// empty pixel stream. Each group then supplies its own prefix table.
fn Bits::group_header(b : Bits, global : Bool, rct : Bool) -> Unit {
  if global {
    b.put(1, 1) // default LF dequantization
    b.put(1, 0) // no shared MA tree
  }
  b.put(1, 0) // local tree
  b.put(1, 1) // default weighted predictor parameters
  if rct {
    b.put(2, 1)
    b.put(9, 0) // RCT 6, first channel 0
  } else {
    b.put(2, 0)
  }
  b.tree(5)
}

///|
fn directory(
  image : Pixels,
  bits : Int32,
  linear : Bool,
  frame : Frame,
) -> Bytes {
  let b = Bits::new()
  b.image_header(image, bits, linear)
  let global = Bits::new()
  if frame.groups.length() > 1 {
    global.group_header(true, frame.rct)
    ignore(global.prefix([1]))
    global.align()
    b.section_length(global.out.length())
    let lf = (image.width + 2047) / 2048 * ((image.height + 2047) / 2048)
    for _ in 0..<(lf + 1) {
      b.section_length(0) // LF groups and HF global
    }
  }
  for group in frame.groups {
    b.section_length(group.size)
  }
  b.align()
  b.out.write_bytesview(global.out.to_bytes())
  b.out.to_bytes()
}
