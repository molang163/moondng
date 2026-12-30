// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// The rows take the cubes of (Y+X), (Y-X), B after restoring their
// common offset. They combine the inverse absorbance and the D65 RGB
// change of basis. See README for the two ICC rounding calibrations.
fn inverse_rows(primaries : Int32, floating : Bool) -> FixedArray[Double] {
  match primaries {
    9 if floating =>
      [
        5.691063072014, -4.617867186274, -0.073196183080, -2.271496358046, 3.412153331831,
        -0.140656818453, -3.382525120088, 2.656917580583, 1.725607535867,
      ]
    9 =>
      [
        5.6910629186906627, -4.6178674613233275, -0.0731961801062156, -2.2714962961848721,
        3.4121532447491427, -0.1406568145516414, -3.3825252049734309, 2.6569175718615718,
        1.7256075141006175,
      ]
    11 =>
      [
        8.4950399321907160, -7.3304366988760705, -0.1646041571042948, -2.7797756135146736,
        3.9444153249010792, -0.1646397412331647, -3.3786957282073282, 2.6215879943166169,
        1.7571076153965188,
      ]
    0 => [-0.2456638125486080, 1.2579210933677976, -0.0122574138656297]
    _ =>
      [
        11.0315666198730469, -9.8669443130493164, -0.1646229922771454, -3.2541472911834717,
        4.4187703132629395, -0.1646229922771454, -3.6588513851165771, 2.7129230499267578,
        1.9459282159805298,
      ]
  }
}

///|
#inline
fn uncompress(x : Float) -> Double {
  let t = 0.15595420054924858F + x
  let v = Float::from_double(
    (t * t).to_double() * t.to_double() - 0.0037930732552754493,
  )
  v.to_double()
}

///|
// Keep two fused additions in each row. A rounding error before the
// nonlinear transfer can become many integer levels close to black.
#inline
fn mix_light(
  l : Double,
  m : Double,
  s : Double,
  a : Double,
  b : Double,
  c : Double,
) -> Float {
  let t = Float::from_double(l * a)
  let v = Float::from_double(m * b + t.to_double())
  Float::from_double(s * c + v.to_double())
}

///|
fn[T : Output] Planes::to_rgb(
  self : Planes,
  encoding : Appearance,
  packed : T?,
) -> Bool raise DecodeError {
  let matrix = match encoding.custom {
    Some(g) => g.rows()
    None =>
      inverse_rows(
        if encoding.channels == 1 {
          0
        } else {
          encoding.primaries
        },
        encoding.floating,
      )
  }
  let precise = encoding.depth == 16 && encoding.channels == 3
  for j in 0..<matrix.length() {
    matrix[j] = if precise {
      (Float::from_double(matrix[j]) * (255.0F / encoding.nits)).to_double()
    } else {
      matrix[j] * (255.0 / encoding.nits.to_double())
    }
  }
  let y = self.data[0]
  let x = self.data[1]
  let b = self.data[2]
  let width = self.w * self.h
  let yl = matrix[0]
  let ym = matrix[1]
  let ys = matrix[2]
  if self.gray() {
    let gain = yl + ym + ys
    for i in 0..<width {
      y[i] = Float::from_double(uncompress(y[i]) * gain)
    }
    return false
  }
  // For a gray profile, keep the Y row of linear sRGB to XYZ.
  // An encoded gray frame can still carry non-neutral X and B samples.
  if encoding.channels == 1 {
    for i in 0..<width {
      let l = uncompress(y[i] + x[i])
      let m = uncompress(y[i] - x[i])
      let s = uncompress(b[i])
      y[i] = Float::from_double(l * yl + m * ym + s * ys)
    }
    return false
  }
  let gl = matrix[3]
  let gm = matrix[4]
  let gs = matrix[5]
  let bl = matrix[6]
  let bm = matrix[7]
  let bs = matrix[8]
  if encoding.transfer == 8 &&
    encoding.depth == 16 &&
    !encoding.floating &&
    packed is Some(out) {
    guard out.capacity() == 3 * width else {
      raise Invalid("VarDCT destination size")
    }
    let mut seen = 0
    for i in 0..<width {
      let u = y[i] + x[i] + 0.15595420054924858F
      let t = y[i] - x[i] + 0.15595420054924858F
      let w = b[i] + 0.15595420054924858F
      let l = (u * u * u - 0.0037930732552754493F).to_double()
      let m = (t * t * t - 0.0037930732552754493F).to_double()
      let s = (w * w * w - 0.0037930732552754493F).to_double()
      let r = sample_code(Float::from_double(l * yl + m * ym + s * ys), 65535.0)
      let g = sample_code(Float::from_double(l * gl + m * gm + s * gs), 65535.0)
      let v = sample_code(Float::from_double(l * bl + m * bm + s * bs), 65535.0)
      seen = seen | r | g | v
      out[3 * i] = r.to_uint16()
      out[3 * i + 1] = g.to_uint16()
      out[3 * i + 2] = v.to_uint16()
    }
    guard seen >= 0 else { raise Invalid("non-finite JPEG XL sample") }
    return true
  }
  if precise {
    for i in 0..<width {
      let l = uncompress(y[i] + x[i])
      let m = uncompress(y[i] - x[i])
      let s = uncompress(b[i])
      y[i] = mix_light(l, m, s, yl, ym, ys)
      x[i] = mix_light(l, m, s, gl, gm, gs)
      b[i] = mix_light(l, m, s, bl, bm, bs)
    }
    return false
  }
  for i in 0..<width {
    let l = uncompress(y[i] + x[i])
    let m = uncompress(y[i] - x[i])
    let s = uncompress(b[i])
    y[i] = Float::from_double(l * yl + m * ym + s * ys)
    x[i] = Float::from_double(l * gl + m * gm + s * gs)
    b[i] = Float::from_double(l * bl + m * bm + s * bs)
  }
  false
}

///|
/// Color samples in storage order. Only transfer=13 still needs an sRGB
/// transfer. If packed, use the supplied integer destination instead.
/// Each unpacked plane starts with width*height pixels and may have padding.
pub struct Render {
  width : Int32
  height : Int32
  channels : Int32
  depth : Int32
  floating : Bool
  transfer : Int32
  icc : Bytes?
  packed : Bool
  planes : FixedArray[FixedArray[Float]]
}

///|
/// Decode a full-frame VarDCT still. A caller lending three independent
/// work planes must consume the result before offering them again.
/// Unsupported signals that the caller must use the general renderer.
pub fn[T : Output] decode_vardct(
  input : BytesView,
  linear16 : T?,
  reuse? : FixedArray[FixedArray[Float]],
) -> Render raise DecodeError {
  let (reader, w, h, enc, icc) = var_canvas(input)
  let refs : FixedArray[Planes?] = FixedArray::make(4, None)
  for count = 1; ; count = count + 1 {
    guard count <= 8 && w * h <= MAX_SAMPLES / 3 / count else {
      raise Unsupported("layer count")
    }
    let f = reader.layer(w, h, enc, icc)
    guard !f.grain || (count == 1 && f.last) else {
      raise Unsupported("noise in layered frame")
    }
    let defer_srgb = f.last && f.source < 0
    let destination = if defer_srgb { linear16 } else { None }
    // A live reference must never alias a later frame. With no chroma
    // subsampling, every transform overwrites all its padded output.
    let work = if defer_srgb && f.sampling == 0 { reuse } else { None }
    let (p, packed) = f.pixels(destination, w, h, work)
    let transfer = if enc.xyb { p.encode(enc) } else { 8 }
    // Full-canvas add is defined on encoded values. A reference slot
    // not yet written contributes zero. Avoid changing older references.
    if !defer_srgb {
      for c in 0..<enc.channels {
        let channel = p.data[c]
        if transfer == 13 {
          for i in 0..<(w * h) {
            channel[i] = srgb_encode(channel[i])
          }
        }
        if f.source >= 0 && refs[f.source] is Some(prev) {
          let base = prev.data[c]
          for i in 0..<(w * h) {
            channel[i] += base[i]
          }
        }
      }
    }
    if f.last {
      return {
        width: w,
        height: h,
        channels: enc.channels,
        depth: enc.depth,
        floating: enc.floating,
        transfer: if defer_srgb {
          transfer
        } else {
          8
        },
        icc: if enc.xyb {
          f.icc
        } else {
          None
        },
        packed,
        planes: if packed {
          []
        } else {
          p.data
        },
      }
    }
    refs[f.save] = Some(p)
  }
}

///|
pub fn srgb_encode(sample : Float) -> Float raise DecodeError {
  let x = sample.to_double()
  guard x.is_finite() else { raise Invalid("non-finite sRGB sample") }
  if x.abs() <= 0.0031308 {
    return Float::from_double(x * 12.92)
  }
  let t = 1.055 * @math.pow(x.abs(), 1.0 / 2.4) - 0.055
  Float::from_double(if x < 0 { -t } else { t })
}

///|
fn[T : Output] VFrame::pixels(
  f : VFrame,
  linear16 : T?,
  w : Int32,
  h : Int32,
  reuse : FixedArray[FixedArray[Float]]?,
) -> (Planes, Bool) raise DecodeError {
  let enc = f.profile
  let image = VImage::open(f)
  guard !enc.xyb ||
    enc.transfer is (1 | 8 | 13 | 16 | 17 | 18) ||
    (enc.transfer < 0 && enc.transfer >= -10000000) else {
    raise Unsupported("transfer function")
  }
  let samples = image.reconstruct(reuse)
  let p = if f.scale == 1 { samples } else { samples.enlarge(w, h, f.scale) }
  if f.grain {
    p.add_grain(image)
  }
  let mut packed = false
  if enc.xyb {
    packed = p.to_rgb(enc, if enc.extra.is_empty() { linear16 } else { None })
  } else if f.ycbcr {
    for i in 0..<(w * h) {
      let y = p.data[0][i] + 128.0F / 255.0F
      let cb = p.data[1][i]
      let cr = p.data[2][i]
      p.data[0][i] = y + 1.402F * cr
      p.data[1][i] = y - 0.344136286F * cb - 0.714136286F * cr
      p.data[2][i] = y + 1.772F * cb
    }
  } else {
    // Without XYB the first stored color channel is the output also for gray.
    let green = p.data[0]
    p.data[0] = p.data[1]
    p.data[1] = green
  }
  // Composite spots in stream order, before the XYB output transfer.
  // Alpha, depth and selection masks occupy slots but supply no ink.
  if image.extra is Some(extra) {
    for index, ink in enc.extra {
      if ink.rgb.is_empty() {
        continue
      }
      guard enc.channels == 3 else { raise Unsupported("gray spot channel") }
      for i in 0..<(w * h) {
        let t = ink.rgb[3] *
          (
            Float::from_int(extra.spots[index][i]) /
            Float::from_int((1 << ink.depth) - 1)
          )
        for c in 0..<3 {
          p.data[c][i] = t * ink.rgb[c] + (1.0F - t) * p.data[c][i]
        }
      }
    }
  }
  (p, packed)
}

///|
fn var_truncate_code(v : Double) -> Int32 = "%f64_to_i32"

///|
// Keep double precision here. Multiplying by the scale in binary32 can
// round a value up to a half-integer before the actual code rounding.
// Unsigned binary32 bits below 1.0 select [0, 1) in one comparison.
// Return -1 for non-finite input so RGB can check all three codes together.
#inline
pub fn sample_code(v : Float, scale : Double) -> Int32 {
  if v.reinterpret_as_uint() < 0x3f800000U {
    var_truncate_code(v.to_double() * scale + 0.5)
  } else {
    var_clipped_code(v, scale)
  }
}

///|
#inline(never)
fn var_clipped_code(v : Float, scale : Double) -> Int32 {
  if !v.is_finite() {
    -1
  } else if v <= 0.0 {
    0
  } else {
    scale.to_int()
  }
}
