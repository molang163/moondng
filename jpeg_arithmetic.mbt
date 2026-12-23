// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// ITU-T T.81 B.2.4.3. Conditioning persists across scans. Probability
// estimates and DC history start over at every SOS and restart marker.
priv struct JpegDac {
  dc : FixedArray[Int32]
  ac : FixedArray[Int32]
}

///|
fn JpegDac::new() -> JpegDac {
  // F.1.4.4.1.4 and F.1.4.4.2.1: L = 0, U = 1 and Kx = 5.
  { dc: FixedArray::make(4, 0x10), ac: FixedArray::make(4, 5), }
}

///|
fn JpegDac::parse(self : JpegDac, p : BytesView) -> Unit raise DngError {
  guard !p.is_empty() && p.length() % 2 == 0 else {
    raise Invalid("invalid JPEG DAC length")
  }
  for i = 0; i < p.length(); i = i + 2 {
    let table = p[i].to_int()
    let value = p[i + 1].to_int()
    match table {
      0..<=3 if (value & 15) <= value >> 4 => self.dc[table] = value
      0x10..<=0x13 if value >= 1 && value <= 63 => self.ac[table - 16] = value
      _ => raise Invalid("invalid JPEG arithmetic conditioning table")
    }
  }
}

///|
// T.81 Table D.3 in index order. Qe is the estimated LPS interval size.
let jpeg_qe : FixedArray[Int32] = [
  0x5a1d, 0x2586, 0x1114, 0x080b, 0x03d8, 0x01da, 0x00e5, 0x006f, 0x0036, 0x001a,
  0x000d, 0x0006, 0x0003, 0x0001, 0x5a7f, 0x3f25, 0x2cf2, 0x207c, 0x17b9, 0x1182,
  0x0cef, 0x09a1, 0x072f, 0x055c, 0x0406, 0x0303, 0x0240, 0x01b1, 0x0144, 0x00f5,
  0x00b7, 0x008a, 0x0068, 0x004e, 0x003b, 0x002c, 0x5ae1, 0x484c, 0x3a0d, 0x2ef1,
  0x261f, 0x1f33, 0x19a8, 0x1518, 0x1177, 0x0e74, 0x0bfb, 0x09f8, 0x0861, 0x0706,
  0x05cd, 0x04de, 0x040f, 0x0363, 0x02d4, 0x025c, 0x01f8, 0x01a4, 0x0160, 0x0125,
  0x00f6, 0x00cb, 0x00ab, 0x008f, 0x5b12, 0x4d04, 0x412c, 0x37d8, 0x2fe8, 0x293c,
  0x2379, 0x1edf, 0x1aa9, 0x174e, 0x1424, 0x119c, 0x0f6b, 0x0d51, 0x0bb6, 0x0a40,
  0x5832, 0x4d1c, 0x438e, 0x3bdd, 0x34ee, 0x2eae, 0x299a, 0x2516, 0x5570, 0x4ca9,
  0x44d9, 0x3e22, 0x3824, 0x32b4, 0x2e17, 0x56a8, 0x4f46, 0x47e5, 0x41cf, 0x3c3d,
  0x375e, 0x5231, 0x4c0f, 0x4639, 0x415e, 0x5627, 0x50e7, 0x4b85, 0x5597, 0x504f,
  0x5a10, 0x5522, 0x59eb,
]

///|
// A negative next LPS index denotes Switch_MPS = 1.
let jpeg_next_lps : FixedArray[Int32] = [
  -1, 14, 16, 18, 20, 23, 25, 28, 30, 33, 35, 9, 10, 12, -15, 36, 38, 39, 40, 42,
  43, 45, 46, 48, 49, 51, 52, 54, 56, 57, 59, 60, 62, 63, 32, 33, -37, 64, 65, 67,
  68, 69, 70, 72, 73, 74, 75, 77, 78, 79, 48, 50, 50, 51, 52, 53, 54, 55, 56, 57,
  58, 59, 61, 61, -65, 80, 81, 82, 83, 84, 86, 87, 87, 72, 72, 74, 74, 75, 77, 77,
  -80, 88, 89, 90, 91, 92, 93, 86, -88, 95, 96, 97, 99, 99, 93, -95, 101, 102, 103,
  104, 99, 105, 106, 107, 103, -105, 108, 109, 110, 111, -110, 112, -112,
]

///|
let jpeg_next_mps : FixedArray[Int32] = [
  1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 13, 15, 16, 17, 18, 19, 20, 21, 22,
  23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 9, 37, 38, 39, 40, 41, 42,
  43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62,
  63, 32, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 48, 81, 82,
  83, 84, 85, 86, 87, 71, 89, 90, 91, 92, 93, 94, 86, 96, 97, 98, 99, 100, 93, 102,
  103, 104, 99, 106, 107, 103, 109, 107, 111, 109, 111,
]

///|
// Tables F.4 and F.5 allocate 49 DC and 245 AC bins per destination.
// The last bin always has MPS = 0 and Qe = 0x5a1d (signs, DC refinement).
const JPEG_FIXED_BIN : Int32 = 4 * (49 + 245)

///|
priv struct JpegArith {
  reader : JpegReader
  dac : JpegDac
  bins : FixedArray[Int32]
  prediction : FixedArray[Int32]
  context : FixedArray[Int32]
  mut interval : Int32
  mut code : Int32
  mut bits : Int32
}

///|
// D.2.6: FF 00 represents one data byte. A marker supplies zero bits
// as long as needed, even if the encoder omitted the entire final byte.
// Leave the marker in place for the scan/restart reader.
fn JpegReader::arithmetic_byte(self : JpegReader) -> Int32 raise DngError {
  let b = self.byte()
  if b == 0xff && self.byte() != 0 {
    self.pos -= 2
    return 0
  }
  b
}

///|
fn JpegArith::init(self : JpegArith) -> Unit raise DngError {
  self.interval = 0x10000
  let high = self.reader.arithmetic_byte()
  self.code = (high << 8) | self.reader.arithmetic_byte()
  self.bits = 0
}

///|
fn JpegArith::new(
  reader : JpegReader,
  dac : JpegDac,
) -> JpegArith raise DngError {
  let arith : JpegArith = {
    reader,
    dac,
    bins: FixedArray::make(JPEG_FIXED_BIN + 1, 0),
    prediction: FixedArray::make(16, 0),
    context: FixedArray::make(16, 0),
    interval: 0,
    code: 0,
    bits: 0,
  }
  arith.init()
  arith
}

///|
fn JpegArith::restart(self : JpegArith, rst : Int32) -> Unit raise DngError {
  guard self.reader.marker() == 0xd0 + rst else {
    raise Invalid("missing or out-of-sequence JPEG arithmetic restart")
  }
  self.bins.fill(0)
  self.prediction.fill(0)
  self.context.fill(0)
  self.init()
}

///|
fn JpegArith::finish(self : JpegArith) -> Unit raise DngError {
  let r = self.reader
  guard r.pos + 1 < r.data.length() &&
    r.data[r.pos] == 0xff &&
    r.data[r.pos + 1] != 0 else {
    raise Invalid("expected marker after JPEG arithmetic scan")
  }
}

///|
// T.81 D.2.4–D.2.7. The upper 16 bits of code locate the subinterval,
// with self.bits low bits in reserve. Exchange assigns the smaller
// subinterval to the LPS. Estimates change only on renormalization.
fn JpegArith::bit(self : JpegArith, bin : Int32) -> Int32 raise DngError {
  let state = self.bins[bin]
  let mps = state & 1
  let index = state >> 1
  let qe = jpeg_qe[index]
  let lower = self.interval - qe
  let split = lower << self.bits
  let upper = self.code >= split
  if upper {
    self.code -= split
    self.interval = qe
  } else {
    self.interval = lower
    if lower >= 0x8000 {
      return mps
    }
  }
  let lps = upper != (lower < qe)
  if bin != JPEG_FIXED_BIN {
    if lps {
      let next = jpeg_next_lps[index]
      let sense = if next < 0 { 1 - mps } else { mps }
      self.bins[bin] = (next.abs() << 1) | sense
    } else {
      self.bins[bin] = (jpeg_next_mps[index] << 1) | mps
    }
  }
  while self.interval < 0x8000 {
    if self.bits == 0 {
      self.code = (self.code << 8) | self.reader.arithmetic_byte()
      self.bits = 8
    }
    self.bits -= 1
    self.interval = self.interval << 1
  }
  if lps {
    1 - mps
  } else {
    mps
  }
}

///|
// F.2.4.3. The magnitude tree encodes abs(V) - 1. Beyond the first
// two decisions X2..X15 select a category, then its single M bin
// supplies all low-order bits from most to least significant.
fn JpegArith::magnitude(
  self : JpegArith,
  first : Int32,
  x1 : Int32,
  x2 : Int32,
) -> Int32 raise DngError {
  if self.bit(first) == 0 {
    return 1
  }
  if self.bit(x1) == 0 {
    return 2
  }
  let mut bin = x2
  let mut value = 2
  while self.bit(bin) != 0 {
    guard value < 0x4000 else {
      raise Invalid("JPEG arithmetic magnitude overflow")
    }
    value = value << 1
    bin += 1
  }
  for mask = value >> 1; mask > 0; mask = mask >> 1 {
    if self.bit(bin + 14) != 0 {
      value = value | mask
    }
  }
  value + 1
}

///|
fn JpegArith::classify(
  self : JpegArith,
  dc : Int32,
  value : Int32,
  sign : Int32,
) -> Int32 {
  let bounds = self.dac.dc[dc]
  if value <= 1 << (bounds & 15) >> 1 {
    0
  } else if value <= 1 << (bounds >> 4) {
    1 + sign
  } else {
    3 + sign
  }
}

///|
// F.1.4.4.1. The probability bins belong to the table. The previous
// difference class and predictor belong to each individual component.
fn JpegArith::difference(
  self : JpegArith,
  component : Int32,
  dc : Int32,
) -> Int32 raise DngError {
  let base = 49 * dc
  let s = base + self.context[component]
  if self.bit(s) == 0 {
    self.context[component] = 0
    return 0
  }
  let sign = self.bit(s + 1)
  let value = self.magnitude(s + 2 + sign, base + 20, base + 21)
  self.context[component] = 4 * self.classify(dc, value, sign)
  if sign == 0 {
    value
  } else {
    -value
  }
}

///|
// F.2.4 and G.1.3. The scan header and component/table selectors are
// validated by the caller. The same tree applies to a full sequential
// block and to first scans of individual progressive bands.
fn JpegArith::block(
  self : JpegArith,
  component : Int32,
  dc : Int32,
  ac : Int32,
  ss : Int32,
  se : Int32,
  ah : Int32,
  al : Int32,
  coeff : DctCoefficients,
  at : Int32,
  differential~ : Bool = false,
) -> Unit raise DngError {
  // J.2.3.1: differential frames have an extra bit and no DC prediction.
  let limit = (if differential { 8 } else { 4 }) << self.reader.precision
  if ss == 0 {
    let value = if ah == 0 {
      let diff = self.difference(component, dc)
      let dc_value = if differential {
        diff
      } else {
        self.prediction[component] + diff
      }
      self.prediction[component] = dc_value
      dc_value << al
    } else {
      coeff[at] | (self.bit(JPEG_FIXED_BIN) << al)
    }
    guard jpeg_dc_in_range(value, limit, al) else {
      raise Invalid("JPEG arithmetic DC exceeds coefficient precision")
    }
    coeff[at] = value
    if se == 0 {
      return
    }
  }
  let base = 4 * 49 + ac * 245
  let mut k = ss.max(1)
  let mut last = k - 1
  if ah != 0 {
    // G.1.3.3: EOB is implicit through the last previously nonzero
    // coefficient, including any intervening runs of zeros.
    last = se
    while last >= k && coeff[at + last] == 0 {
      last -= 1
    }
  } else if ss == 0 {
    // Sequential callers may reuse a single block for the whole scan.
    for i in 1..<=se {
      coeff[at + i] = 0
    }
  }
  while k <= se {
    let mut s = base + 3 * (k - 1)
    if k > last && self.bit(s) != 0 {
      break
    }
    while coeff[at + k] == 0 && self.bit(s + 1) == 0 {
      k += 1
      s += 3
      guard k <= se else { raise Invalid("JPEG arithmetic zero run past band") }
    }
    let old = coeff[at + k]
    let value = if old != 0 {
      let delta = self.bit(s + 2) << al
      if old < 0 {
        old - delta
      } else {
        old + delta
      }
    } else {
      let sign = self.bit(JPEG_FIXED_BIN)
      let size = if ah == 0 {
        let x2 = if k <= self.dac.ac[ac] { 189 } else { 217 }
        self.magnitude(s + 2, s + 2, base + x2)
      } else {
        1
      }
      (if sign == 0 { size } else { -size }) << al
    }
    guard value >= -limit && value < limit else {
      raise Invalid("JPEG arithmetic AC exceeds coefficient precision")
    }
    coeff[at + k] = value
    k += 1
  }
}
