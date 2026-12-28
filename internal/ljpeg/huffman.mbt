// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv struct Table {
  lengths : FixedArray[Int32]
  codes : FixedArray[Int32]
}

///|
// T.81 Annex K. There are only 17 difference categories, so a bit set
// per subtree suffices. Merge the two lightest subtrees, increasing the
// depth of all their leaves. Consume the histogram as we go.
fn code_lengths(weights : FixedArray[Int32]) -> FixedArray[Int32] {
  // A final dummy leaf of minimum weight reserves the all-ones code for
  // scan padding. Prefer higher indices on ties to merge it first.
  weights[17] = 1
  let leaves = FixedArray::makei(18, i => 1 << i)
  let depth = FixedArray::make(18, 0)
  while true {
    let mut a = -1
    let mut b = -1
    for i in 0..<18 {
      if weights[i] == 0 {
        continue
      }
      if a < 0 || weights[i] <= weights[a] {
        b = a
        a = i
      } else if b < 0 || weights[i] <= weights[b] {
        b = i
      }
    }
    if b < 0 {
      break
    }
    weights[a] += weights[b]
    weights[b] = 0
    leaves[a] = leaves[a] | leaves[b]
    for mask = leaves[a]; mask != 0; mask = mask & (mask - 1) {
      depth[mask.ctz()] += 1
    }
  }
  // With at most 18 leaves, the only tree exceeding JPEG's 16-bit
  // limit ends in depths 15,16,17,17. Balance that four-leaf subtree.
  if depth[17] == 17 {
    for i in 0..<18 {
      if depth[i] >= 15 {
        depth[i] = 16
      }
    }
  }
  depth
}

///|
// Emit one DC table (DHT) and record its canonical codes in category order.
fn write_table(
  out : @buffer.Buffer,
  index : Int32,
  weights : FixedArray[Int32],
) -> Table {
  let lengths = code_lengths(weights)
  let counts = FixedArray::make(17, 0)
  for n in 0..<17 {
    counts[lengths[n]] += 1
  }
  out.write_bytesview(b"\xff\xc4")
  out.write_uint16_be((19 + 17 - counts[0]).to_uint16())
  out.write_byte(index.to_byte())
  for size in 1..<=16 {
    out.write_byte(counts[size].to_byte())
  }
  let codes = FixedArray::make(17, 0)
  let mut next = 0
  for size in 1..<=16 {
    next = next << 1
    for n in 0..<17 {
      if lengths[n] == size {
        out.write_byte(n.to_byte())
        codes[n] = next
        next += 1
      }
    }
  }
  { lengths, codes, }
}
