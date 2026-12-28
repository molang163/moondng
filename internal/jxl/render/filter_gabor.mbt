// Port of jxl-render filter/gabor.rs and filter/impls/generic/gabor.rs
// (Gaborish, a 3x3 symmetric convolution). Only the generic (scalar) path is
// ported; it is what upstream runs on targets without SIMD.

///|
/// When filtering in place, alternate between two output rows. After row
/// y has been computed, no later convolution reads the original row y-1.
fn run_gabor_rows(
  input : @grid.SubGrid[Float],
  output : @grid.Grid[Float],
  w0 : Float,
  w1 : Float,
  in_place~ : Bool,
) -> Unit {
  let width = input.width
  let height = input.height
  let out = output.buf
  let inb = input.buf
  let stride = input.stride
  let base = input.offset
  // The interior row loop reads x-1..x+1 from three adjacent source
  // rows. Verify both views before entering that loop.
  let rows = if in_place { height.min(2) } else { height }
  guard width > 0 &&
    height > 0 &&
    base >= 0 &&
    stride >= width &&
    base <= inb.length() - width &&
    height - 1 <= (inb.length() - width - base) / stride &&
    rows <= out.length() / width else {
    abort("gabor: invalid buffer dimensions")
  }
  if height == 1 {
    gabor_row_edge(inb, base, None, out, 0, width, w0, w1)
  } else {
    gabor_row_edge(inb, base, Some(base + stride), out, 0, width, w0, w1)
  }
  for y in 1..<height {
    let row = base + y * stride
    let dst = (if in_place { y & 1 } else { y }) * width
    if y == height - 1 {
      gabor_row_edge(inb, row, Some(row - stride), out, dst, width, w0, w1)
    } else {
      run_gabor_row_generic(
        inb,
        row - stride,
        row,
        row + stride,
        out,
        dst,
        width,
        w0,
        w1,
      )
    }
    if in_place {
      FixedArray::unsafe_blit(inb, row - stride, out, width - dst, width)
    }
  }
  if in_place {
    let last = height - 1
    FixedArray::unsafe_blit(
      inb,
      base + last * stride,
      out,
      (last & 1) * width,
      width,
    )
  }
}

///|
/// Top/bottom edge rows (`row_a` is the adjacent row) and the single-row case
/// (`row_a` is `None`). Rows are given as offsets into `inb`.
fn gabor_row_edge(
  inb : FixedArray[Float],
  row_c : Int32,
  row_a : Int32?,
  out : FixedArray[Float],
  out_off : Int32,
  width : Int32,
  w0 : Float,
  w1 : Float,
) -> Unit {
  guard width > 0 else { abort("gabor: empty row") }
  let global_weight : Float = 1.0 / (1.0 + w0 * 4.0 + w1 * 4.0)
  match row_a {
    Some(row_a) => {
      // Bottom/top edge case
      if width == 1 {
        let u = inb[row_a]
        let c = inb[row_c]
        out[out_off] = (c * (1.0 + 3.0 * w0 + 2.0 * w1) + u * (w0 + 2.0 * w1)) *
          global_weight
        return
      }
      // 1 | 1 0
      {
        let a1 = inb[row_a]
        let a0 = inb[row_a + 1]
        let c1 = inb[row_c]
        let c0 = inb[row_c + 1]
        out[out_off] = (
            c1 * (1.0 + 2.0 * w0 + w1) + (a1 + c0) * (w0 + w1) + a0 * w1
          ) *
          global_weight
      }
      // 0 1 2
      for x in 1..<(width - 1) {
        let a0 = inb[row_a + x - 1]
        let a1 = inb[row_a + x]
        let a2 = inb[row_a + x + 1]
        let c0 = inb[row_c + x - 1]
        let c1 = inb[row_c + x]
        let c2 = inb[row_c + x + 1]
        out[out_off + x] = (
            c1 + (a1 + c0 + c1 + c2) * w0 + (a0 + a2 + c0 + c2) * w1
          ) *
          global_weight
      }
      // 0 1 | 1
      let a0 = inb[row_a + width - 2]
      let a1 = inb[row_a + width - 1]
      let c0 = inb[row_c + width - 2]
      let c1 = inb[row_c + width - 1]
      out[out_off + width - 1] = (
          c1 * (1.0 + 2.0 * w0 + w1) + (a1 + c0) * (w0 + w1) + a0 * w1
        ) *
        global_weight
    }
    None => {
      // Single row case
      if width == 1 {
        out[out_off] = inb[row_c]
        return
      }
      // Both vertical neighbours mirror this row.
      let merged_w0 : Float = 1.0 + 2.0 * w0
      let merged_w1 : Float = w0 + 2.0 * w1
      {
        let c1 = inb[row_c]
        let c0 = inb[row_c + 1]
        out[out_off] = (c1 * (merged_w0 + merged_w1) + c0 * merged_w1) *
          global_weight
      }
      for x in 1..<(width - 1) {
        let c0 = inb[row_c + x - 1]
        let c1 = inb[row_c + x]
        let c2 = inb[row_c + x + 1]
        out[out_off + x] = (c1 * merged_w0 + (c0 + c2) * merged_w1) *
          global_weight
      }
      let c0 = inb[row_c + width - 2]
      let c1 = inb[row_c + width - 1]
      out[out_off + width - 1] = (c1 * (merged_w0 + merged_w1) + c0 * merged_w1) *
        global_weight
    }
  }
}

///|
/// Inner rows: `t`, `c`, `b` are offsets of the top, centre and bottom rows.
fn run_gabor_row_generic(
  inb : FixedArray[Float],
  t : Int32,
  c : Int32,
  b : Int32,
  out : FixedArray[Float],
  out_off : Int32,
  width : Int32,
  w0 : Float,
  w1 : Float,
) -> Unit {
  if width == 0 {
    return
  }
  let global_weight : Float = 1.0 / (1.0 + w0 * 4.0 + w1 * 4.0)
  if width == 1 {
    let tv = inb[t]
    let cv = inb[c]
    let bv = inb[b]
    let sum_side = tv + 2.0 * cv + bv
    let sum_diag : Float = 2.0 * (tv + bv)
    let unweighted_sum = cv + sum_side * w0 + sum_diag * w1
    out[out_off] = unweighted_sum * global_weight
    return
  }
  // t1 t1 t0
  // c1 c1 c0
  // b1 b1 b0
  {
    let t1 = inb[t]
    let c1 = inb[c]
    let b1 = inb[b]
    let t0 = inb[t + 1]
    let c0 = inb[c + 1]
    let b0 = inb[b + 1]
    let sum_side = t1 + c0 + c1 + b1
    let sum_diag = t0 + t1 + b0 + b1
    let unweighted_sum = c1 + sum_side * w0 + sum_diag * w1
    out[out_off] = unweighted_sum * global_weight
  }
  // Each batch reads six adjacent samples from each row. For buffers of
  // at most 2^30 elements the mask is an identity, and tells the native
  // compiler the following five additions cannot wrap. It can then use
  // contiguous vector loads. Larger buffers use the scalar tail below.
  let mut x = 1
  let last = if inb.length() <= 0x40000000 && out.length() <= 0x40000000 {
    width - 5
  } else {
    0
  }
  while x <= last {
    let t0_off = (t + x - 1) & 0x3fffffff
    let c0_off = (c + x - 1) & 0x3fffffff
    let b0_off = (b + x - 1) & 0x3fffffff
    let dst = (out_off + x) & 0x3fffffff
    let t0 = inb.unsafe_get(t0_off)
    let t1 = inb.unsafe_get(t0_off + 1)
    let t2 = inb.unsafe_get(t0_off + 2)
    let t3 = inb.unsafe_get(t0_off + 3)
    let t4 = inb.unsafe_get(t0_off + 4)
    let t5 = inb.unsafe_get(t0_off + 5)
    let c0 = inb.unsafe_get(c0_off)
    let c1 = inb.unsafe_get(c0_off + 1)
    let c2 = inb.unsafe_get(c0_off + 2)
    let c3 = inb.unsafe_get(c0_off + 3)
    let c4 = inb.unsafe_get(c0_off + 4)
    let c5 = inb.unsafe_get(c0_off + 5)
    let b0 = inb.unsafe_get(b0_off)
    let b1 = inb.unsafe_get(b0_off + 1)
    let b2 = inb.unsafe_get(b0_off + 2)
    let b3 = inb.unsafe_get(b0_off + 3)
    let b4 = inb.unsafe_get(b0_off + 4)
    let b5 = inb.unsafe_get(b0_off + 5)
    let s0 = t1 + c0 + c2 + b1
    let d0 = t0 + t2 + b0 + b2
    let v0 = (c1 + s0 * w0 + d0 * w1) * global_weight
    let s1 = t2 + c1 + c3 + b2
    let d1 = t1 + t3 + b1 + b3
    let v1 = (c2 + s1 * w0 + d1 * w1) * global_weight
    let s2 = t3 + c2 + c4 + b3
    let d2 = t2 + t4 + b2 + b4
    let v2 = (c3 + s2 * w0 + d2 * w1) * global_weight
    let s3 = t4 + c3 + c5 + b4
    let d3 = t3 + t5 + b3 + b5
    let v3 = (c4 + s3 * w0 + d3 * w1) * global_weight
    out.unsafe_set(dst, v0)
    out.unsafe_set(dst + 1, v1)
    out.unsafe_set(dst + 2, v2)
    out.unsafe_set(dst + 3, v3)
    x += 4
  }
  while x < width - 1 {
    let t0 = inb.unsafe_get(t + x - 1)
    let t1 = inb.unsafe_get(t + x)
    let t2 = inb.unsafe_get(t + x + 1)
    let c0 = inb.unsafe_get(c + x - 1)
    let c1 = inb.unsafe_get(c + x)
    let c2 = inb.unsafe_get(c + x + 1)
    let b0 = inb.unsafe_get(b + x - 1)
    let b1 = inb.unsafe_get(b + x)
    let b2 = inb.unsafe_get(b + x + 1)
    let sum_side = t1 + c0 + c2 + b1
    let sum_diag = t0 + t2 + b0 + b2
    let unweighted_sum = c1 + sum_side * w0 + sum_diag * w1
    out.unsafe_set(out_off + x, unweighted_sum * global_weight)
    x += 1
  }
  // t0 t1 t1
  // c0 c1 c1
  // b0 b1 b1
  let t1 = inb[t + width - 1]
  let c1 = inb[c + width - 1]
  let b1 = inb[b + width - 1]
  let t0 = inb[t + width - 2]
  let c0 = inb[c + width - 2]
  let b0 = inb[b + width - 2]
  let sum_side = t1 + c0 + c1 + b1
  let sum_diag = t0 + t1 + b0 + b1
  let unweighted_sum = c1 + sum_side * w0 + sum_diag * w1
  out[out_off + width - 1] = unweighted_sum * global_weight
}
