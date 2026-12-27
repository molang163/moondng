// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Main-image values in uncropped raster order. Only one buffer is allocated.
/// Floating samples are widened exactly to binary32, including signed zero
/// and subnormal values. JPEG XL may reconstruct intermediate values.
pub(all) enum SampleData {
  U16(Samples)
  U32(FixedArray[UInt32])
  F32(FixedArray[Float])
}

///|
fn SampleData::make(meta : Metadata, n : Int32) -> SampleData {
  if meta.sample_format == 3 {
    F32(FixedArray::make(n, 0.0))
  } else if meta.bits > 16 {
    U32(FixedArray::make(n, 0U))
  } else {
    U16(make_samples(n))
  }
}

///|
/// Number of samples, including all channels and masked margins.
pub fn SampleData::length(self : SampleData) -> Int32 {
  match self {
    U16(a) => a.length()
    U32(a) => a.length()
    F32(a) => a.length()
  }
}

///|
/// Read a sample without rounding or rescaling. Double represents all
/// unsigned 32-bit integers and all finite binary32 values exactly.
#alias("_[_]")
pub fn SampleData::at(self : SampleData, i : Int32) -> Double {
  match self {
    U16(a) => a[i].to_double()
    U32(a) => a[i].to_double()
    F32(a) => a[i].to_double()
  }
}

///|
fn SampleData::copy_to(
  self : SampleData,
  target : SampleData,
  src : Int32,
  dst : Int32,
  count : Int32,
) -> Unit raise DngError {
  match (self, target) {
    (U16(a), U16(b)) =>
      if count == 1 {
        b[dst] = a[src]
      } else {
        a.blit_to(b, src_offset=src, dst_offset=dst, len=count)
      }
    (U32(a), U32(b)) =>
      if count == 1 {
        b[dst] = a[src]
      } else {
        a.blit_to(b, src_offset=src, dst_offset=dst, len=count)
      }
    (F32(a), F32(b)) =>
      if count == 1 {
        b[dst] = a[src]
      } else {
        a.blit_to(b, src_offset=src, dst_offset=dst, len=count)
      }
    _ => raise Invalid("inconsistent sample format between blocks")
  }
}

///|
// Binary16 uses a 5-bit exponent and a 10-bit fraction. Adobe's 24-bit
// TIFF float uses 7 and 16 respectively. Neither format has to round
// when converted to binary32. Normalize subnormals before rebiasing.
// Preserve NaN and infinity here: the caller knows whether a value
// belongs to the image or merely occupies space in a padded tile.
fn expand_float(code : Int32, bits : Int32) -> Float {
  if bits == 32 {
    return Float::reinterpret_from_int(code)
  }
  let (frac_bits, bias) = if bits == 16 { (10, 15) } else { (16, 63) }
  let sign = code >> (bits - 1) << 31
  let mask = (1 << frac_bits) - 1
  let mut fraction = code & mask
  let mut exp = (code >> frac_bits) & (2 * bias + 1)
  if exp == 2 * bias + 1 {
    return Float::reinterpret_from_int(
      sign | 0x7f80_0000 | (fraction << (23 - frac_bits)),
    )
  }
  if exp == 0 {
    if fraction == 0 {
      return Float::reinterpret_from_int(sign)
    }
    exp = 1
    while fraction <= mask {
      fraction = fraction << 1
      exp -= 1
    }
    fraction = fraction & mask
  }
  Float::reinterpret_from_int(
    sign | ((exp + 127 - bias) << 23) | (fraction << (23 - frac_bits)),
  )
}

///|
// Non-byte-aligned integers are MSB first, even in a little-endian TIFF.
// Consume only the remaining bits of a byte at a time. A 31-bit code can
// cross five bytes, so a single 32-bit shift register would lose its top bits.
fn Tiff::unpack_unsigned(
  self : Tiff,
  start : Int32,
  bits : Int32,
  samples : FixedArray[UInt32],
  dest : Int32,
  n : Int32,
) -> Unit {
  if bits == 32 {
    for i in 0..<n {
      samples[dest + i] = self.word(start + 4 * i).reinterpret_as_uint()
    }
    return
  }
  let mut pos = start
  let mut left = 8
  for i in 0..<n {
    let mut value = 0
    let mut needed = bits
    while needed > 0 {
      let take = needed.min(left)
      left -= take
      needed -= take
      let part = (self.data[pos].to_int() >> left) & ((1 << take) - 1)
      value = (value << take) | part
      if left == 0 {
        pos += 1
        left = 8
      }
    }
    samples[dest + i] = value.reinterpret_as_uint()
  }
}

///|
// Floating samples without byte-plane prediction follow TIFF byte order.
// In particular, HDRMerge stores its little-endian 24-bit floats least
// significant byte first. Packed 24-bit unsigned integers are different.
fn Tiff::float_code(self : Tiff, pos : Int32, bits : Int32) -> Int32 {
  match bits {
    16 => self.short(pos)
    24 =>
      if self.le {
        self.short(pos) | (self.data[pos + 2].to_int() << 16)
      } else {
        (self.short(pos) << 8) | self.data[pos + 2].to_int()
      }
    _ => self.word(pos)
  }
}
