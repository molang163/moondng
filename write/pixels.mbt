// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Auto copies compressed strips and tiles byte for byte, except for DNG 1.0
/// SOF3 and sector-dependent JPEG padding. Both are re-encoded losslessly.
/// For new files and uncompressed inputs it uses lossless JPEG for
/// 8–16 bit images with up to four samples per pixel, strips for larger
/// plane counts, and predicted Deflate for uint32 and floating point.
/// LosslessJPEGXL is opt-in for one or three uint8–16 or float16 planes.
/// AutoLossyJPEGXL uses Auto for known lossy images. Otherwise it recompresses
/// integer Bayer or monochrome at distance 0.2 and LinearRaw RGB at 0.5
/// if the resulting DNG is smaller than Auto. Unsupported sensor layouts
/// use Auto directly and set Encoder::lossy_unavailable. For streaming conversion
/// call smaller_lossless() before publishing the result.
/// LossyJPEGXL(distance) forces re-encoding at a distance in [0.1, 3].
#derive(Eq, Debug)
pub(all) enum Compression {
  Auto
  Uncompressed
  LosslessJPEG
  LosslessJPEGXL
  AutoLossyJPEGXL
  LossyJPEGXL(Double)
  Deflate
}

///|
/// On-disk precision. All values must be exactly representable.
#derive(Eq, Debug)
pub(all) enum SampleFormat {
  Unsigned(Int32)
  Floating(Int32)
}

///|
priv struct Layout {
  width : Int32
  height : Int32
  planes : Int32
  bits : Int32
  float : Bool
  cfa_w : Int32
  cfa_h : Int32
  compression : Int32
  predictor : Int32
  tw : Int32
  th : Int32
  across : Int32
  blocks : Int32
  byte_codes : Bool
}

///|
// LibRaw 0.22.3 with the DNG SDK unpacks an 8-bit JPEG XL stage as
// adjacent pairs of bytes. Use a word for storage without rescaling the
// codes or changing the input limits, linearization table or white level.
fn Layout::storage_bits(self : Layout) -> Int32 {
  if self.compression == 52546 && self.bits == 8 {
    16
  } else {
    self.bits
  }
}

///|
fn ceil_div(n : Int32, d : Int32) -> Int32 {
  1 + (n - 1) / d
}

///|
// Balance the final row/column, then round up to a TIFF cell, as in
// Adobe's 1.7.1 writer. One tile need not extend beyond the image.
fn tile_side(total : Int32, target : Int32) -> Int32 {
  let count = ceil_div(total, target.clamp(min=1, max=32768))
  (ceil_div(ceil_div(total, count), 16) * 16).min(total)
}

///|
fn layout(
  width : Int32,
  height : Int32,
  planes : Int32,
  cfa_w : Int32,
  cfa_h : Int32,
  format : SampleFormat,
  compression : Compression,
  short_table~ : Bool = false,
) -> Layout raise @dng.DngError {
  guard width > 0 &&
    height > 0 &&
    width <= 100000 &&
    height <= 100000 &&
    planes >= 1 &&
    planes <= 16 else {
    raise @dng.InvalidOption("invalid sensor dimensions")
  }
  let (bits, float) = match format {
    Unsigned(bits) if (bits >= 8 && bits <= 16) || bits == 32 => (bits, false)
    Floating(bits) if bits is (16 | 24 | 32) => (bits, true)
    _ =>
      raise @dng.InvalidOption("expected uint8–16, uint32 or float16/24/32")
  }
  let wide = float || bits == 32
  let compression = match compression {
    Auto => if wide { 8 } else if planes <= 4 { 7 } else { 1 }
    LosslessJPEG if !wide && planes <= 4 => 7
    LosslessJPEG =>
      raise @dng.InvalidOption(
        "lossless JPEG needs 1–4 uint8–16 samples per pixel",
      )
    LosslessJPEGXL if bits <= 16 && planes is (1 | 3) => 52546
    LosslessJPEGXL =>
      raise @dng.InvalidOption(
        "lossless JPEG XL needs 1 or 3 uint8–16 or float16 samples per pixel",
      )
    AutoLossyJPEGXL | LossyJPEGXL(_) =>
      raise @dng.InvalidOption("lossy JPEG XL needs an existing DNG")
    Uncompressed => 1
    Deflate if wide => 8
    Deflate =>
      raise @dng.InvalidOption("Deflate RAW needs uint32 or floating point")
  }
  let (tw, th) = if compression == 1 {
    (width, height.min(256))
  } else if compression == 52546 {
    (tile_side(width, 256), tile_side(height, 256))
  } else {
    let budget = if compression == 7 { 128 * 1024 } else { 512 * 1024 }
    let pixels = budget / (planes * ((bits + 7) / 8))
    let w = tile_side(width, (pixels.to_double().sqrt() + 0.5).to_int())
    (w, tile_side(height, pixels / w))
  }
  let predictor = if compression != 8 {
    1
  } else {
    match cfa_w {
      2 if tw % 2 == 0 => if float { 34894 } else { 34892 }
      4 if tw % 4 == 0 => if float { 34895 } else { 34893 }
      _ => if float { 3 } else { 2 }
    }
  }
  let across = ceil_div(width, tw)
  let blocks = across * ceil_div(height, th)
  guard blocks <= 1000000 else {
    raise @dng.Unsupported("too many TIFF blocks")
  }
  {
    width,
    height,
    planes,
    bits,
    float,
    cfa_w,
    cfa_h,
    compression,
    predictor,
    tw,
    th,
    across,
    blocks,
    byte_codes: bits == 8 || short_table,
  }
}

///|
// Narrow without rounding. An exact subnormal can be reconstructed by
// shifting the implicit leading one into the destination fraction.
fn float_code(value : Float, bits : Int32) -> UInt32 raise @dng.DngError {
  guard value.is_finite() else {
    raise @dng.InvalidOption("non-finite floating sample")
  }
  let word = value.reinterpret_as_int().reinterpret_as_uint()
  if bits == 32 {
    return word
  }
  let (mantissa, bias) = if bits == 16 { (10, 15) } else { (16, 63) }
  let sign = word >> 31 << (bits - 1)
  if word << 1 == 0U {
    return sign
  }
  let exp = ((word >> 23) & 255U).reinterpret_as_int() - 127 + bias
  let shift = 23 - mantissa + (1 - exp).max(0)
  guard exp <= 2 * bias && shift <= 23 && (word & ((1U << shift) - 1U)) == 0U else {
    raise @dng.InvalidOption(
      "sample is not exactly representable as float\{bits}",
    )
  }
  let fraction = word & 0x7fffffU
  if exp <= 0 {
    sign | ((fraction | 0x800000U) >> shift)
  } else {
    sign | (exp.reinterpret_as_uint() << mantissa) | (fraction >> shift)
  }
}

///|
// TIFF packs each scanline independently, high bit first. Only whole
// 16-bit words follow the file byte order here.
fn pack_short(
  a : FixedArray[UInt16],
  n : Int32,
  pitch : Int32,
  bits : Int32,
  le : Bool,
) -> Bytes {
  let buf = @buffer.Buffer(capacity=(pitch * bits + 7) / 8 * (n / pitch))
  if bits == 16 {
    if le {
      for i in 0..<n {
        buf.write_uint16_le(a[i])
      }
    } else {
      for i in 0..<n {
        buf.write_uint16_be(a[i])
      }
    }
  } else if bits == 8 {
    for i in 0..<n {
      buf.write_byte(a[i].to_byte())
    }
  } else {
    for base = 0; base < n; base = base + pitch {
      let mut avail = 0
      let mut pending = 0
      for j in base..<(base + pitch) {
        pending = (pending << bits) | a[j].to_int()
        avail += bits
        while avail >= 8 {
          avail -= 8
          buf.write_byte((pending >> avail).to_byte())
        }
      }
      if avail > 0 {
        buf.write_byte((pending << (8 - avail)).to_byte())
      }
    }
  }
  buf.to_bytes()
}

///|
fn Layout::step(self : Layout) -> Int32 {
  self.planes *
  (match self.predictor {
    34892 | 34894 => 2
    34893 | 34895 => 4
    _ => 1
  })
}

///|
fn Layout::wide_pixels(
  self : Layout,
  a : FixedArray[UInt32],
  n : Int32,
  le : Bool,
) -> Bytes {
  let out = @buffer.Buffer(capacity=n * 4)
  let pitch = self.tw * self.planes
  let step = self.step()
  for base = 0; base < n; base = base + pitch {
    for i in base..<(base + pitch) {
      let v = if self.predictor == 1 || i - base < step {
        a[i]
      } else {
        a[i] - a[i - step]
      }
      if le {
        out.write_uint_le(v)
      } else {
        out.write_uint_be(v)
      }
    }
  }
  out.to_bytes()
}

///|
fn Layout::float_pixels(
  self : Layout,
  a : FixedArray[Float],
  n : Int32,
  le : Bool,
) -> Bytes raise @dng.DngError {
  let pitch = self.tw * self.planes
  let bytes = self.bits / 8
  let out = @buffer.Buffer(capacity=n * bytes)
  if self.predictor == 1 {
    for i in 0..<n {
      let v = float_code(a[i], self.bits)
      for j in 0..<bytes {
        let shift = if le { j } else { bytes - 1 - j }
        out.write_byte((v >> (8 * shift)).to_byte())
      }
    }
  } else {
    let row = FixedArray::make(pitch * bytes, b'\x00')
    let step = self.step()
    for base = 0; base < n; base = base + pitch {
      for x in 0..<pitch {
        let v = float_code(a[base + x], self.bits)
        for plane in 0..<bytes {
          row[x + plane * pitch] = (v >> (8 * (bytes - 1 - plane))).to_byte()
        }
      }
      // Prediction continues across byte-plane boundaries, independent of
      // the containing TIFF's byte order.
      for i in 0..<row.length() {
        let previous = if i < step { 0 } else { row[i - step].to_int() }
        out.write_byte((row[i].to_int() - previous).to_byte())
      }
    }
  }
  out.to_bytes()
}

///|
// A single row of physical tiles is kept between successive input bands.
// U16 uses a small plain array even on JS, suitable for the JPEG encoder.
priv enum Tile {
  Short(FixedArray[UInt16])
  Wide(FixedArray[UInt32])
  Real(FixedArray[Float])
}

///|
fn Layout::tile(self : Layout) -> Tile {
  let n = self.tw * self.th * self.planes
  if self.float {
    Real(FixedArray::make(n, 0.0))
  } else if self.bits == 32 {
    Wide(FixedArray::make(n, 0U))
  } else {
    Short(FixedArray::make(n, 0))
  }
}

///|
fn Tile::put(
  self : Tile,
  data : @dng.SampleData,
  src : Int32,
  dst : Int32,
  n : Int32,
  bits : Int32,
) -> Unit raise @dng.DngError {
  match (self, data) {
    (Short(a), U16(b)) => {
      let limit = 1 << bits
      for i in 0..<n {
        let v = b[src + i]
        guard v.to_int() < limit else {
          raise @dng.InvalidOption("sample exceeds BitsPerSample")
        }
        a[dst + i] = v
      }
    }
    (Wide(a), U32(b)) => b.blit_to(a, src_offset=src, dst_offset=dst, len=n)
    (Real(a), F32(b)) => b.blit_to(a, src_offset=src, dst_offset=dst, len=n)
    _ => raise @dng.InvalidOption("wrong sample type for encoder")
  }
}

///|
fn Tile::encode(
  self : Tile,
  l : Layout,
  le : Bool,
  rows : Int32,
) -> Bytes raise @dng.DngError {
  let pitch = l.tw * l.planes
  let n = pitch * rows
  if l.compression == 52546 {
    let codes = match self {
      Short(a) => a
      Real(a) => {
        let half = FixedArray::make(n, (0).to_uint16())
        for i in 0..<n {
          half[i] = float_code(a[i], 16).to_uint16()
        }
        half
      }
      Wide(_) => raise @dng.InvalidOption("JPEG XL cannot store uint32")
    }
    return @jxl_encode.encode(
      codes,
      l.tw,
      rows,
      l.planes,
      l.storage_bits(),
      bayer=l.cfa_w == 2 && l.cfa_h == 2,
      floating=l.float,
    )
  }
  let raw = match self {
    Short(a) if l.compression == 7 => {
      let (w, h, c) = @ljpeg.layout(l.tw, rows, l.planes, l.cfa_w, l.cfa_h)
      return @ljpeg.encode(a, w, h, c, l.bits)
    }
    Short(a) => pack_short(a, n, pitch, l.bits, le)
    Wide(a) => l.wide_pixels(a, n, le)
    Real(a) => l.float_pixels(a, n, le)
  }
  if l.compression == 8 {
    @zlib.compress(raw)
  } else {
    raw
  }
}
