// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// One entropy context is shared by every coefficient of an 8x8 block
// until its sparsity and frequency position are known.
priv struct BlockClasses {
  dc : FixedArray[FixedArray[Int32]]
  q : FixedArray[Int32]
  map : FixedArray[Int32]
  count : Int32
}

///|
fn Reader::block_classes(self : Reader) -> BlockClasses raise DecodeError {
  let dc : FixedArray[FixedArray[Int32]] = [[], [], []]
  if self.flag() {
    return {
      dc,
      q: [],
      count: 15,
      map: [
        0, 1, 2, 2, 3, 3, 4, 5, 6, 6, 6, 6, 6, 7, 8, 9, 9, 10, 11, 12, 13, 14, 14,
        14, 14, 14, 7, 8, 9, 9, 10, 11, 12, 13, 14, 14, 14, 14, 14,
      ],
    }
  }
  let mut size = 39
  for c in 0..<3 {
    let n = self.take(4)
    let row = FixedArray::make(n, 0)
    for i in 0..<n {
      row[i] = unpack_signed(
        match self.take(2) {
          0 => self.take(4)
          1 => 16 + self.take(8)
          2 => 272 + self.take(16)
          _ => 65808 + self.take(32)
        },
      )
    }
    dc[c] = row
    size *= n + 1
  }
  let n = self.take(4)
  size *= n + 1
  guard size <= 39 * 64 else { raise Invalid("block class count") }
  let q = FixedArray::make(n, 0)
  for i in 0..<n {
    q[i] = match self.take(2) {
      0 => self.take(2)
      1 => 4 + self.take(3)
      2 => 12 + self.take(5)
      _ => 44 + self.take(8)
    }
  }
  let map = self.clusters(size, 0)
  let mut count = 0
  for v in map {
    count = count.max(v + 1)
  }
  guard count <= 16 else { raise Invalid("block class index") }
  { dc, q, map, count, }
}

///|
priv struct VQuant {
  gain : Float
  unit : FixedArray[Float]
  classes : BlockClasses
  factor : Float
  base_x : Float
  base_b : Float
  bias_x : Float
  bias_b : Float
  model : Model?
}

///|
fn Reader::v_quant(self : Reader) -> VQuant raise DecodeError {
  let unit : FixedArray[Float] = [1.0F / 32.0F, 0.25F, 0.5F]
  if !self.flag() {
    for i in 0..<3 {
      unit[i] = self.half()
    }
  }
  let scale = match self.take(2) {
    0 => 1 + self.take(11)
    1 => 2049 + self.take(11)
    2 => 4097 + self.take(12)
    _ => 8193 + self.take(16)
  }
  let lf = match self.take(2) {
    0 => 16
    1 => 1 + self.take(5)
    2 => 1 + self.take(8)
    _ => 1 + self.take(16)
  }
  let gain = 65536.0F / Float::from_int(scale)
  for i in 0..<3 {
    unit[i] = gain / Float::from_int(lf) * (unit[i] / 128.0F)
  }
  let classes = self.block_classes()
  let (factor, base_x, base_b, x, b) = if self.flag() {
    (84, 0.0F, 1.0F, 0, 0)
  } else {
    let f = match self.take(2) {
      0 => 84
      1 => 256
      2 => 2 + self.take(8)
      _ => 258 + self.take(16)
    }
    (f, self.half(), self.half(), self.take(8) - 128, self.take(8) - 128)
  }
  let factor = Float::from_int(factor)
  let bias_x = base_x + Float::from_int(x) / factor
  let bias_b = base_b + Float::from_int(b) / factor
  let model = if self.flag() { Some(self.model(general=true)) } else { None }
  { gain, unit, classes, factor, base_x, base_b, bias_x, bias_b, model, }
}
