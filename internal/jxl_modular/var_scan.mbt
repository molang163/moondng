// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Geometry in the grid of eight-sample cells. Frequency storage always
// uses the longer side as its stride, independently of spatial rotation.
#valtype
priv struct Shape {
  w : Int32
  h : Int32
  order : Int32
  matrix : Int32
}

///|
fn geometry(w : Int32, h : Int32, order : Int32, matrix : Int32) -> Shape {
  { w, h, order, matrix, }
}

///|
let shapes : FixedArray[Shape] = [
  geometry(1, 1, 0, 0),
  geometry(1, 1, 1, 1),
  geometry(1, 1, 1, 2),
  geometry(1, 1, 1, 3),
  geometry(2, 2, 2, 4),
  geometry(4, 4, 3, 5),
  geometry(1, 2, 4, 6),
  geometry(2, 1, 4, 6),
  geometry(1, 4, 5, 7),
  geometry(4, 1, 5, 7),
  geometry(2, 4, 6, 8),
  geometry(4, 2, 6, 8),
  geometry(1, 1, 1, 9),
  geometry(1, 1, 1, 9),
  geometry(1, 1, 1, 10),
  geometry(1, 1, 1, 10),
  geometry(1, 1, 1, 10),
  geometry(1, 1, 1, 10),
  geometry(8, 8, 7, 11),
  geometry(4, 8, 8, 12),
  geometry(8, 4, 8, 12),
  geometry(16, 16, 9, 13),
  geometry(8, 16, 10, 14),
  geometry(16, 8, 10, 14),
  geometry(32, 32, 11, 15),
  geometry(16, 32, 12, 16),
  geometry(32, 16, 12, 16),
]

///|
// Increasing diagonals in a square frequency domain, reversing the
// direction at each step. A rectangular block samples fewer rows.
fn zigzag(w : Int32, h : Int32) -> FixedArray[Int32] {
  let a = FixedArray::make(w * h, 0)
  let ratio = w / h
  let mut cursor = 0
  for y in 0..<(h >> 3) {
    for x in 0..<(w >> 3) {
      a[cursor] = y * w + x
      cursor += 1
    }
  }
  for diag in 1..<(2 * w) {
    let top = (diag / ratio).min(h - 1)
    let bottom = ((diag - w + ratio) / ratio).max(0)
    for j = bottom; j <= top; j = j + 1 {
      let y = if (diag & 1) == 1 { j } else { top + bottom - j }
      let x = diag - ratio * y
      if x >= w / 8 || y >= h / 8 {
        a[cursor] = y * w + x
        cursor += 1
      }
    }
  }
  a
}

///|
priv struct Pass {
  direct : Int32
  scans : FixedArray[FixedArray[Int32]]
  entropy : EntropyCode
  presets : Int32
}

///|
// Only build large scan arrays when the frame actually uses them. In
// particular no 256x256 tables are allocated for a regular DCT8 image.
fn VFrame::passes(
  self : VFrame,
  q : VQuant,
  needed : Int32,
  used : Int32,
) -> (Array[Pass], FixedArray[FixedArray[Float]]) raise DecodeError {
  let r = self.parts[if self.parts.length() == 1 {
      0
    } else {
      1 + self.low_groups
    }]
  let weights = r.matrices(used, self.low_groups, q.model)
  let presets = 1 + r.take(32 - (self.groups - 1).clz())
  guard presets <= self.groups else { raise Invalid("HF presets") }
  let passes = []
  for _ in 0..<self.shifts.length() {
    passes.push(r.read_pass(presets, q, needed))
  }
  if self.parts.length() > 1 {
    r.end_section()
  }
  (passes, weights)
}

///|
fn Reader::read_pass(
  r : Reader,
  presets : Int32,
  q : VQuant,
  needed : Int32,
) -> Pass raise DecodeError {
  let mask = match r.take(2) {
    0 => 0x5f
    1 => 0x13
    2 => 0
    _ => r.take(13)
  }
  let perms = if mask != 0 {
    // Each permutation has a length, then at most one digit per AC
    // entry. Share its history across channels and orders in this pass.
    let mut remaining = mask
    let mut size = 0
    for shape in shapes {
      let bit = 1 << shape.order
      if (remaining & bit) != 0 {
        size += 3 * (1 + 63 * shape.w * shape.h)
        remaining = remaining ^ bit
      }
    }
    Some(r.entropy(8, 0).start(r, size~))
  } else {
    None
  }
  let scans : FixedArray[FixedArray[Int32]] = FixedArray::make(39, [])
  let mut done = 0
  for shape in shapes {
    let id = shape.order
    let bit = 1 << id
    if (done & bit) != 0 || ((mask | needed) & bit) == 0 {
      continue
    }
    done = done | bit
    let base = zigzag(8 * shape.w.max(shape.h), 8 * shape.h.min(shape.w))
    for c in 0..<3 {
      scans[id * 3 + (if c < 2 { 1 - c } else { 2 })] = if (mask & bit) != 0 &&
        perms is Some(bits) {
        let p = bits.permutation(base.length(), shape.w * shape.h)
        for j in 0..<p.length() {
          p[j] = base[p[j]]
        }
        p
      } else {
        base
      }
    }
  }
  if perms is Some(bits) {
    bits.finish()
  }
  let contexts = 495 * q.classes.count * presets
  guard contexts <= 4194304 else { raise LimitExceeded("HF histograms") }
  let entropy = r.entropy(contexts, 0)
  // Below the smallest split no cluster needs any additional bits.
  let mut split = 8
  for config in entropy.configs {
    split = split.min(config.split)
  }
  { scans, entropy, presets, direct: 1 << split, }
}

///|
// A nonnegative value packs the transform selector in the low five bits
// and its quantizer in the remaining bits. -1 marks interior cells.
fn VRegion::index(
  self : VRegion,
) -> (FixedArray[Int32], Int32) raise DecodeError {
  let a = self.meta[2]
  let n = a.length() / 2
  let w = self.width
  let cells = FixedArray::make(w * self.height, 0)
  let mut orders = 0
  let mut j = 0
  for i in 0..<cells.length() {
    if cells[i] != 0 {
      continue
    }
    guard j < n && a[j] >= 0 && a[j] < shapes.length() else {
      raise Invalid("transform selector")
    }
    let kind = a[j]
    let m = a[j + n]
    guard m >= 0 && m < 0x03ffffff else { raise Invalid("HF multiplier") }
    let rect = shapes[kind]
    let left = i % w
    let top = i / w
    guard left + rect.w <= w &&
      top + rect.h <= self.height &&
      (left & 31) + rect.w <= 32 &&
      (top & 31) + rect.h <= 32 else {
      raise Invalid("transform crosses group")
    }
    for y in 0..<rect.h {
      let start = i + y * w
      for x in 0..<rect.w {
        guard cells[start + x] == 0 else {
          raise Invalid("overlapping transforms")
        }
        cells[start + x] = -1
      }
    }
    cells[i] = ((1 + m) << 5) | kind
    orders = orders | (1 << rect.order)
    j += 1
  }
  guard j == n else { raise Invalid("surplus transform blocks") }
  (cells, orders)
}
