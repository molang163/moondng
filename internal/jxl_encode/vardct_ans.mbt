// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// One six-bit alphabet. The JPEG XL range ANS state uses a 4096-entry
// alias table, arranged as 64 buckets of 64 entries. The encoder looks up
// the inverse permutation, indexed by symbol and within-symbol residue.
priv struct AnsCode {
  freq : FixedArray[Int32]
  offset : FixedArray[Int32]
  inverse : FixedArray[Int32]
}

///|
fn Bits::ans_u8(self : Bits, v : Int32) -> Unit {
  if v == 0 {
    self.put(1, 0)
  } else {
    let n = 31 - v.clz()
    self.put(4, 1 | (n << 1))
    self.put(n, v - (1 << n))
  }
}

///|
// Fixed code for the bit widths of normalized counts.
let ans_log_bits : FixedArray[Int32] = [
  17, 11, 15, 3, 9, 7, 4, 2, 5, 6, 0, 33, 1,
]

///|
let ans_log_lengths : FixedArray[Int32] = [
  5, 4, 4, 4, 4, 4, 3, 3, 3, 3, 3, 6, 7,
]

///|
fn Bits::ans_histogram(self : Bits, count : FixedArray[Int32]) -> AnsCode {
  let size = alphabet_size(count)
  let mut total = 0
  let mut omit = 0
  for i, n in count {
    total += n
    if n > count[omit] {
      omit = i
    }
  }
  let freq = FixedArray::make(64, 0)
  let offset = FixedArray::make(64, 0)
  if count[omit] == total {
    self.put(2, 1)
    self.ans_u8(omit)
    freq[omit] = 4096
    return { freq, offset, inverse: [], }
  }
  // The decoder infers the largest count from the sum. Keep the rest
  // strictly below 2048 so only that count has a 12-bit width.
  // The largest bin owns at least 4096/48 slots. Each of the others
  // gains at most one from rounding, so the remainder stays positive.
  let mut remaining = 4096
  for i in 0..<size {
    if i != omit && count[i] != 0 {
      let v = ((count[i] * 4096 + total / 2) / total).clamp(min=1, max=2047)
      let discard = if size == 2 { 0 } else { (31 - v.clz()) >> 1 }
      freq[i] = v >> discard << discard
      remaining -= freq[i]
    }
  }
  freq[omit] = remaining
  if size == 2 {
    self.put(2, 3)
    self.ans_u8(0)
    self.ans_u8(1)
    self.put(12, freq[0])
  } else {
    self.put(2, 0)
    self.put(5, 27) // shift 6, omit the lower half of the mantissa
    self.ans_u8(size - 3)
    for i in 0..<size {
      let n = if i == omit { 12 } else { 32 - freq[i].clz() }
      self.put(ans_log_lengths[n], ans_log_bits[n])
    }
    for i in 0..<size {
      if i != omit && freq[i] > 1 {
        let n = 31 - freq[i].clz()
        self.put(n - (n >> 1), (freq[i] - (1 << n)) >> (n >> 1))
      }
    }
  }
  // Match the LIFO bucket order of internal/jxl/coding/ans.mbt.
  // Fill each short bucket with the tail of a longer one.
  let inverse = FixedArray::make(4096, 0)
  let left = freq.copy()
  let under = []
  let over = []
  let mut start = 0
  for i, n in freq {
    offset[i] = start
    start += n
    if n < 64 {
      under.push(i)
    } else if n > 64 {
      over.push(i)
    }
  }
  while under.pop() is Some(dst) {
    let src = over.pop().unwrap()
    let len = 64 - left[dst]
    left[src] -= len
    for j in 0..<len {
      inverse[offset[src] + left[src] + j] = dst * 64 + left[dst] + j
    }
    if left[src] < 64 {
      under.push(src)
    } else if left[src] > 64 {
      over.push(src)
    }
  }
  for i, n in left {
    for j in 0..<n {
      inverse[offset[i] + j] = i * 64 + j
    }
  }
  { freq, offset, inverse, }
}

///|
// Write in reverse decoding order, buffering only the renormalization
// words and integer payloads. Each packed token is (u << 9) | context.
fn Bits::ans_data(
  self : Bits,
  codes : FixedArray[AnsCode],
  map : FixedArray[Int32],
  tokens : Array[Int32],
) -> Unit {
  let mut state = 0x130000U // decoder final state
  let words = Array(capacity=tokens.length() / 4)
  for i = tokens.length() - 1; i >= 0; i = i - 1 {
    let t = tokens[i]
    let u = (t.reinterpret_as_uint() >> 9).reinterpret_as_int()
    let symbol = hybrid_token(u)
    let code = codes[map[t & 511]]
    if symbol >= 4 {
      let n = (symbol >> 1) - 1
      words.push(((u & ((1 << n) - 1)) << 5) | n)
    }
    let freq = code.freq[symbol].reinterpret_as_uint()
    if freq == 4096U {
      continue
    }
    if state >> 20 >= freq {
      words.push(((state.reinterpret_as_int() & 0xffff) << 5) | 16)
      state = state >> 16
    }
    let q = state / freq
    let j = code.offset[symbol] + (state - q * freq).reinterpret_as_int()
    state = (q << 12) | code.inverse[j].reinterpret_as_uint()
  }
  self.put(16, state.reinterpret_as_int() & 0xffff)
  self.put(16, (state >> 16).reinterpret_as_int())
  for i = words.length() - 1; i >= 0; i = i - 1 {
    self.put(words[i] & 31, words[i] >> 5)
  }
}

///|
fn Bits::ans_codes(
  self : Bits,
  map : FixedArray[Int32],
  counts : FixedArray[FixedArray[Int32]],
) -> FixedArray[AnsCode] {
  self.put(1, 0) // no LZ77
  if map.length() > 1 {
    let width = 32 - (counts.length() - 1).clz()
    // A coded map needs at least a 32-bit ANS state of its own.
    if width * map.length() <= 32 {
      self.put(1, 1)
      self.put(2, width)
      if width > 0 {
        for cluster in map {
          self.put(width, cluster)
        }
      }
    } else {
      self.put(2, 2) // context map with move-to-front
      let hist = FixedArray::make(48, 0)
      let tokens = Array(capacity=map.length())
      let order = FixedArray::makei(counts.length(), i => i)
      for cluster in map {
        let mut u = 0
        while order[u] != cluster {
          u += 1
        }
        for j = u; j > 0; j = j - 1 {
          order[j] = order[j - 1]
        }
        order[0] = cluster
        hist[hybrid_token(u)] += 1
        tokens.push(u << 9)
      }
      let code = self.ans_codes([], [hist])
      self.ans_data(code, [0], tokens)
    }
  }
  self.put(3, 2) // ANS with 64 symbols
  for _ in counts {
    self.put(6, 10) // hybrid configuration (2,1,0)
  }
  counts.map(count => self.ans_histogram(count))
}
