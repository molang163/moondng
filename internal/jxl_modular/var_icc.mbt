// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// The integer has a short selector and a base-256 continuation. For
// these fields, a larger value always leaves the supported subset.
fn Reader::small_size(self : Reader) -> Int32 raise DecodeError {
  match self.take(2) {
    0 => 0
    1 => 1 + self.take(4)
    2 => 17 + self.take(8)
    _ => {
      let mut value = self.take(12)
      for shift = 12; self.flag(); shift = shift + 8 {
        guard shift <= 20 else { raise Unsupported("large integer") }
        value = value | (self.take(8) << shift)
      }
      value
    }
  }
}

///|
// Annex E.4, entropy coding. Text bytes are classified together;
// binary data at a small distance from zero or 255 has its own bins.
fn icc_class(b : Int32, recent~ : Bool) -> Int32 {
  if (b >= 65 && b <= 90) || (b >= 97 && b <= 122) {
    return 0
  }
  if (b >= 48 && b <= 57) || b == 46 || b == 44 {
    return 1
  }
  if !recent {
    return if b < 16 { 2 } else if b > 240 { 3 } else { 4 }
  }
  if b < 2 {
    b + 2
  } else if b < 16 {
    4
  } else if b == 255 {
    6
  } else if b > 240 {
    5
  } else {
    7
  }
}

///|
priv struct IccInput {
  buf : FixedArray[Byte]
  mut pos : Int32
  end : Int32
}

///|
fn IccInput::get(self : IccInput) -> Int32 raise DecodeError {
  guard self.pos < self.end else { raise Invalid("short ICC stream") }
  let b = self.buf[self.pos]
  self.pos += 1
  b.to_int()
}

///|
fn IccInput::number(self : IccInput) -> Int32 raise DecodeError {
  let mut value = 0
  for shift = 0; shift < 28; shift = shift + 7 {
    let b = self.get()
    value = value | ((b & 127) << shift)
    if b < 128 {
      return value
    }
  }
  raise Unsupported("large ICC field")
}

///|
priv struct IccRaster {
  bytes : FixedArray[Byte]
  mut pos : Int32
  instructions : IccInput
  literals : IccInput
}

///|
fn IccRaster::word(self : IccRaster, v : Int32) -> Unit raise DecodeError {
  guard self.pos + 4 <= self.bytes.length() else {
    raise Invalid("ICC word count")
  }
  for k in 0..<4 {
    self.bytes[self.pos + k] = (v >> (24 - 8 * k)).to_byte()
  }
  self.pos += 4
}

///|
fn icc_name(s : Bytes) -> Int32 {
  (s[0].to_int() << 24) |
  (s[1].to_int() << 16) |
  (s[2].to_int() << 8) |
  s[3].to_int()
}

///|
let icc_fields : FixedArray[Bytes] = [
  b"cprt", b"wtpt", b"bkpt", b"rXYZ", b"gXYZ", b"bXYZ", b"kXYZ", b"rTRC", b"gTRC",
  b"bTRC", b"kTRC", b"chad", b"desc", b"chrm", b"dmnd", b"dmdd", b"lumi",
]

///|
let icc_kinds : FixedArray[Bytes] = [
  b"XYZ ", b"desc", b"text", b"mluc", b"para", b"curv", b"sf32", b"gbd ",
]

///|
// Predict the 128-byte header, including the platform and the
// big-endian D50 reference white of an ordinary monitor profile.
fn IccRaster::header(self : IccRaster) -> Unit raise DecodeError {
  let p = self.bytes
  let n = p.length()
  for i in 0..<n.min(128) {
    let v = match i {
      0 | 1 | 2 | 3 => n >> (24 - i * 8)
      8 => 4
      36 | 37 | 38 | 39 => b"acsp"[i - 36].to_int()
      41 | 42 | 43 =>
        match p[40] {
          b'A' => b"APPL"[i - 40].to_int()
          b'M' => b"MSFT"[i - 40].to_int()
          b'S' if i > 41 && p[41] == b'G' => b"SGI "[i - 40].to_int()
          b'S' if i > 41 && p[41] == b'U' => b"SUNW"[i - 40].to_int()
          _ => 0
        }
      70 => 246
      71 => 214
      73 => 1
      78 => 211
      79 => 45
      80 | 81 | 82 | 83 => p[i - 76].to_int()
      _ if i >= 12 && i < 24 => b"mntrRGB XYZ "[i - 12].to_int()
      _ => 0
    }
    p[i] = (self.literals.get() + v).to_byte()
  }
  self.pos = n.min(128)
}

///|
fn IccRaster::directory(self : IccRaster) -> Unit raise DecodeError {
  let cmd = self.instructions
  let n = cmd.number() - 1
  if n < 0 {
    return
  }
  self.word(n)
  let mut offset = 128 + 12 * n
  let mut size = 0
  while cmd.pos < cmd.end {
    let flags = cmd.get()
    let code = flags & 63
    let tag = match code {
      0 => return
      1 => {
        let mut name = 0
        for _ in 0..<4 {
          name = (name << 8) | self.literals.get()
        }
        name
      }
      2 => icc_name(b"rTRC")
      3 => icc_name(b"rXYZ")
      _ if code <= 20 => icc_name(icc_fields[code - 4])
      _ => raise Invalid("ICC tag identifier")
    }
    offset = if (flags & 64) != 0 { cmd.number() } else { offset + size }
    if (flags & 128) != 0 {
      size = cmd.number()
    } else if tag == icc_name(b"wtpt") ||
      tag == icc_name(b"bkpt") ||
      tag == icc_name(b"lumi") ||
      tag == icc_name(b"rXYZ") ||
      tag == icc_name(b"bXYZ") ||
      tag == icc_name(b"gXYZ") ||
      tag == icc_name(b"kXYZ") {
      size = 20
    }
    let n = if code is (2 | 3) { 3 } else { 1 }
    for i in 0..<n {
      let prefix = if i == 1 { 103 } else { 98 }
      self.word(if i == 0 { tag } else { (prefix << 24) | (tag & 0xffffff) })
      self.word(if code == 3 { offset + size * i } else { offset })
      self.word(size)
    }
  }
}

///|
fn IccRaster::previous(
  self : IccRaster,
  distance : Int32,
  width : Int32,
) -> Int32 {
  let mut word = 0
  for j in 0..<width {
    word = (word << 8) | self.bytes[self.pos - distance + j].to_int()
  }
  word
}

///|
// A command can transpose a sequence of byte planes, then add a
// polynomial prediction to each multi-byte sample. Only a prefix of
// the last sample may be present. Residuals are byte-wise, with no carry.
fn IccRaster::run(
  self : IccRaster,
  n : Int32,
  width : Int32,
  stride : Int32,
  order : Int32,
) -> Unit raise DecodeError {
  let data = self.literals
  guard n > 0 && n <= data.end - data.pos && n <= self.bytes.length() - self.pos else {
    raise Invalid("ICC run length")
  }
  let mut k = 0
  while k * width < n {
    let prediction = if order < 0 {
      0
    } else {
      let last = self.previous(stride, width)
      if order == 0 {
        last
      } else {
        let delta = last - self.previous(2 * stride, width)
        if order == 1 {
          last + delta
        } else {
          3 * delta + self.previous(3 * stride, width)
        }
      }
    }
    let mut i = k + data.pos
    for j in 0..<width.min(n - k * width) {
      let v = (prediction >> (8 * (width - 1 - j))) + data.buf[i].to_int()
      self.bytes[self.pos] = v.to_byte()
      self.pos += 1
      i += n / width + (if j < n % width { 1 } else { 0 })
    }
    k += 1
  }
  data.pos += n
}

///|
fn IccRaster::content(self : IccRaster) -> Unit raise DecodeError {
  let cmd = self.instructions
  while cmd.pos < cmd.end {
    match cmd.get() {
      1 => self.run(cmd.number(), 1, 0, -1)
      2 => self.run(cmd.number(), 2, 0, -1)
      3 => self.run(cmd.number(), 4, 0, -1)
      4 => {
        let flags = cmd.get()
        let width = 1 + (flags & 3)
        let order = (flags >> 2) & 3
        let stride = if (flags & 16) == 0 { width } else { cmd.number() }
        guard width != 3 &&
          order < 3 &&
          stride >= width &&
          stride <= self.pos / 4 else {
          raise Invalid("ICC predictor")
        }
        self.run(cmd.number(), width, stride, order)
      }
      10 => {
        self.word(icc_name(b"XYZ "))
        self.word(0)
        self.run(12, 1, 0, -1)
      }
      v if v >= 16 && v < 24 => {
        self.word(icc_name(icc_kinds[v - 16]))
        self.word(0)
      }
      _ => raise Invalid("ICC command")
    }
  }
}

///|
fn Reader::icc(self : Reader) -> Bytes raise DecodeError {
  let len = self.small_size()
  guard len <= 4194304 else { raise Unsupported("ICC stream length") }
  let code = self.entropy(41, 0).start(self, size=len)
  let buf = FixedArray::make(len, b'\x00')
  for i in 0..<len {
    let ctx = if i <= 128 {
      0
    } else {
      1 +
      icc_class(buf[i - 1].to_int(), recent=true) +
      8 * icc_class(buf[i - 2].to_int(), recent=false)
    }
    let v = code.read(ctx)
    guard v < 256 else { raise Invalid("ICC byte") }
    buf[i] = v.to_byte()
  }
  code.finish()
  let literals : IccInput = { buf, pos: 0, end: len, }
  let size = literals.number()
  let n = literals.number()
  guard size <= 4194304 else { raise Unsupported("ICC size") }
  guard n <= len - literals.pos else { raise Invalid("ICC command length") }
  let instructions : IccInput = {
    buf,
    pos: literals.pos,
    end: literals.pos + n,
  }
  literals.pos += n
  let icc : IccRaster = {
    bytes: FixedArray::make(size, b'\x00'),
    pos: 0,
    literals,
    instructions,
  }
  icc.header()
  if size > 128 && n > 0 {
    icc.directory()
    icc.content()
  }
  guard icc.pos == size &&
    literals.pos == len &&
    instructions.pos == instructions.end else {
    raise Invalid("incomplete ICC profile")
  }
  Bytes::from_array(icc.bytes[:])
}
