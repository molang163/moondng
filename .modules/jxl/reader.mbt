// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Unsupported means this stream requires a different decoder. The
/// remaining cases distinguish broken input from a local resource limit.
#derive(Debug, Eq)
pub(all) suberror DecodeError {
  Invalid(String)
  Truncated(String)
  Unsupported(String)
  LimitExceeded(String)
}

///|
pub impl Show for DecodeError with fn output(self, out) {
  match self {
    Invalid(s) => out <+ "invalid JPEG XL: \{s}"
    Truncated(s) => out <+ "truncated JPEG XL: \{s}"
    Unsupported(s) => out <+ "unsupported JPEG XL: \{s}"
    LimitExceeded(s) => out <+ "JPEG XL limit exceeded: \{s}"
  }
}

///|
// Charge both the tables and the temporary alphabet sizes. All sections
// spend the same allowance, even when they declare independent models.
priv struct Budget {
  mut entries : Int32
}

///|
fn Budget::reserve(self : Budget, n : Int32) -> Unit raise DecodeError {
  guard n <= self.entries else { raise LimitExceeded("model storage") }
  self.entries -= n
}

///|
// Section offsets are bytes. Only the header and each individual
// section need bit positions, bounded before multiplying by eight.
priv struct Reader {
  input : BytesView
  mut bit : Int32
  bit_limit : Int32
  budget : Budget
}

///|
fn Reader::new(
  input : BytesView,
  budget~ : Budget = { entries: 1048576, },
) -> Reader {
  {
    input,
    bit: 0,
    bit_limit: input.length().min(MAX_SECTION_BYTES) * 8,
    budget,
  }
}

///|
// As an unaligned little-endian word with zero padding. Readers validate
// consumption separately, including the final partial word.
fn tail_word(src : BytesView, i : Int32) -> UInt64 {
  let mut tail = 0UL
  for j = src.length() - 1; j >= i; j = j - 1 {
    tail = (tail << 8) | src[j].to_uint64()
  }
  tail
}

///|
#inline
fn Reader::window(self : Reader) -> Int32 {
  let i = self.bit >> 3
  let word = if i <= self.input.length() - 8 {
    self.input.unsafe_read_uint64_le(i)
  } else {
    tail_word(self.input, i)
  }
  (word >> (self.bit & 7)).to_int()
}

///|
// Widths of at most 24 bits are the common case. Larger integers
// such as the longest TOC entry split at a byte boundary in the field.
fn Reader::take(self : Reader, n : Int32) -> Int32 raise DecodeError {
  if n > 24 {
    let lo = self.take(16)
    return lo | (self.take(n - 16) << 16)
  }
  guard self.bit + n <= self.bit_limit else { raise Truncated("bit field") }
  let value = self.window() & ((1 << n) - 1)
  self.bit += n
  value
}

///|
fn Reader::flag(self : Reader) -> Bool raise DecodeError {
  self.take(1) != 0
}

///|
fn Reader::align(self : Reader) -> Unit raise DecodeError {
  guard self.take(-self.bit & 7) == 0 else {
    raise Invalid("nonzero alignment bits")
  }
}
