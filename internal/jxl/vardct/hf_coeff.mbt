// Port of jxl-vardct `hf_coeff.rs`.

///|
/// Parameters for decoding `HfCoeff`.
pub(all) struct HfCoeffParams {
  num_hf_presets : Int32
  hf_block_ctx : HfBlockContext
  block_info : @grid.SubGrid[BlockInfo]
  jpeg_upsampling : FixedArray[Int32]
  /// Quantized LF of the X, Y, B channels.
  lf_quant : FixedArray[@grid.SubGrid[Int32]]?
  hf_pass : HfPass
  coeff_shift : Int32
  tracker : @grid.AllocTracker?
}

///|
let coeff_freq_context : FixedArray[Int32] = [
  0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 15, 16, 16, 17, 17, 18, 18,
  19, 19, 20, 20, 21, 21, 22, 22, 23, 23, 23, 23, 24, 24, 24, 24, 25, 25, 25, 25,
  26, 26, 26, 26, 27, 27, 27, 27, 28, 28, 28, 28, 29, 29, 29, 29, 30, 30, 30, 30,
]

///|
let coeff_num_nonzero_context : FixedArray[Int32] = [
  0, 31, 62, 62, 93, 93, 93, 93, 123, 123, 123, 123, 152, 152, 152, 152, 152, 152,
  152, 152, 180, 180, 180, 180, 180, 180, 180, 180, 180, 180, 180, 180, 206, 206,
  206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206,
  206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206, 206,
]

///|
/// Single-pass scans visit each nonzero coefficient exactly once. Progressive
/// scans need a signed integer grid until all refinement bits have arrived.
pub(all) enum HfCoeffOutput {
  SinglePass(
    FixedArray[@grid.SubGrid[Float]],
    HfDequant,
    @grid.Grid[HfCorrelation],
  )
  Accumulate(FixedArray[@grid.SubGrid[Int32]])
}

///|
/// Chroma-from-luma slopes for one 64x64 cell of an HF group.
#valtype
pub(all) struct HfCorrelation(Float, Float)

///|
// A single scan visits Y before X and B in each disjoint varblock. A
// nonzero Y therefore seeds both chroma planes. Where X or B also has a
// residual, add it to its predictor with the same order and signed-zero
// behavior as the dense pass. All-zero positions stay at positive zero.
#inline
fn HfCorrelation::write(
  self : HfCorrelation,
  planes : FixedArray[@grid.SubGrid[Float]],
  c : Int32,
  x : Int32,
  y : Int32,
  value : Float,
) -> Unit {
  if c == 1 {
    planes[1].set(x, y, value)
    planes[0].set(x, y, 0.0F + self.0 * value)
    planes[2].set(x, y, 0.0F + self.1 * value)
  } else {
    let k = if c == 0 { self.0 } else { self.1 }
    planes[c].set(x, y, value + k * planes[1].get(x, y))
  }
}

///|
pub(all) struct HfDequant {
  matrices : DequantMatrixSet
  global_scale : Float
  qm_scale : FixedArray[Float]
  bias : FixedArray[Float]
  bias_numerator : Float
}

///|
pub fn HfDequant::scale(self : HfDequant, c : Int32, qf : Int32) -> Float {
  let inv = if self.matrices.fused {
    65536.0F / self.global_scale / Float::from_int(qf)
  } else {
    65536.0F / (self.global_scale * Float::from_int(qf))
  }
  inv * self.qm_scale[c]
}

///|
pub fn HfDequant::weights(
  self : HfDequant,
  c : Int32,
  ty : TransformType,
) -> FixedArray[Float] {
  if ty.need_transpose() {
    self.matrices.get_transposed(c, ty)
  } else {
    self.matrices.get(c, ty)
  }
}

///|
// libjxl's AVX2 bias correction uses a 12-bit reciprocal estimate.
// For odd n = 1, 3, ... 255 these are round(rcpss(n) * 2^(13+floor(log2(n)))).
// Powers of two affect only the exponent. Use division for larger codes,
// where the reciprocal error has little effect on the rounded coefficient.
let reciprocal_mantissas : FixedArray[Int32] = [
  8190, 5461, 6552, 4680, 7280, 5957, 5041, 4368, 7708, 6897, 6241, 5698, 5242, 4854,
  4519, 4228, 7943, 7489, 7084, 6721, 6393, 6096, 5825, 5577, 5350, 5140, 4946, 4766,
  4598, 4443, 4297, 4161, 8065, 7825, 7597, 7384, 7181, 6990, 6808, 6636, 6472, 6316,
  6168, 6026, 5890, 5761, 5637, 5519, 5405, 5296, 5191, 5090, 4993, 4900, 4810, 4723,
  4639, 4559, 4481, 4406, 4332, 4262, 4194, 4128, 8127, 8003, 7883, 7767, 7652, 7543,
  7436, 7332, 7230, 7132, 7037, 6944, 6852, 6764, 6678, 6594, 6512, 6432, 6354, 6278,
  6204, 6132, 6061, 5992, 5924, 5858, 5793, 5730, 5667, 5607, 5548, 5490, 5432, 5377,
  5322, 5269, 5216, 5165, 5115, 5065, 5017, 4969, 4923, 4877, 4832, 4788, 4744, 4702,
  4660, 4619, 4578, 4539, 4500, 4462, 4424, 4387, 4350, 4315, 4279, 4245, 4211, 4177,
  4144, 4112,
]

///|
fn adjusted_coefficient(code : Int32, numerator : Float) -> Float {
  let value = Float::from_int(code)
  let magnitude = code.abs()
  let odd = magnitude >> magnitude.ctz()
  let mantissa = reciprocal_mantissas[odd >> 1]
  let scale = 1 << (13 + 31 - magnitude.clz())
  let reciprocal = Float::from_int(mantissa) / Float::from_int(scale)
  @color.mul_add_f32(
    if code < 0 {
      numerator
    } else {
      -numerator
    },
    reciprocal,
    value,
  )
}

///|
#inline
pub fn HfDequant::coefficient(
  self : HfDequant,
  c : Int32,
  code : Int32,
  weight : Float,
  scale : Float,
) -> Float {
  let value = Float::from_int(code)
  let adjusted = if value.abs() <= 1.0 {
    value * self.bias[c]
  } else if self.matrices.fused && value.abs() < 256.0F {
    adjusted_coefficient(code, self.bias_numerator)
  } else {
    value - self.bias_numerator / value
  }
  if self.matrices.fused {
    adjusted * (weight * scale)
  } else {
    adjusted * weight * scale
  }
}

///|
/// Decode HF coefficients into the X, Y and B planes of this pass group.
pub fn write_hf_coeff(
  bitstream : @bitstream.Bitstream,
  params : HfCoeffParams,
  hf_coeff_output : HfCoeffOutput,
) -> Unit raise @bitstream.JxlError {
  let num_hf_presets = params.num_hf_presets
  let block_info = params.block_info
  let hf_pass = params.hf_pass
  let coeff_shift = params.coeff_shift
  let lf_quant = params.lf_quant
  let dist = hf_pass.clone_decoder()
  let qf_thresholds = params.hf_block_ctx.qf_thresholds
  let lf_thresholds = params.hf_block_ctx.lf_thresholds
  let block_ctx_map = params.hf_block_ctx.block_ctx_map
  let num_block_clusters = params.hf_block_ctx.num_block_clusters
  let lf_idx_mul = (lf_thresholds[0].length() + 1) *
    (lf_thresholds[1].length() + 1) *
    (lf_thresholds[2].length() + 1)
  let hf_idx_mul = qf_thresholds.length() + 1
  let upsampling_shifts = FixedArray::makei(3, idx => {
    @modular.ChannelShift::from_jpeg_upsampling(params.jpeg_upsampling, idx)
  })
  let hshifts = FixedArray::makei(3, i => upsampling_shifts[i].hshift())
  let vshifts = FixedArray::makei(3, i => upsampling_shifts[i].vshift())
  let hfp_bits = ceil_log2(num_hf_presets)
  let hfp = bitstream.read_bits(hfp_bits).reinterpret_as_int()
  if hfp >= num_hf_presets {
    raise @bitstream.ValidationFailed("selected HF preset out of bounds")
  }
  let ctx_size = 495 * num_block_clusters
  let cluster_map = FixedArray::make(ctx_size, 0)
  FixedArray::blit_to(
    dist.cluster_map(),
    cluster_map,
    len=ctx_size,
    src_offset=ctx_size * hfp,
  )
  dist.begin(bitstream)
  let width = block_info.width
  let height = block_info.height
  let non_zeros_grid_lengths = FixedArray::makei(3, c => {
    upsampling_shifts[c].shift_size((width, height)).0
  })
  let total_len = non_zeros_grid_lengths[0] +
    non_zeros_grid_lengths[1] +
    non_zeros_grid_lengths[2]
  if params.tracker is Some(tracker) {
    tracker.alloc(total_len, 4)
  }
  let non_zeros_grid_row = FixedArray::makei(3, c => {
    FixedArray::make(non_zeros_grid_lengths[c], 0)
  })
  let channel_order : FixedArray[Int32] = [1, 0, 2]
  let lf_channel_order : FixedArray[Int32] = [0, 2, 1]
  for y in 0..<height {
    for x in 0..<width {
      guard block_info.get(x, y) is Data(dct_select~, hf_mul=qf) else {
        continue
      }
      let (w8, h8) = dct_select.dct_select_size()
      let num_blocks = w8 * h8 // power of 2
      let num_blocks_log = num_blocks.ctz()
      let order_id = dct_select.order_id()
      let need_transpose = dct_select.need_transpose()
      let lf_idx = match lf_quant {
        Some(lf_quant) => {
          let mut idx = 0
          for c in lf_channel_order {
            let lf_thresholds = lf_thresholds[c]
            idx *= lf_thresholds.length() + 1
            let x = x >> hshifts[c]
            let y = y >> vshifts[c]
            let q = lf_quant[c].get(x, y)
            for threshold in lf_thresholds {
              if q > threshold {
                idx += 1
              }
            }
          }
          idx
        }
        None => 0
      }
      let hf_idx = {
        let mut idx = 0
        for threshold in qf_thresholds {
          if qf > threshold {
            idx += 1
          }
        }
        idx
      }
      for ci in 0..<3 {
        let ch_idx = ci * 13 + order_id
        let c = channel_order[ci] // y, x, b
        let hshift = hshifts[c]
        let vshift = vshifts[c]
        let sx = x >> hshift
        let sy = y >> vshift
        if hshift != 0 || vshift != 0 {
          if sx << hshift != x || sy << vshift != y {
            continue
          }
          if !(block_info.get(sx, sy) is Data(..)) {
            continue
          }
        }
        let idx = (ch_idx * hf_idx_mul + hf_idx) * lf_idx_mul + lf_idx
        let block_ctx = block_ctx_map[idx]
        let row = non_zeros_grid_row[c]
        let non_zeros_ctx = {
          let predicted = if sy == 0 {
            if sx == 0 {
              32
            } else {
              row[sx - 1]
            }
          } else if sx == 0 {
            row[sx]
          } else {
            (row[sx] + row[sx - 1] + 1) >> 1
          }
          let idx = if predicted >= 8 { 4 + predicted / 2 } else { predicted }
          block_ctx + idx * num_block_clusters
        }
        let mut non_zeros = dist
          .read_varint_with_multiplier_clustered(
            bitstream,
            cluster_map[non_zeros_ctx],
            0,
          )
          .reinterpret_as_int()
        if non_zeros < 0 || non_zeros > 63 << num_blocks_log {
          raise @bitstream.ValidationFailed("non_zeros too large")
        }
        let non_zeros_val = (non_zeros + num_blocks - 1) >> num_blocks_log
        for dx in 0..<w8 {
          row[sx + dx] = non_zeros_val
        }
        if non_zeros == 0 {
          continue
        }
        let weights : FixedArray[Float] = match hf_coeff_output {
          SinglePass(_, dequant, _) => dequant.weights(c, dct_select)
          Accumulate(_) => []
        }
        let scale = match hf_coeff_output {
          SinglePass(_, dequant, _) => dequant.scale(c, qf)
          Accumulate(_) => 0.0F
        }
        let mut is_prev_coeff_nonzero = if non_zeros <= num_blocks * 4 {
          1
        } else {
          0
        }
        let order = hf_pass.order(order_id, c)
        let coeff_ctx_base = block_ctx * 458 + 37 * num_block_clusters
        for oi in num_blocks..<order.length() {
          let idx = oi - num_blocks
          let coeff_ctx = (
              coeff_num_nonzero_context[(non_zeros - 1) >> num_blocks_log] +
              coeff_freq_context[idx >> num_blocks_log]
            ) *
            2 +
            is_prev_coeff_nonzero
          if coeff_ctx >= 458 {
            raise @bitstream.ValidationFailed(
              "too many zeros in varblock HF coefficient",
            )
          }
          let cluster = cluster_map[coeff_ctx_base + coeff_ctx]
          let ucoeff = dist.read_varint_with_multiplier_clustered(
            bitstream, cluster, 0,
          )
          if ucoeff == 0 {
            is_prev_coeff_nonzero = 0
            continue
          }
          let coeff = @bitstream.unpack_signed(ucoeff) << coeff_shift
          let coeff_coord = order[oi]
          let mut dx = coeff_coord & 0xffff
          let mut dy = coeff_coord >> 16
          if need_transpose {
            let t = dx
            dx = dy
            dy = t
          }
          let x = sx * 8 + dx
          let y = sy * 8 + dy
          match hf_coeff_output {
            SinglePass(planes, dequant, corr) => {
              let weight = weights[dy * (w8 * 8) + dx]
              let value = dequant.coefficient(c, coeff, weight, scale)
              corr.get(x >> 6, y >> 6).write(planes, c, x, y, value)
            }
            Accumulate(planes) => {
              let grid = planes[c]
              grid.set(x, y, grid.get(x, y) + coeff)
            }
          }
          is_prev_coeff_nonzero = 1
          non_zeros -= 1
          if non_zeros == 0 {
            break
          }
        }
      }
    }
  }
  dist.finalize()
  if params.tracker is Some(tracker) {
    tracker.free(total_len, 4)
  }
}
