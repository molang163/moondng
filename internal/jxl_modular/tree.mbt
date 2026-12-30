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
  code : Code
  first_error : Int32
  error_codes : FixedArray[FixedArray[Int32]]
}

///|
fn Reader::model(
  self : Reader,
  general~ : Bool = false,
) -> Model raise DecodeError {
  let nodes = []
  let tree = self.entropy(6, 0).start(self)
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
      guard (general && predictor <= 13) ||
        predictor == 5 ||
        predictor == 6 ||
        predictor == 9 else {
        raise Unsupported("predictor")
      }
      nodes.push(Leaf(leaves, predictor, offset, (mantissa + 1) << shift))
      leaves += 1
    } else {
      guard total <= 4093 else { raise LimitExceeded("prediction tree") }
      nodes.push(Split(property, unpack_signed(tree.read(0)), total))
      total += 2
    }
  }
  tree.finish()
  self.budget.reserve(nodes.length() * 5)
  if !general && nodes.iter().any(n => n is Split(15, _, _)) {
    for node in nodes {
      guard node is (Split(15, _, _) | Leaf(_, 6, 0, 1)) else {
        raise Unsupported("mixed adaptive prediction")
      }
    }
  }
  let code = self.entropy(leaves, 0)
  let (first_error, error_codes) = if general {
    (0, FixedArray::make(0, FixedArray::make(0, 0)))
  } else {
    weighted_codes(nodes, code)
  }
  { nodes, code, first_error, error_codes, }
}

///|
// These properties are constant over one channel of a group.
fn Model::rule(
  self : Model,
  channel : Int32,
  stream : Int32,
) -> (Int32, Int32, Int32, Int32) raise DecodeError {
  let mut i = 0
  while i < self.nodes.length() {
    match self.nodes[i] {
      Leaf(ctx, predictor, offset, scale) =>
        return (ctx, predictor, offset, scale)
      Split(15, _, _) => return (-1, 6, 0, 1)
      Split(property, threshold, left) => {
        let value = match property {
          0 => channel
          1 => stream
          _ => raise Unsupported("per-pixel tree")
        }
        i = if value > threshold { left } else { left + 1 }
      }
    }
  }
  raise Invalid("prediction tree")
}
