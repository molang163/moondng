// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn Reader::small_uint(self : Reader, field : Int32) -> Int32 raise DecodeError {
  if !self.flag() {
    return 0
  }
  let n = self.take(field)
  (1 << n) + self.take(n)
}

///|
// Hybrid coding leaves a few high and low bits of an integer in the
// symbol. The middle bits follow the symbol in the bitstream.
priv struct Hybrid {
  split : Int32
  msb : Int32
  lsb : Int32
}

///|
fn Reader::hybrid(self : Reader, log : Int32) -> Hybrid raise DecodeError {
  let split = self.take(32 - log.clz())
  guard split <= log else { raise Invalid("hybrid split") }
  if split == log {
    return { split, msb: 0, lsb: 0, }
  }
  let msb = self.take(32 - split.clz())
  guard msb <= split else { raise Invalid("hybrid leading bits") }
  let lsb = self.take(32 - (split - msb).clz())
  guard lsb + msb <= split else { raise Invalid("hybrid trailing bits") }
  { split, msb, lsb, }
}

///|
#inline
fn Hybrid::expand(
  self : Hybrid,
  r : Reader,
  token : Int32,
) -> Int32 raise DecodeError {
  let first = 1 << self.split
  if token < first {
    return token
  }
  let k = self.msb + self.lsb
  let n = self.split - k + ((token - first) >> k)
  guard n + k <= 30 else { raise Unsupported("wide hybrid integer") }
  let base = 1 << self.msb
  let hi = base | ((token >> self.lsb) & (base - 1))
  let lo = token & ((1 << self.lsb) - 1)
  (((hi << n) | r.take(n)) << self.lsb) | lo
}

///|
priv struct EntropyCode {
  contexts : FixedArray[Int32]
  configs : FixedArray[Hybrid]
  tables : FixedArray[Prefix]
  ans : FixedArray[FixedArray[Int32]]
  first_run : Int32
  min_run : Int32
  length : Hybrid
}

///|
// Codebooks can be shared by all the groups. Token history is local to
// one section, including across the transitions between its planes.
priv struct Symbols {
  code : EntropyCode
  r : Reader
  mut state : Int32
  mut remaining : Int32
  mut last : Int32
  repeat_token : Int32
  copies : Backrefs?
}

///|
fn EntropyCode::start(
  self : EntropyCode,
  r : Reader,
  pixels~ : Bool = false,
  size~ : Int32 = 0,
  stride~ : Int32 = 0,
) -> Symbols raise DecodeError {
  // Our pixel run reader only handles prefix-coded repeats. Mixed ANS
  // and LZ77 needs a general history, including for distance symbols.
  guard !pixels || self.min_run == 0 || self.ans.is_empty() else {
    raise Unsupported("ANS with LZ77 history")
  }
  let state = if self.ans.is_empty() { 0x130000 } else { r.take(32) }
  guard state < 0 || state >= 65536 else { raise Invalid("ANS initial state") }
  {
    code: self,
    r,
    state,
    remaining: 0,
    // The repeat-only path starts with the same zero history as Backrefs.
    last: 0,
    copies: if size > 0 && self.min_run > 0 {
      Some(Backrefs::new(size, stride))
    } else {
      None
    },
    repeat_token: if pixels {
      1
    } else {
      0
    },
  }
}

///|
fn Symbols::finish(self : Symbols) -> Unit raise DecodeError {
  // ISO/IEC 18181-1 C.3.3 permits a final copy to outlast the requested
  // symbols. Its unused repetitions consume no further bits.
  guard self.state == 0x130000 else { raise Invalid("ANS final state") }
}

///|
fn Symbols::read(self : Symbols, ctx : Int32) -> Int32 raise DecodeError {
  if self.copies is Some(c) {
    return c.read(self, ctx)
  }
  if self.remaining > 0 {
    self.remaining -= 1
    return self.last
  }
  let code = self.code
  let cluster = code.contexts[ctx]
  let token = self.token(cluster)
  if token < code.first_run {
    self.last = code.configs[cluster].expand(self.r, token)
  } else {
    let extra = code.length.expand(self.r, token - code.first_run)
    guard extra <= 160000000 - code.min_run else {
      raise LimitExceeded("run length")
    }
    let length = code.min_run + extra
    let distance = code.contexts[code.contexts.length() - 1]
    let d = self.token(distance)
    // With a Modular row stride, special distance token 1 is the
    // immediate predecessor. Trees and context maps use linear distance 0.
    guard d == self.repeat_token else { raise Unsupported("non-run LZ77 copy") }
    self.remaining = length - 1
  }
  self.last
}

///|
fn Reader::clusters(
  self : Reader,
  n : Int32,
  depth : Int32,
  local_tables? : GroupTables,
) -> FixedArray[Int32] raise DecodeError {
  let map = FixedArray::make(n, 0)
  if n == 1 {
    return map
  }
  if self.flag() {
    let width = self.take(2)
    for i in 0..<n {
      map[i] = self.take(width)
    }
  } else {
    guard depth < 2 else { raise LimitExceeded("nested context map") }
    let mtf = self.flag()
    let order = FixedArray::makei(256, i => i)
    let stream = self.entropy(1, depth + 1, local_tables?).start(self)
    for i in 0..<n {
      let index = stream.read(0)
      guard index < 256 else { raise Invalid("cluster index") }
      let value = order[index]
      map[i] = value
      if mtf {
        for j = index; j > 0; j = j - 1 {
          order[j] = order[j - 1]
        }
        order[0] = value
      }
    }
    stream.finish()
  }
  map
}

///|
fn Reader::entropy(
  self : Reader,
  contexts : Int32,
  depth : Int32,
  local_tables? : GroupTables,
  pixel_code~ : Bool = false,
) -> EntropyCode raise DecodeError {
  let run = self.flag()
  let first_run = if run {
    match self.take(2) {
      0 => 224
      1 => 512
      2 => 4096
      _ => 8 + self.take(15)
    }
  } else {
    32768
  }
  let min_run = if run {
    match self.take(2) {
      0 => 3
      1 => 4
      2 => 5 + self.take(2)
      _ => 9 + self.take(8)
    }
  } else {
    0
  }
  let length = if run { self.hybrid(8) } else { { split: 0, msb: 0, lsb: 0, } }
  let n = if run { contexts + 1 } else { contexts }
  let map = self.clusters(n, depth, local_tables?)
  let mut count = 0
  let seen = FixedArray::make(256, false)
  for v in map {
    count = count.max(v + 1)
    seen[v] = true
  }
  for i in 0..<count {
    guard seen[i] else { raise Invalid("unused entropy cluster") }
  }
  let prefix = self.flag()
  let log = if prefix { 15 } else { 5 + self.take(2) }
  let configs = FixedArray::make(count, length)
  for i in 0..<count {
    configs[i] = self.hybrid(log)
  }
  if !prefix {
    let free = if local_tables is Some(pool) {
      pool.ans.length() - pool.used
    } else {
      0
    }
    self.budget.reserve(4096 * (count - free).max(0))
    let ans : FixedArray[FixedArray[Int32]] = FixedArray::make(count, [])
    for i in 0..<count {
      let slots = if local_tables is Some(pool) {
        let index = pool.used
        pool.used += 1
        if index == pool.ans.length() {
          pool.ans.push(FixedArray::make(4096, 0))
        }
        pool.ans[index]
      } else {
        FixedArray::make(4096, 0)
      }
      ans[i] = self.histogram(1 << log, slots)
    }
    return {
      contexts: map,
      configs,
      tables: [],
      ans,
      first_run,
      min_run,
      length,
    }
  }
  let sizes = FixedArray::make(count, 0)
  for i in 0..<count {
    sizes[i] = 1 + self.small_uint(4)
    guard sizes[i] <= 32768 else { raise Invalid("prefix alphabet") }
    self.budget.reserve(sizes[i])
  }
  let tables = FixedArray::make(count, Prefix::constant(0))
  // The pixel code can reference several histograms simultaneously.
  // Only reuse storage for a single histogram and charge every allocation.
  let reuse = if pixel_code && count == 1 { local_tables } else { None }
  for i in 0..<count {
    let table = self.prefix(sizes[i], reuse?)
    tables[i] = table
    let n = table.entries.length()
    if reuse is Some(pool) {
      let width = n.ctz()
      if physical_equal(table.entries, pool.slots[width]) {
        continue
      }
      pool.slots[width] = table.entries
    }
    self.budget.reserve(n)
  }
  { contexts: map, configs, tables, ans: [], first_run, min_run, length, }
}
