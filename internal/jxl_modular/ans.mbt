// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// The writer in ../jxl_encode/vardct_ans.mbt uses the same normalized
// distribution format. Each bucket holds a contiguous range of ranks
// from its own symbol, followed by ranks from at most one other symbol.
fn alias_slots(
  freq : FixedArray[Int32],
  slots : FixedArray[Int32],
) -> FixedArray[Int32] raise DecodeError {
  let size = 4096 / freq.length()
  let small = []
  let large = []
  let left = freq.copy()
  for symbol, n in freq {
    if n == 4096 {
      // A singleton consumes no state: its inverse map is the identity.
      for i in 0..<4096 {
        slots[i] = (4095 << 20) | (i << 8) | symbol
      }
      return slots
    }
    if n < size {
      small.push(symbol)
    } else if n > size {
      large.push(symbol)
    }
  }
  while small.pop() is Some(bucket) {
    guard large.pop() is Some(source) else {
      raise Invalid("ANS normalization")
    }
    let missing = size - left[bucket]
    left[source] -= missing
    let base = bucket * size + left[bucket]
    for i in 0..<missing {
      slots[base + i] = ((freq[source] - 1) << 20) |
        ((left[source] + i) << 8) |
        source
    }
    if left[source] < size {
      small.push(source)
    } else if left[source] > size {
      large.push(source)
    }
  }
  for symbol, n in left {
    for rank in 0..<n {
      slots[symbol * size + rank] = ((freq[symbol] - 1) << 20) |
        (rank << 8) |
        symbol
    }
  }
  slots
}

///|
// Fixed code for floor(log2(frequency))+1, zero or a repeat.
fn Reader::frequency_width(self : Reader) -> Int32 raise DecodeError {
  let look = self.window()
  match look & 7 {
    0 => {
      ignore(self.take(3))
      10
    }
    2 => {
      ignore(self.take(3))
      7
    }
    4 => {
      ignore(self.take(3))
      6
    }
    5 => {
      ignore(self.take(3))
      8
    }
    6 => {
      ignore(self.take(3))
      9
    }
    _ =>
      match self.take(4) {
        3 => 3
        7 => 5
        9 => 4
        11 => 1
        15 => 2
        _ =>
          if self.flag() {
            0
          } else if self.flag() {
            11
          } else if self.flag() {
            13
          } else {
            12
          }
      }
  }
}

///|
fn Reader::histogram(
  self : Reader,
  alphabet : Int32,
  slots : FixedArray[Int32],
) -> FixedArray[Int32] raise DecodeError {
  let freq = FixedArray::make(alphabet, 0)
  if self.flag() {
    let pair = self.flag()
    let a = self.small_uint(3)
    guard a < alphabet else { raise Invalid("ANS symbol") }
    if pair {
      let b = self.small_uint(3)
      guard b < alphabet && b != a else { raise Invalid("ANS symbol pair") }
      freq[a] = self.take(12)
      freq[b] = 4096 - freq[a]
    } else {
      freq[a] = 4096
    }
    return alias_slots(freq, slots)
  }
  if self.flag() {
    let n = 1 + self.small_uint(3)
    guard n <= alphabet else { raise Invalid("flat ANS alphabet") }
    for i in 0..<n {
      freq[i] = 4096 / n + (if i < 4096 % n { 1 } else { 0 })
    }
    return alias_slots(freq, slots)
  }
  let mut log = 0
  while log < 3 && self.flag() {
    log += 1
  }
  let shift = (1 << log) - 1 + self.take(log)
  guard shift <= 13 else { raise Invalid("ANS precision") }
  let size = 3 + self.small_uint(3)
  guard size <= alphabet else { raise Invalid("ANS alphabet") }
  let widths = FixedArray::make(size, -1)
  let mut omit = 0
  let mut i = 0
  while i < size {
    let bits = self.frequency_width()
    if bits == 13 {
      let count = 4 + self.small_uint(3)
      guard i + count <= size else { raise Invalid("ANS frequency repeat") }
      i += count
    } else {
      widths[i] = bits
      if bits > widths[omit] {
        omit = i
      }
      i += 1
    }
  }
  guard widths[omit] > 0 else { raise Invalid("empty ANS distribution") }
  let mut left = 4096
  for j, width in widths {
    if j == omit {
      continue
    }
    if width < 0 {
      if j > 0 {
        freq[j] = freq[j - 1]
      }
    } else if width > 0 {
      let top = width - 1
      let read = (shift - ((12 - top) >> 1)).clamp(min=0, max=top)
      freq[j] = (1 << top) | (self.take(read) << (top - read))
    }
    left -= freq[j]
  }
  guard left > 0 else { raise Invalid("negative ANS remainder") }
  freq[omit] = left
  alias_slots(freq, slots)
}

///|
#inline
fn ans_step(x : Int32, slot : Int32) -> Int32 {
  let scale = ((slot >> 20) & 4095) + 1
  ((x >> 12) & 0xfffff) * scale + ((slot >> 8) & 4095)
}

///|
#inline
fn Symbols::token(self : Symbols, cluster : Int32) -> Int32 raise DecodeError {
  if self.code.ans.is_empty() {
    return self.code.tables[cluster].read(self.r)
  }
  let x = self.state
  let slot = self.code.ans[cluster][x & 4095]
  let next = ans_step(x, slot)
  self.state = if next >= 0 && next < 65536 {
    (next << 16) | self.r.take(16)
  } else {
    next
  }
  slot & 255
}
