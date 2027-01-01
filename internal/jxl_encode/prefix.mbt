// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Repeatedly join the lightest two subtrees, then walk the parent links
// from the root back to the leaves.
// Rescale the counts if a highly skewed tile needs more than 15 bits.
fn lengths(count : FixedArray[Int32]) -> FixedArray[Int32] {
  let n = count.length()
  let weight = FixedArray::make(2 * n, 0)
  let parent = FixedArray::make(2 * n, 0)
  let depth = FixedArray::make(n, 0)
  while true {
    for i in 0..<n {
      weight[i] = count[i]
    }
    let mut next = n
    while true {
      let mut x = -1
      let mut y = -1
      for i in 0..<next {
        if weight[i] > 0 {
          if x < 0 || weight[i] < weight[x] {
            y = x
            x = i
          } else if y < 0 || weight[i] < weight[y] {
            y = i
          }
        }
      }
      if y < 0 {
        parent[x] = 0
        break
      }
      weight[next] = weight[x] + weight[y]
      weight[x] = 0
      weight[y] = 0
      parent[x] = next
      parent[y] = next
      next += 1
    }
    let mut longest = 0
    for i = next - 1; i >= 0; i = i - 1 {
      if parent[i] > 0 {
        weight[i] = weight[parent[i]] + 1
      } else {
        weight[i] = 0
      }
      if i < n {
        depth[i] = weight[i]
        longest = longest.max(depth[i])
      }
    }
    if longest <= 15 {
      break
    }
    for i in 0..<n {
      count[i] = (count[i] + 1) / 2
    }
  }
  depth
}

///|
fn reversed(value : Int32, n : Int32) -> Int32 {
  let mut result = 0
  for i in 0..<n {
    result = (result << 1) | ((value >> i) & 1)
  }
  result
}

///|
fn Bits::alphabet(self : Bits, size : Int32) -> Unit {
  if size == 1 {
    self.put(1, 0)
  } else {
    let n = 31 - (size - 1).clz()
    self.put(1, 1)
    self.put(4, n)
    self.put(n, size - 1 - (1 << n))
  }
}

///|
// A one-leaf MA tree. Its five fields share a two-symbol prefix code.
// The predictor is the only nonzero field; offset 0, multiplier 1.
fn Bits::tree(self : Bits, predictor : Int32) -> Unit {
  self.put(1, 0) // no LZ77
  self.put(1, 1) // simple context map
  self.put(2, 0) // same distribution for all six contexts
  self.put(1, 1) // prefix code
  self.put(4, 15) // direct integer tokens
  self.alphabet(predictor + 1)
  self.put(2, 1) // simple code
  self.put(2, 1) // two symbols
  let width = 32 - predictor.clz()
  self.put(width, 0)
  self.put(width, predictor)
  self.put(5, 2) // property, predictor, offset, multiplier log and bits
}

///|
priv struct Code {
  depth : FixedArray[Int32]
  bits : FixedArray[Int32]
}

///|
fn Bits::prefix(self : Bits, count : FixedArray[Int32]) -> Code {
  self.put(1, 0) // no LZ77 or context map (one leaf)
  self.put(1, 1) // prefix code
  self.hybrid_config()
  let size = alphabet_size(count)
  self.alphabet(size)
  self.write_code(count, size)
}

///|
fn Bits::hybrid_config(self : Bits) -> Unit {
  self.put(4, 2) // direct tokens below 4
  self.put(2, 1) // one leading bit in larger tokens
  self.put(1, 0) // no trailing bits in tokens
}

///|
fn alphabet_size(count : FixedArray[Int32]) -> Int32 {
  let mut size = count.length()
  while count[size - 1] == 0 {
    size -= 1
  }
  size
}

///|
fn Bits::write_code(
  self : Bits,
  count : FixedArray[Int32],
  size : Int32,
) -> Code {
  let depth = lengths(count)
  let bits = FixedArray::make(count.length(), 0)
  if size > 1 {
    if depth[size - 1] == 0 {
      // One nonzero token repeated throughout the tile.
      self.put(2, 1)
      self.put(2, 0)
      self.put(32 - (size - 1).clz(), size - 1)
    } else {
      // Complex prefix code. Give each length 0..15 a four-bit code and
      // omit the repeat operators at positions 6 and 8 in the wire order.
      self.put(2, 0)
      for i in 0..<18 {
        self.put(2, if i == 6 || i == 8 { 0 } else { 1 })
      }
      for i in 0..<size {
        self.put(4, reversed(depth[i], 4))
      }
      let mut next = 0
      for len in 1..<=15 {
        next = next << 1
        for i in 0..<size {
          if depth[i] == len {
            bits[i] = reversed(next, len)
            next += 1
          }
        }
      }
    }
  }
  { depth, bits, }
}
