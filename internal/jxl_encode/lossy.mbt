// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
/// A single VarDCT group of 16-bit, companded gray or RGB samples.
/// The DNG writer provides full tiles, including edge extension. Each
/// dimension is a multiple of eight in [8, 256]. Distance is in [0.1, 3].
pub fn encode_lossy(
  data : FixedArray[UInt16],
  width : Int32,
  height : Int32,
  planes : Int32,
  distance : Double,
  span~ : Double = 1.0,
  active? : (Int32, Int32, Int32, Int32),
) -> Bytes {
  let q = @quant.quantize(data, width, height, planes, distance, span~, active?)
  vardct_stream(
    width,
    height,
    planes,
    q.global_scale,
    q.quant_dc,
    q.x_qm_scale,
    q.quant,
    q.coeffs,
    b_qm_scale=q.b_qm_scale,
  )
}
