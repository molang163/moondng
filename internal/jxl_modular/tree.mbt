// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
#inline
fn unpack_signed(v : Int32) -> Int32 {
  (v >> 1) ^ -(v & 1)
}

///|
// Branches refer to adjacent children in breadth-first order. A leaf
// selects both the residual distribution and the reconstruction rule.
priv enum Node {
  Split(Int32, Int32, Int32)
  Leaf(Int32, Int32, Int32, Int32)
}

///|
priv struct Model {
  nodes : Array[Node]
  code : EntropyCode
  weights : FixedArray[Int32]?
  first_error : Int32
  error_codes : FixedArray[FixedArray[Int32]]
}

///|
fn Reader::model(
  self : Reader,
  local_tables? : GroupTables,
) -> Model raise DecodeError {
  let nodes = []
  let tree = self.entropy(6, 0, local_tables?).start(self)
  let mut total = 1
  let mut leaves = 0
  let mut level_end = 1
  let mut depth = 0
  while nodes.length() < total {
    if nodes.length() == level_end {
      depth += 1
      guard depth <= 32 else { raise LimitExceeded("prediction depth") }
      level_end = total
    }
    let property = tree.read(1) - 1
    if property < 0 {
      let predictor = tree.read(2)
      let offset = unpack_signed(tree.read(3))
      let shift = tree.read(4)
      let mantissa = tree.read(5)
      guard shift < 31 && mantissa < 0x7fffffff >> shift else {
        raise Invalid("residual multiplier")
      }
      guard predictor <= 13 else { raise Unsupported("predictor") }
      nodes.push(Leaf(leaves, predictor, offset, (mantissa + 1) << shift))
      leaves += 1
    } else {
      guard total <= 8189 else { raise LimitExceeded("prediction tree") }
      nodes.push(Split(property, unpack_signed(tree.read(0)), total))
      total += 2
    }
  }
  tree.finish()
  self.budget.reserve(nodes.length() * 5)
  let code = self.entropy(leaves, 0, local_tables?, pixel_code=true)
  let (first_error, error_codes) = weighted_codes(nodes, code)
  { nodes, code, first_error, error_codes, weights: None, }
}
