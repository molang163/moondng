// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// The low bits of a section form the index. Copying a short code into
// every suffix avoids a second lookup even for the fifteen-bit alphabet.
priv struct Prefix {
  entries : FixedArray[Int32]
}

///|
// The low five bits cache the entire length for split-zero literals
// up to token 17. All other paths use just the depth and the symbol.
fn prefix_entry(symbol : Int32, depth : Int32) -> Int32 {
  let extra = (symbol - 1).clamp(min=0, max=16)
  (symbol << 9) | (depth << 5) | (depth + extra)
}

///|
#inline
fn Prefix::read(self : Prefix, r : Reader) -> Int32 raise DecodeError {
  let value = self.entries[r.window() & (self.entries.length() - 1)]
  r.bit += (value >> 5) & 15
  guard r.bit <= r.bit_limit else { raise Truncated("prefix code") }
  value >> 9
}

///|
fn Prefix::constant(symbol : Int32) -> Prefix {
  { entries: [prefix_entry(symbol, 0)], }
}

///|
// Each complete prefix code overwrites its whole table. One per width
// costs at most 65,535 Int32s. Each local ANS histogram needs its own
// 4,096 slots until the group is finished, including trees and maps.
priv struct GroupTables {
  ans : Array[FixedArray[Int32]]
  mut used : Int32
  slots : FixedArray[FixedArray[Int32]]
}

///|
// Count codewords at each depth before allocating any lookup table.
// Canonical codes of equal length are assigned in increasing symbol order.
fn Prefix::canonical(
  depths : FixedArray[Int32],
  reuse? : GroupTables,
) -> Prefix raise DecodeError {
  let counts = FixedArray::make(16, 0)
  let mut width = 0
  let mut last = -1
  let mut symbols = 0
  for symbol, depth in depths {
    if depth != 0 {
      counts[depth] += 1
      symbols += 1
      width = width.max(depth)
      last = symbol
    }
  }
  guard width != 0 else { raise Invalid("empty prefix code") }
  if symbols == 1 {
    return Prefix::constant(last)
  }
  let mut start = 0
  for depth in 1..<=width {
    let n = counts[depth]
    counts[depth] = start
    start += n
    guard start <= 1 << depth else { raise Invalid("overfull prefix code") }
    start = start << 1
  }
  guard start == 2 << width else { raise Invalid("incomplete prefix code") }
  let entries = if reuse is Some(pool) && !pool.slots[width].is_empty() {
    pool.slots[width]
  } else {
    FixedArray::make(1 << width, 0)
  }
  for symbol, depth in depths {
    if depth == 0 {
      continue
    }
    let mut code = counts[depth]
    counts[depth] += 1
    let mut reversed = 0
    for _ in 0..<depth {
      reversed = (reversed << 1) | (code & 1)
      code = code >> 1
    }
    let entry = prefix_entry(symbol, depth)
    for slot = reversed; slot < entries.length(); slot = slot + (1 << depth) {
      entries[slot] = entry
    }
  }
  { entries, }
}

///|
fn Reader::simple_prefix(
  self : Reader,
  alphabet : Int32,
) -> Prefix raise DecodeError {
  let count = self.take(2) + 1
  let bits = 32 - (alphabet - 1).clz()
  let depths = FixedArray::make(alphabet, 0)
  let symbols = FixedArray::make(count, 0)
  for i in 0..<count {
    let s = self.take(bits)
    guard s < alphabet && depths[s] == 0 else {
      raise Invalid("simple prefix symbol")
    }
    depths[s] = 1
    symbols[i] = s
  }
  if count == 4 && !self.flag() {
    for s in symbols {
      depths[s] = 2
    }
  } else {
    for i in 1..<count {
      depths[symbols[i]] = (i + 1).min(count - 1)
    }
  }
  Prefix::canonical(depths)
}

///|
// The six possible lengths of the code-length alphabet itself use a
// fixed code. Bits here are listed in order of consumption.
fn Reader::meta_length(self : Reader) -> Int32 raise DecodeError {
  match self.take(2) {
    0 => 0
    1 => 4
    2 => 3
    _ => if !self.flag() { 2 } else if self.flag() { 5 } else { 1 }
  }
}

///|
fn Reader::prefix(
  self : Reader,
  alphabet : Int32,
  reuse? : GroupTables,
) -> Prefix raise DecodeError {
  if alphabet == 1 {
    return Prefix::constant(0)
  }
  let skip = self.take(2)
  if skip == 1 {
    return self.simple_prefix(alphabet)
  }
  let order : FixedArray[Int32] = [
    1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15,
  ]
  let lens = FixedArray::make(18, 0)
  let mut space = 32
  for i in skip..<18 {
    let d = self.meta_length()
    lens[order[i]] = d
    if d != 0 {
      space -= 32 >> d
      if space <= 0 {
        break
      }
    }
  }
  let meta = Prefix::canonical(lens)
  let depths = FixedArray::make(alphabet, 0)
  space = 32768
  let mut i = 0
  let mut recent = 8
  let mut run = 0
  let mut previous = -1
  while i < alphabet && space > 0 {
    let code = meta.read(self)
    if code < 16 {
      run = 0
      if code > 0 {
        recent = code
        space -= 32768 >> code
        depths[i] = code
      }
      i += 1
    } else {
      // Repeated repeat codes extend one run. Only append the increase.
      let bits = code - 14
      if previous != code {
        run = 0
      }
      let base = if run == 0 { 0 } else { (run - 2) << bits }
      let total = base + 3 + self.take(bits)
      let end = i + total - run
      guard end <= alphabet else { raise Invalid("code length repeat") }
      if code == 16 {
        space -= (end - i) << (15 - recent)
        for j in i..<end {
          depths[j] = recent
        }
      }
      run = total
      i = end
    }
    previous = code
  }
  guard space == 0 else { raise Invalid("prefix lengths") }
  Prefix::canonical(depths, reuse?)
}
