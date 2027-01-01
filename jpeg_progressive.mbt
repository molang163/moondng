// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Keep two bytes per signed coefficient on every target (including JS).
// Each block occupies 64 consecutive slots in zigzag order.
priv struct DctCoefficients(Samples)

///|
#alias("_[_]")
fn DctCoefficients::at(self : DctCoefficients, i : Int32) -> Int32 {
  self.0[i].to_int() << 16 >> 16
}

///|
#alias("_[_]=_")
fn DctCoefficients::set(
  self : DctCoefficients,
  i : Int32,
  value : Int32,
) -> Unit {
  self.0[i] = value.to_uint16()
}

///|
// T.81 G.1.1.1. A component starts with DC. Bands may be split,
// merged, and visited in any order as long as every coefficient in
// a refinement scan was last transmitted at exactly Ah.
fn DctPlane::advance(self : DctPlane, scan : DctScan) -> Bool raise DngError {
  guard scan.ss == 0 || self.bits[0] >= 0 else {
    raise Invalid("progressive JPEG AC scan before DC")
  }
  let expected = if scan.ah == 0 { -1 } else { scan.ah }
  for k in scan.ss..<=scan.se {
    guard self.bits[k] == expected else {
      raise Invalid("out-of-order progressive JPEG scan at coefficient \{k}")
    }
    self.bits[k] = scan.al
  }
  // A decoded raw block must carry all bands through the last bit.
  for bit in self.bits {
    if bit != 0 {
      return false
    }
  }
  true
}

///|
// T.81 G.1.2, Huffman coding. DC uses an arithmetic right shift in
// the encoder, so its low bits are restored directly, even below zero.
fn DctScan::progressive_block(
  self : DctScan,
  frame : DctFrame,
  part : DctPart,
  at : Int32,
) -> Unit raise DngError {
  let jpeg = frame.reader
  let coeff = part.plane.coeff
  let limit = if frame.differential() { 2048 } else { 1024 }
  if self.ss == 0 {
    let dc = if self.ah == 0 {
      let n = jpeg.dct_symbol(jpeg.tables[part.dc].unwrap())
      part.dc_value(jpeg_extend(jpeg.bits(n), n), frame.differential()) <<
      self.al
    } else {
      coeff[at] | (jpeg.bits(1) << self.al)
    }
    guard jpeg_dc_in_range(dc, limit, self.al) else {
      raise Invalid("progressive JPEG DC coefficient exceeds 11 bits")
    }
    coeff[at] = dc
    return
  }
  let table = frame.ac[part.ac].unwrap()
  let mut k = at + self.ss
  let end = at + self.se
  while k <= end && self.eob == 0 {
    let symbol = jpeg.dct_symbol(table)
    let mut run = symbol >> 4
    let size = symbol & 15
    if size == 0 && run < 15 {
      self.eob = (1 << run) + jpeg.bits(run)
      break
    }
    guard self.ah == 0 || size <= 1 else {
      raise Invalid("invalid progressive JPEG AC refinement magnitude")
    }
    // A new coefficient's sign precedes correction bits. For ZRL
    // the same loop skips 15 zeros and writes zero at the 16th.
    let value = jpeg_extend(jpeg.bits(size), size) << self.al
    guard value > -limit && value < limit else {
      raise Invalid("progressive JPEG AC coefficient exceeds 10 magnitude bits")
    }
    while k <= end {
      if self.ah != 0 && coeff[k] != 0 {
        coeff.correct(k, jpeg, self.al)
      } else if run > 0 {
        run -= 1
      } else {
        break
      }
      k += 1
    }
    guard k <= end else { raise Invalid("JPEG AC run past progressive band") }
    coeff[k] = value
    k += 1
  }
  if self.eob > 0 {
    // EOB runs suppress new coefficients, not the low bits of old ones.
    if self.ah != 0 {
      while k <= end {
        if coeff[k] != 0 {
          coeff.correct(k, jpeg, self.al)
        }
        k += 1
      }
    }
    self.eob -= 1
  }
}

///|
// AC point transforms truncate toward zero. Refinement increases the
// magnitude by 2^Al, never changing the sign (T.81 A.4, G.1.2.3).
fn DctCoefficients::correct(
  self : DctCoefficients,
  i : Int32,
  jpeg : JpegReader,
  al : Int32,
) -> Unit raise DngError {
  if jpeg.bits(1) != 0 {
    let v = self[i]
    self[i] = v + (if v > 0 { 1 << al } else { -(1 << al) })
  }
}

///|
fn DctPlane::reconstruct(self : DctPlane) -> Unit {
  if self.reference is None {
    self.pixels = FixedArray::make(self.width * self.height, 0)
  }
  let block = FixedArray::make(64, 0.0)
  let temp = FixedArray::make(64, 0.0)
  for by in 0..<((self.height + 7) / 8) {
    for bx in 0..<((self.width + 7) / 8) {
      let at = (by * self.stride + bx) * 64
      self.render_block(bx, by, at, block, temp)
    }
  }
  self.coeff = DctCoefficients(make_samples(0))
}

///|
fn DctPlane::render_block(
  self : DctPlane,
  bx : Int32,
  by : Int32,
  at : Int32,
  block : FixedArray[Double],
  temp : FixedArray[Double],
) -> Unit {
  let level = self.coeff[at] * self.quant[0]
  let mut zigzag_end = 1
  for k in 1..<64 {
    let value = self.coeff[at + k]
    if value != 0 {
      zigzag_end = k + 1
    }
    block[jpeg_zigzag[k]] = (value * self.quant[k]).to_double()
  }
  self.store(bx * 8, by * 8, level, zigzag_end, block, temp)
}

///|
/// T.81 A.4 drops low DC bits by arithmetic shift. Until the next
/// refinement a negative value may be below the final lower limit.
fn jpeg_dc_in_range(dc : Int32, limit : Int32, al : Int32) -> Bool {
  dc >= -limit >> al << al && dc < limit
}
