// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// JPEG frame dimensions for a padded TIFF tile. Group adjacent CFA sites
/// horizontally so that predictor 1 looks back by the pattern width. Neither
/// the sample order nor the row stride changes (DNG 1.7.1, Compression).
pub fn layout(
  width : Int32,
  height : Int32,
  planes : Int32,
  cfa_width : Int32,
  cfa_height : Int32,
) -> (Int32, Int32, Int32) {
  let mut group = if cfa_height > 0 && (cfa_width == 2 || cfa_width == 4) {
    cfa_width
  } else {
    1
  }
  while group > 1 && (group * planes > 4 || width % group != 0) {
    group /= 2
  }
  (width / group, height, planes * group)
}

///|
// Estimate the magnitude bits of each predictor on a regular grid.
// Edges are independent of the choice. Bound the search even for large
// frames and keep the first predictor on ties.
pub fn choose_predictor(
  data : FixedArray[UInt16],
  width : Int32,
  height : Int32,
  components : Int32,
) -> Int32 {
  let stride = width * components
  let score = FixedArray::make(8, 0)
  let cols = (width - 1).min(128)
  let rows = (height - 1).min(128)
  for y in 0..<rows {
    let row = (1 + y * (height - 1) / rows) * stride
    for x in 0..<cols {
      let base = row + (1 + x * (width - 1) / cols) * components
      for ch in 0..<components {
        let i = base + ch
        let a = data[i - components].to_int()
        let b = data[i - stride].to_int()
        let c = data[i - stride - components].to_int()
        for p in 1..<=7 {
          let d = (data[i].to_int() - predict(p, a, b, c)) << 16 >> 16
          score[p] += 32 - d.abs().clz()
        }
      }
    }
  }
  let mut best = 1
  for p in 2..<=7 {
    if score[p] < score[best] {
      best = p
    }
  }
  best
}

///|
// T.81 Annex H. The two passes visit the same differences without storing
// another tile. The first column uses the pixel above, except at the origin.
#inline
fn differences(
  data : FixedArray[UInt16],
  width : Int32,
  height : Int32,
  components : Int32,
  bits : Int32,
  predictor : Int32,
  visit : (Int32, Int32, Int32) -> Unit,
) -> Unit {
  let stride = width * components
  let midpoint = 1 << (bits - 1)
  for y in 0..<height {
    for x in 0..<width {
      let base = y * stride + x * components
      for c in 0..<components {
        let i = base + c
        let pred = if x > 0 {
          let a = data[i - components].to_int()
          if predictor == 1 || y == 0 {
            a
          } else {
            predict(
              predictor,
              a,
              data[i - stride].to_int(),
              data[i - stride - components].to_int(),
            )
          }
        } else if y > 0 {
          data[i - stride].to_int()
        } else {
          midpoint
        }
        // Differences wrap modulo 65536, even for a 16-bit frame.
        let diff = (data[i].to_int() - pred) << 16 >> 16
        visit(c, 32 - diff.abs().clz(), diff)
      }
    }
  }
}

///|
// Keep at most seven pending bits between calls. A prefix or magnitude
// adds at most 16, so the accumulator fits on all targets.
priv struct Scan {
  out : @buffer.Buffer
  mut pending : Int32
  mut count : Int32
}

///|
#inline
fn Scan::put(self : Scan, value : Int32, n : Int32) -> Unit {
  self.pending = (self.pending << n) | value
  self.count += n
  while self.count >= 8 {
    self.count -= 8
    let b = (self.pending >> self.count).to_byte()
    self.out.write_byte(b)
    if b == 0xff {
      self.out.write_byte(0)
    }
  }
}

///|
/// Encode one validated, interleaved 2–16 bit frame with 1–4 components.
/// The DNG writer uses layout and always defaults to predictor 1.
pub fn encode(
  data : FixedArray[UInt16],
  width : Int32,
  height : Int32,
  components : Int32,
  bits : Int32,
  predictor~ : Int32 = 1,
) -> Bytes {
  let counts = FixedArray::makei(components, _ => FixedArray::make(18, 0))
  differences(data, width, height, components, bits, predictor, (c, n, _) => {
    counts[c][n] += 1
  })
  let out = @buffer.Buffer(capacity=data.length() * 2 + 192)
  out.write_bytesview(b"\xff\xd8\xff\xc3")
  out.write_uint16_be((8 + 3 * components).to_uint16())
  out.write_byte(bits.to_byte())
  out.write_uint16_be(height.to_uint16())
  out.write_uint16_be(width.to_uint16())
  out.write_byte(components.to_byte())
  for c in 0..<components {
    out.write_byte(c.to_byte())
    out.write_bytesview(b"\x11\x00")
  }
  let tables = FixedArray::makei(components, c => write_table(out, c, counts[c]))
  out.write_bytesview(b"\xff\xda")
  out.write_uint16_be((6 + 2 * components).to_uint16())
  out.write_byte(components.to_byte())
  for c in 0..<components {
    out.write_byte(c.to_byte())
    out.write_byte((c << 4).to_byte())
  }
  out.write_byte(predictor.to_byte())
  out.write_bytesview(b"\x00\x00")
  let scan = Scan::{ out, pending: 0, count: 0, }
  differences(data, width, height, components, bits, predictor, (c, n, diff) => {
    let table = tables[c]
    scan.put(table.codes[n], table.lengths[n])
    // T.81 H.1.2.2, DNG Appendix A issue 2. Category 16 means -32768
    // and takes no magnitude bits in DNG 1.1 and later.
    if n > 0 && n < 16 {
      let mask = (1 << n) - 1
      scan.put(if diff < 0 { diff + mask } else { diff }, n)
    }
  })
  if scan.count > 0 {
    let pad = 8 - scan.count
    scan.put((1 << pad) - 1, pad)
  }
  out.write_bytesview(b"\xff\xd9")
  out.to_bytes()
}
