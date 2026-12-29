// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// Restore the source encoding for DNG stage 1 and JPEG XL layer blending.
/// A display transform would tone-map HDR layers before composition.
pub struct SourceTransform {
  bias : XybBias
  matrix : FixedArray[Float]
  encoding : @image.EnumColourEncoding
  fused : Bool
  target : Double
}

///|
pub fn SourceTransform::new(
  m : @image.ImageMetadata,
  encoding : @image.EnumColourEncoding,
) -> SourceTransform {
  {
    bias: XybBias::new(m.opsin_inverse_matrix.opsin_bias),
    matrix: source_matrix(m, encoding),
    encoding,
    fused: m.use_fused_xyb(),
    target: m.tone_mapping.intensity_target.to_double(),
  }
}

///|
/// Convert three XYB planes in place. Return the number of source channels.
pub fn SourceTransform::apply(
  self : SourceTransform,
  buf : Array[FixedArray[Float]],
  count : Int32,
  blend? : (Array[FixedArray[Float]], Int32, Int32) -> Unit,
  offset~ : Int32 = 0,
) -> Int32 raise @bitstream.JxlError {
  self.to_linear(buf, count)
  let planes = if self.encoding.colour_space == Grey { 1 } else { 3 }
  if blend is Some(composite) {
    composite(buf, offset, count)
  }
  source_transfer(buf, count, self.encoding, self.target, planes)
  planes
}

///|
/// Invert XYB in the source primaries. For grey, only plane zero is
/// needed. A caller packing integer samples can fuse transfer and rounding.
pub fn SourceTransform::to_linear(
  self : SourceTransform,
  buf : Array[FixedArray[Float]],
  count : Int32,
) -> Unit {
  let { bias, matrix, encoding, fused, .. } = self
  let x = buf[0]
  let y = buf[1]
  let b = buf[2]
  let rl = matrix[0]
  let rm = matrix[1]
  let rs = matrix[2]
  if encoding.colour_space == Grey {
    for i in 0..<count {
      let MixedLms(l, m, s) = bias.mixed_lms(x[i], y[i], b[i])
      x[i] = if fused {
        mul_add_f32(rs, s, mul_add_f32(rm, m, rl * l))
      } else {
        rl * l + rm * m + rs * s
      }
    }
    return
  }
  let gl = matrix[3]
  let gm = matrix[4]
  let gs = matrix[5]
  let bl = matrix[6]
  let bm = matrix[7]
  let bs = matrix[8]
  for i in 0..<count {
    let MixedLms(l, m, s) = bias.mixed_lms(x[i], y[i], b[i])
    if fused {
      x[i] = mul_add_f32(rs, s, mul_add_f32(rm, m, rl * l))
      y[i] = mul_add_f32(gs, s, mul_add_f32(gm, m, gl * l))
      b[i] = mul_add_f32(bs, s, mul_add_f32(bm, m, bl * l))
      continue
    }
    let red = rl * l + rm * m + rs * s
    let green = gl * l + gm * m + gs * s
    let blue = bl * l + bm * m + bs * s
    x[i] = red
    y[i] = green
    b[i] = blue
  }
}

///|
// ISO/IEC 18181-1:2024, L.2.2 (inverse XYB). For mixed LMS after
// the inverse nonlinearity, the linear result in the source primaries is
//   M_XYZ_to_source * adaptation * M_sRGB_to_XYZ * M_opsin^-1 * (255 / target).
// Fold the scale into the matrix and consume the mixed LMS values directly.
// Requesting display RGB would clip intermediate wide-gamut samples and
// tone-map targets above 255.
// For monochrome, use the Y row of the RGB-to-XYZ transform.
fn source_matrix(
  m : @image.ImageMetadata,
  enc : @image.EnumColourEncoding,
) -> FixedArray[Float] {
  let oim = m.opsin_inverse_matrix
  let scale : Float = 255.0 / m.tone_mapping.intensity_target
  if m.use_fused_xyb() {
    return opsin_to_linear(enc, oim.inv_mat, scale)
  }
  let opsin = FixedArray::makei(9, i => oim.inv_mat[i / 3][i % 3] * scale)
  let mut xyz = primaries_to_xyz_mat(
    @image.Primaries::Srgb,
    @image.WhitePoint::D65,
  )
  // Undo the encoding's adaptation to D65 even for Absolute intent.
  // Rendering intent applies to a subsequent profile conversion.
  if enc.white_point != D65 {
    xyz = matmul3(adapt_mat(@image.WhitePoint::D65, enc.white_point), xyz)
  }
  if enc.colour_space == Grey {
    matmul3(FixedArray::makei(9, i => xyz[3 + i % 3]), opsin)
  } else if enc.white_point == D65 && enc.primaries == Srgb {
    opsin
  } else {
    let from_xyz = xyz_to_primaries_mat(enc.primaries, enc.white_point)
    matmul3(matmul3(from_xyz, xyz), opsin)
  }
}

///|
// Restore only the declared transfer function. Keep the standard curves
// here: display-oriented approximations can shift 16-bit sRGB codes.
// ITU-R BT.2100-3 Tables 4 and 5, Note 5i. The XYB inverse has already
// normalized display light by the source intensity target.
fn source_transfer(
  buf : Array[FixedArray[Float]],
  count : Int32,
  enc : @image.EnumColourEncoding,
  target : Double,
  planes : Int32,
) -> Unit raise @bitstream.JxlError {
  if enc.tf == Linear {
    return
  }
  if enc.tf == Pq {
    // Use the same piecewise approximation as libjxl. At 1000 nits
    // the exact ST 2084 curve can differ by seven codes near the join.
    for c in 0..<planes {
      linear_to_pq(buf[c], Float::from_double(target), len=count)
    }
    return
  }
  if enc.tf == Hlg {
    let y = primaries_to_xyz_mat(enc.primaries, enc.white_point)
    let gamma = 1.2 * @math.pow(1.111, @math.log2(target / 1000.0))
    let exponent = 1.0 / gamma - 1.0
    for i in 0..<count {
      let luma = if planes == 1 {
        buf[0][i]
      } else {
        y[3] * buf[0][i] + y[4] * buf[1][i] + y[5] * buf[2][i]
      }
      // Black has no inverse power factor. Negative reconstruction
      // residuals must not feed a fractional power either.
      let scale = if luma > 0 {
        Float::from_double(@math.pow(luma.to_double(), exponent))
      } else {
        0.0
      }
      for c in 0..<planes {
        buf[c][i] *= scale
      }
    }
    for c in 0..<planes {
      linear_to_hlg(buf[c], len=count)
    }
    return
  }
  for c in 0..<planes {
    for i in 0..<count {
      // Negative reconstruction residuals survive in floating-point DNG.
      // sRGB uses the signed curve. BT.709 keeps its linear toe.
      let x = buf[c][i].to_double()
      if x == 0.0 {
        continue
      }
      let value = match enc.tf {
        Srgb => {
          let a = x.abs()
          if a <= 0.0031308 {
            12.92 * x
          } else {
            let code = 1.055 * @math.pow(a, 1.0 / 2.4) - 0.055
            if x < 0 {
              -code
            } else {
              code
            }
          }
        }
        Bt709 =>
          if x < 0.018 {
            4.5 * x
          } else {
            1.099 * @math.pow(x, 0.45) - 0.099
          }
        // libjxl's gamma stage clips reconstruction noise before raising
        // it to a fractional power, also for DCI's fixed exponent.
        Dci | Gamma(..) if x <= 1.0e-5 => 0.0
        Dci => @math.pow(x, 1.0 / 2.6)
        Gamma(g~, inverted~) => {
          let g = g.to_double() / 1.0e7
          @math.pow(x, if inverted { g } else { 1.0 / g })
        }
        _ => raise @bitstream.NotSupported("unknown transfer function")
      }
      buf[c][i] = Float::from_double(value)
    }
  }
}
