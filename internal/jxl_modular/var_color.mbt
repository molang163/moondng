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
    _ =>
      [
        11.0315666198730469, -9.8669443130493164, -0.1646229922771454, -3.2541472911834717,
        4.4187703132629395, -0.1646229922771454, -3.6588513851165771, 2.7129230499267578,
        1.9459282159805298,
      ]
  }
}

///|
fn Appearance::rows(self : Appearance) -> FixedArray[Double] raise DecodeError {
  if self.channels == 1 {
    // Project the inverse absorbance onto linear Rec. 709 luminance.
    // Use the same binary32 weights for both default and custom matrices.
    let m = match self.opsin {
      Some(t) => t.inverse
      None => inverse_rows(1, false)
    }
    return FixedArray::makei(3, j => {
      0.2126F.to_double() * m[j] +
      0.7152F.to_double() * m[3 + j] +
      0.0722F.to_double() * m[6 + j]
    })
  }
  let pr = self.primaries
  guard self.opsin is Some(opsin) else {
    return match self.custom {
      Some(g) => g.rows(Basis(inverse_rows(1, false)))
      None => inverse_rows(pr, self.floating)
    }
  }
  // Replace only the inverse absorbance matrix. Keep the transform
  // from linear sRGB to the requested colour space.
  let m = opsin.inverse
  if self.custom is Some(g) {
    return g.rows(Basis(m))
  }
  if pr == 1 {
    return m.copy()
  }
  let convert = Basis(inverse_rows(pr, self.floating)).times(
    Basis(inverse_rows(1, false)).inverse(),
  )
  convert.times(Basis(m)).0
}

///|
priv struct Absorbance {
  offset : Float
  bias : Double
}

///|
let default_absorbance : Absorbance = {
  offset: 0.15595420054924858F,
  bias: -0.0037930732552754493,
}

///|
fn Absorbance::new(bias : Double) -> Absorbance {
  let root = Float::from_double(@math.pow(bias.abs(), 1.0 / 3.0))
  { offset: if bias > 0 { -root } else { root }, bias, }
}

///|
#inline
fn Absorbance::uncompress(self : Absorbance, x : Float) -> Double {
  let t = self.offset + x
  let v = Float::from_double((t * t).to_double() * t.to_double() + self.bias)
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
  let matrix = encoding.rows()
  let (long, medium, short) = match encoding.opsin {
    None => (default_absorbance, default_absorbance, default_absorbance)
    Some(t) =>
      (
        Absorbance::new(t.bias[0]),
        Absorbance::new(t.bias[1]),
        Absorbance::new(t.bias[2]),
      )
  }
  let precise = encoding.depth == 16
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
    if long.bias != medium.bias || long.bias != short.bias {
      // X = 0 and B = Y before restoring the three offsets.
      for i in 0..<width {
        let t = y[i]
        y[i] = mix_light(
          long.uncompress(t),
          medium.uncompress(t),
          short.uncompress(t),
          yl,
          ym,
          ys,
        )
      }
      return false
    }
    for i in 0..<width {
      let v = long.uncompress(y[i])
      y[i] = mix_light(v, v, v, yl, ym, ys)
    }
    return false
  }
  // An encoded gray frame can still carry non-neutral X and B samples.
  if encoding.channels == 1 {
    for i in 0..<width {
      let l = long.uncompress(y[i] + x[i])
      let m = medium.uncompress(y[i] - x[i])
      let s = short.uncompress(b[i])
      y[i] = mix_light(l, m, s, yl, ym, ys)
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
    // Use the same bias subtraction and matrix rounding as the planar
    // path below. A separate rounding of the cube can move a dark
    // sample across a half-code boundary before exposure adjustment.
    for i in 0..<width {
      let l = long.uncompress(y[i] + x[i])
      let m = medium.uncompress(y[i] - x[i])
      let s = short.uncompress(b[i])
      let r = sample_u16(mix_light(l, m, s, yl, ym, ys))
      let g = sample_u16(mix_light(l, m, s, gl, gm, gs))
      let v = sample_u16(mix_light(l, m, s, bl, bm, bs))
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
      let l = long.uncompress(y[i] + x[i])
      let m = medium.uncompress(y[i] - x[i])
      let s = short.uncompress(b[i])
      y[i] = mix_light(l, m, s, yl, ym, ys)
      x[i] = mix_light(l, m, s, gl, gm, gs)
      b[i] = mix_light(l, m, s, bl, bm, bs)
    }
    return false
  }
  for i in 0..<width {
    let l = long.uncompress(y[i] + x[i])
    let m = medium.uncompress(y[i] - x[i])
    let s = short.uncompress(b[i])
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
fn Blend::source(
  self : Blend,
  refs : FixedArray[Reference?],
) -> Reference? raise DecodeError {
  if self.slot < 0 {
    return None
  }
  let source = refs[self.slot]
  guard !(source is Some(prev) && prev.raw) else {
    raise Unsupported("raw blending source")
  }
  source
}

///|
fn Blend::unit(self : Blend, v : Float) -> Float {
  if self.clamp {
    v.clamp(min=0.0F, max=1.0F)
  } else {
    v
  }
}

///|
// Table F.8. An unset slot denotes transparent black. Avoid dividing
// by zero where both layers are transparent.
fn Blend::over(
  self : Blend,
  old : Float,
  value : Float,
  background : Float,
  foreground : Float,
  associated : Bool,
) -> Float {
  match self.mode {
    0 => value
    1 => old + value
    2 => {
      let a = self.unit(foreground)
      if associated {
        return value + old * (1.0F - a)
      }
      let weight = background * (1.0F - a)
      if a + weight == 0.0F {
        0.0F
      } else {
        (value * a + old * weight) / (a + weight)
      }
    }
    3 => old + self.unit(foreground) * value
    _ => old * self.unit(value)
  }
}

///|
// Blend only the intersection with the canvas, in encoded colour space.
// A separate source slot can be selected for the alpha plane.
fn Placement::compose(
  r : Placement,
  w : Int32,
  h : Int32,
  enc : Appearance,
  pixels : Planes,
  alpha : FixedArray[Float],
  refs : FixedArray[Reference?],
  transfer : Int32,
) -> (Planes, FixedArray[Float]) raise DecodeError {
  let source = r.colour.source(refs)
  let fill = r.x == 0 && r.y == 0 && r.w == w && r.h == h
  let result = if fill { pixels } else { Planes::new(w, h) }
  let associated = !alpha.is_empty() && enc.extra[0].associated
  let mask : FixedArray[Float] = if alpha.is_empty() || fill {
    alpha
  } else {
    FixedArray::make(w * h, 0.0F)
  }
  let n = if alpha.is_empty() { enc.channels } else { enc.channels + 1 }
  for c in 0..<n {
    let is_mask = c == enc.channels
    let previous = if is_mask { r.mask.source(refs) } else { source }
    let dst = if is_mask { mask } else { result.data[c] }
    let src = if is_mask { alpha } else { pixels.data[c] }
    let prior = match previous {
      Some(prev) => if is_mask { prev.alpha } else { prev.pixels.data[c] }
      None => []
    }
    if !fill && !prior.is_empty() {
      prior.blit_to(dst, len=w * h)
    }
    for y in r.y.max(0)..<(r.y + r.h).min(h) {
      let row = (y - r.y) * r.w
      for x in r.x.max(0)..<(r.x + r.w).min(w) {
        let i = y * w + x
        let j = row + x - r.x
        let sample = src[j]
        let old = if prior.is_empty() { 0.0F } else { prior[i] }
        if is_mask {
          dst[i] = match r.mask.mode {
            2 => old + r.mask.unit(sample) * (1.0F - old)
            3 => old
            _ => r.mask.over(old, sample, 0.0F, 0.0F, false)
          }
        } else {
          let value = if transfer == 13 { srgb_encode(sample) } else { sample }
          let back = if source is Some(prev) && !prev.alpha.is_empty() {
            prev.alpha[i]
          } else {
            0.0F
          }
          let front = if alpha.is_empty() { 0.0F } else { alpha[j] }
          dst[i] = r.colour.over(old, value, back, front, associated)
        }
      }
    }
  }
  (result, mask)
}

///|
/// Render the final stored canvas, including Modular and VarDCT layers.
/// A caller lending three independent work planes must consume the
/// result before offering them again.
/// Unsupported signals that the caller must use the general renderer.
pub fn[T : Output] decode_vardct(
  input : BytesView,
  linear16 : T?,
  reuse? : FixedArray[FixedArray[Float]],
) -> Render raise DecodeError {
  let (reader, w, h, enc, icc) = var_canvas(input)
  let pyramid : FixedArray[Planes?] = FixedArray::make(4, None)
  let refs : FixedArray[Reference?] = FixedArray::make(4, None)
  let mut visible = 0
  let mut hidden = 0
  for count = 1; ; count = count + 1 {
    guard count <= 4096 && w * h <= MAX_SAMPLES / 3 / count else {
      raise Unsupported("layer count")
    }
    let f = reader.layer(w, h, enc, icc, pyramid~)
    if f.visible {
      visible += 1
      hidden = 0
    } else {
      hidden += 1
    }
    let seed = (visible.to_uint64() << 32) + hidden.to_uint64()
    let region = f.region
    let defer_srgb = f.last &&
      f.source < 0 &&
      region.x == 0 &&
      region.y == 0 &&
      region.w == w &&
      region.h == h
    let destination = if defer_srgb { linear16 } else { None }
    // A live reference must never alias a later frame. With no chroma
    // subsampling, every transform overwrites all its padded output.
    let work = if defer_srgb && f.sampling == 0 { reuse } else { None }
    let (p, packed, alpha) = f.pixels(
      destination,
      region.w,
      region.h,
      work,
      refs,
      seed,
    )
    if f.level != 0 {
      if p.gray() {
        p.add_chroma()
      }
      pyramid[f.level - 1] = Some(p)
      continue
    }
    if f.raw_reference {
      refs[f.save] = Some({ pixels: p, alpha, raw: true, })
      continue
    }
    let transfer = if enc.xyb { p.encode(enc) } else { 8 }
    let (p, alpha) = if defer_srgb {
      (p, alpha)
    } else {
      region.compose(w, h, enc, p, alpha, refs, transfer)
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
    if f.save >= 0 {
      refs[f.save] = Some({ pixels: p, alpha, raw: false, })
    }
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
  refs : FixedArray[Reference?],
  seed : UInt64,
) -> (Planes, Bool, FixedArray[Float]) raise DecodeError {
  let enc = f.profile
  guard !enc.xyb ||
    enc.transfer is (1 | 8 | 13 | 16 | 17 | 18) ||
    (enc.transfer < 0 && enc.transfer >= -10000000) else {
    raise Unsupported("transfer function")
  }
  let patches = if f.patches { f.read_patches(refs) } else { [] }
  let splines = if f.splines { f.read_splines() } else { [] }
  let (samples, extras, grain, base_x, base_b) = if f.modular_side > 0 {
    let grain = f.read_grain()
    let (p, extra) = f.modular_samples(reuse)
    (p, extra, grain, 0.0F, 1.0F)
  } else {
    let image = VImage::open(f)
    (
      image.reconstruct(reuse),
      image.extra,
      image.grain,
      image.quant.base_x,
      image.quant.base_b,
    )
  }
  for patch in patches {
    patch.apply(samples)
  }
  if !splines.is_empty() {
    samples.draw_splines(splines, base_x, base_b)
  }
  let p = if f.scale == 1 {
    samples
  } else {
    samples.enlarge(w, h, f.scale, custom=f.profile.kernels)
  }
  if f.grain {
    p.add_grain(grain, base_x, base_b, seed)
  }
  if f.level != 0 || f.raw_reference {
    return (p, false, [])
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
  if extras is Some(extra) {
    for index, ink in enc.extra {
      if ink.rgb.is_empty() {
        continue
      }
      guard enc.channels == 3 else { raise Unsupported("gray spot channel") }
      let raw = extra.spots[index]
      let scaled = if f.extra_scale > 1 {
        f.restore_extra(raw, ink)
      } else {
        []
      }
      let max_value = Float::from_int((1 << ink.depth) - 1)
      for i in 0..<(w * h) {
        let t = ink.rgb[3] *
          (if scaled.is_empty() {
            Float::from_int(raw[i]) / max_value
          } else {
            scaled[i]
          })
        for c in 0..<3 {
          p.data[c][i] = t * ink.rgb[c] + (1.0F - t) * p.data[c][i]
        }
      }
    }
  }
  let alpha = if f.keep_alpha() && extras is Some(extra) {
    f.restore_extra(extra.spots[0], enc.extra[0])
  } else {
    []
  }
  (p, packed, alpha)
}

///|
fn var_truncate_code(v : Double) -> Int32 = "%f64_to_i32"

///|
// Match libjxl's binary32 scaling and ties-to-even rounding for 16-bit
// output. Adding 2^23 puts every scaled value in [2^23, 2^24), where
// consecutive Floats differ by one. The low bits then hold the rounded code.
#inline
pub fn sample_u16(v : Float) -> Int32 {
  if v.reinterpret_as_uint() < 0x3f800000U {
    let scaled = v * 65535.0F
    (scaled + 8388608.0F).reinterpret_as_int() - 0x4b000000
  } else {
    var_clipped_code(v, 65535.0)
  }
}

///|
// The general and sRGB transfer paths round half up at double precision.
// Unsigned binary32 bits below 1.0 select [0, 1) in one comparison.
// Both helpers return -1 on non-finite input for a combined RGB check.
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
