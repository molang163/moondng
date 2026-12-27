// Port of jxl-render `vardct/dct_common.rs` and `vardct/generic/dct.rs`.

///|
/// Direction of a DCT.
#derive(Eq, Debug)
pub(all) enum DctDirection {
  Forward
  Inverse
}

///|
/// `std::f32::consts::SQRT_2`.
let sqrt_2_f32 : Float = Float::reinterpret_from_uint(0x3FB504F3)

///|
/// `std::f32::consts::FRAC_1_SQRT_2`.
let frac_1_sqrt_2_f32 : Float = Float::reinterpret_from_uint(0x3F3504F3)

///|
// Fixed-size butterflies use scalar fields. The recursive transform below
// indexes arrays made from the same constants.
let sec8 : Dct4 = Dct4(
  0.5097955791041592, 0.6013448869350453, 0.8999762231364156, 2.5629154477415055,
)

///|
let sec16 : Dct8 = Dct8(
  0.5024192861881557, 0.5224986149396889, 0.5669440348163577, 0.6468217833599901,
  0.7881546234512502, 1.060677685990347, 1.7224470982383342, 5.101148618689155,
)

///|
let sec32 : Dct16 = Dct16(
  0.5006029982351963, 0.5054709598975436, 0.5154473099226246, 0.5310425910897841,
  0.5531038960344445, 0.5829349682061339, 0.6225041230356648, 0.6748083414550057,
  0.7445362710022984, 0.8393496454155268, 0.9725682378619608, 1.1694399334328847,
  1.4841646163141662, 2.057781009953411, 3.407608418468719, 10.190008123548033,
)

///|
let sec_half_small_table : FixedArray[FixedArray[Float]] = [
  [0.541196100146197, 1.3065629648763764],
  [sec8.0, sec8.1, sec8.2, sec8.3],
  [sec16.0, sec16.1, sec16.2, sec16.3, sec16.4, sec16.5, sec16.6, sec16.7],
  [
    sec32.0,
    sec32.1,
    sec32.2,
    sec32.3,
    sec32.4,
    sec32.5,
    sec32.6,
    sec32.7,
    sec32.8,
    sec32.9,
    sec32.10,
    sec32.11,
    sec32.12,
    sec32.13,
    sec32.14,
    sec32.15,
  ],
]

///|
/// Bit patterns of `sec_half(n)` for n = 64, 128, 256, as computed by jxl-oxide:
/// `((2k + 1) as f32 / (2n) as f32 * PI).cos().recip() / 2.0` with the
/// platform's `cosf` (glibc). Hard-coded so that all targets agree bit-exactly.
let sec_half_large_bits : FixedArray[FixedArray[UInt32]] = [
  // n = 64
  [
    0x3F0009DFU, 0x3F005907U, 0x3F00F84CU, 0x3F01E9A1U, 0x3F033005U, 0x3F04CF9AU,
    0x3F06CDC6U, 0x3F093163U, 0x3F0C02FBU, 0x3F0F4D13U, 0x3F131C9AU, 0x3F17816BU,
    0x3F1C8F06U, 0x3F225D7CU, 0x3F290AB8U, 0x3F30BC3AU, 0x3F39A180U, 0x3F43F76EU,
    0x3F500D3FU, 0x3F5E4BD7U, 0x3F6F40DEU, 0x3F81D822U, 0x3F8E585DU, 0x3F9DEE3CU,
    0x3FB1D465U, 0x3FCC074CU, 0x3FEFF562U, 0x40120D1CU, 0x403B2D1FU, 0x4082B526U,
    0x40D97F09U, 0x41A2FDDCU,
  ],
  // n = 128
  [
    0x3F000278U, 0x3F001638U, 0x3F003DC8U, 0x3F007946U, 0x3F00C8E1U, 0x3F012CD7U,
    0x3F01A576U, 0x3F02331DU, 0x3F02D63EU, 0x3F038F5DU, 0x3F045F12U, 0x3F054609U,
    0x3F064503U, 0x3F075CDDU, 0x3F088E89U, 0x3F09DB19U, 0x3F0B43BBU, 0x3F0CC9BFU,
    0x3F0E6E97U, 0x3F1033E2U, 0x3F121B66U, 0x3F14271EU, 0x3F165939U, 0x3F18B425U,
    0x3F1B3A92U, 0x3F1DEF80U, 0x3F20D644U, 0x3F23F296U, 0x3F2748A0U, 0x3F2ADD09U,
    0x3F2EB50DU, 0x3F32D694U, 0x3F374845U, 0x3F3C11AFU, 0x3F413B6CU, 0x3F46CF4DU,
    0x3F4CD898U, 0x3F536446U, 0x3F5A8163U, 0x3F624170U, 0x3F6AB8F1U, 0x3F74000FU,
    0x3F7E3378U, 0x3F84BAC0U, 0x3F8AF7BAU, 0x3F91E9D8U, 0x3F99AFFDU, 0x3FA2709BU,
    0x3FAC5C01U, 0x3FB7AFE3U, 0x3FC4BC3BU, 0x3FD3EA96U, 0x3FE5C94CU, 0x3FFB1CDAU,
    0x400A7E48U, 0x401A819BU, 0x402ED346U, 0x4049700BU, 0x406DC68CU, 0x40912953U,
    0x40BA7C72U, 0x41027628U, 0x41595957U, 0x4222FA98U,
  ],
  // n = 256
  [
    0x3F00009EU, 0x3F00058DU, 0x3F000F6DU, 0x3F001E40U, 0x3F003208U, 0x3F004AC8U,
    0x3F006887U, 0x3F008B48U, 0x3F00B315U, 0x3F00DFF4U, 0x3F0111EDU, 0x3F01490BU,
    0x3F018559U, 0x3F01C6E2U, 0x3F020DB5U, 0x3F0259DDU, 0x3F02AB6BU, 0x3F030271U,
    0x3F035EFEU, 0x3F03C126U, 0x3F0428FEU, 0x3F04969AU, 0x3F050A12U, 0x3F05837FU,
    0x3F0602F8U, 0x3F06889BU, 0x3F071485U, 0x3F07A6D2U, 0x3F083FA4U, 0x3F08DF1DU,
    0x3F098560U, 0x3F0A3294U, 0x3F0AE6DFU, 0x3F0BA26DU, 0x3F0C6569U, 0x3F0D3001U,
    0x3F0E0268U, 0x3F0EDCCFU, 0x3F0FBF6CU, 0x3F10AA7BU, 0x3F119E35U, 0x3F129ADBU,
    0x3F13A0AEU, 0x3F14AFF5U, 0x3F15C8F8U, 0x3F16EC07U, 0x3F181971U, 0x3F195190U,
    0x3F1A94BAU, 0x3F1BE352U, 0x3F1D3DBCU, 0x3F1EA461U, 0x3F2017B5U, 0x3F21982CU,
    0x3F232644U, 0x3F24C284U, 0x3F266D75U, 0x3F2827B0U, 0x3F29F1CEU, 0x3F2BCC7CU,
    0x3F2DB866U, 0x3F2FB64CU, 0x3F31C6F4U, 0x3F33EB34U, 0x3F3623EFU, 0x3F387215U,
    0x3F3AD6A8U, 0x3F3D52BAU, 0x3F3FE771U, 0x3F429607U, 0x3F455FCBU, 0x3F484625U,
    0x3F4B4A95U, 0x3F4E6EBEU, 0x3F51B458U, 0x3F551D48U, 0x3F58AB90U, 0x3F5C6161U,
    0x3F604117U, 0x3F644D3EU, 0x3F68889EU, 0x3F6CF637U, 0x3F719955U, 0x3F767587U,
    0x3F7B8EB6U, 0x3F807491U, 0x3F8344C0U, 0x3F863A7AU, 0x3F895892U, 0x3F8CA22EU,
    0x3F901AC1U, 0x3F93C625U, 0x3F97A89FU, 0x3F9BC6F8U, 0x3FA02686U, 0x3FA4CD49U,
    0x3FA9C209U, 0x3FAF0C6BU, 0x3FB4B521U, 0x3FBAC60FU, 0x3FC14A9AU, 0x3FC84FCFU,
    0x3FCFE4C9U, 0x3FD81B28U, 0x3FE1077DU, 0x3FEAC206U, 0x3FF56782U, 0x40008D2CU,
    0x400701F8U, 0x400E2B51U, 0x40162830U, 0x401F1F07U, 0x4029402BU, 0x4034C963U,
    0x40420AA8U, 0x40516D95U, 0x40638074U, 0x407907EDU, 0x40898DA4U, 0x4099AA9AU,
    0x40AE15DAU, 0x40C8CC16U, 0x40ED3C04U, 0x4110F0A6U, 0x413A5070U, 0x41826688U,
    0x41D94FCEU, 0x42A2F9F5U,
  ],
]

///|
let sec_half_large_table : FixedArray[FixedArray[Float]] = FixedArray::makei(
  3,
  i => {
    let bits = sec_half_large_bits[i]
    FixedArray::makei(bits.length(), k => Float::reinterpret_from_uint(bits[k]))
  },
)

///|
/// Table of `1 / (2 cos((2k + 1) / 2n * pi))`, `k < n / 2`.
pub fn sec_half(n : Int32) -> FixedArray[Float] {
  let idx = n.ctz() - 2
  if idx >= 4 {
    sec_half_large_table[idx - 4]
  } else {
    sec_half_small_table[idx]
  }
}

///|
let scale_f_table : FixedArray[Float] = [
  1.0000000000000000, 0.9996047255830407, 0.9984194528776054, 0.9964458326264695,
  0.9936866130906366, 0.9901456355893141, 0.9858278282666936, 0.9807391980963174,
  0.9748868211368796, 0.9682788310563117, 0.9609244059440204, 0.9528337534340876,
  0.9440180941651672, 0.9344896436056892, 0.9242615922757944, 0.9133480844001980,
  0.9017641950288744, 0.8895259056651056, 0.8766500784429904, 0.8631544288990163,
  0.8490574973847023, 0.8343786191696513, 0.8191378932865928, 0.8033561501721485,
  0.7870549181591013, 0.7702563888779096, 0.7529833816270532, 0.7352593067735488,
  0.7171081282466044, 0.6985543251889097, 0.6796228528314652, 0.6603391026591464,
]

///|
/// Precomputed for c = 0..32, b = 256.
pub fn scale_f(c : Int32, logb : Int32) -> Float {
  scale_f_table[c << logb]
}

///|
/// In-place 2D DCT of `io` (`dct_2d`).
pub fn dct_2d(
  io : @grid.SubGrid[Float],
  direction : DctDirection,
  fused~ : Bool = false,
) -> Unit {
  let width = io.width
  let height = io.height
  if width * height <= 1 {
    return
  }
  let mul : Float = if direction == Forward { 0.5 } else { 1.0 }
  let buf = io.buf
  if width == 2 && height == 1 {
    let v0 = io.get(0, 0)
    let v1 = io.get(1, 0)
    io.set(0, 0, (v0 + v1) * mul)
    io.set(1, 0, (v0 - v1) * mul)
    return
  }
  if width == 1 && height == 2 {
    let v0 = io.get(0, 0)
    let v1 = io.get(0, 1)
    io.set(0, 0, (v0 + v1) * mul)
    io.set(0, 1, (v0 - v1) * mul)
    return
  }
  if width == 2 && height == 2 {
    let v00 = io.get(0, 0)
    let v01 = io.get(1, 0)
    let v10 = io.get(0, 1)
    let v11 = io.get(1, 1)
    io.set(0, 0, (v00 + v01 + v10 + v11) * mul * mul)
    io.set(1, 0, (v00 - v01 + v10 - v11) * mul * mul)
    io.set(0, 1, (v00 + v01 - v10 - v11) * mul * mul)
    io.set(1, 1, (v00 - v01 - v10 + v11) * mul * mul)
    return
  }
  if !fused &&
    direction == Inverse &&
    (width == 8 || width == 16 || width == 32) &&
    (height == 8 || height == 16 || height == 32) {
    // Check the whole view once before the unrolled strided accesses.
    // Dividing the remaining length avoids overflow in (height-1)*stride.
    guard io.offset >= 0 &&
      io.stride >= width &&
      io.offset <= buf.length() - width &&
      io.stride <= (buf.length() - width - io.offset) / (height - 1) else {
      abort("invalid DCT subgrid")
    }
    for y in 0..<height {
      let off = io.row_offset(y)
      let mut x = 0
      while x < width && buf[off + x].reinterpret_as_int() == 0 {
        x += 1
      }
      if x < width {
        idct_line(buf, off, 1, width)
      }
    }
    for x in 0..<width {
      idct_line(buf, io.offset + x, io.stride, height)
    }
    return
  }
  let max_dim = width.max(height)
  let scratch : FixedArray[Float] = if !fused && max_dim <= 8 {
    []
  } else {
    FixedArray::make(max_dim, 0.0F)
  }
  if height == 2 {
    // Preserve the ordering and rounding of the two-row transform.
    let off0 = io.row_offset(0)
    let off1 = io.row_offset(1)
    for x in 0..<width {
      let tv0 = buf[off0 + x]
      let tv1 = buf[off1 + x]
      buf[off0 + x] = (tv0 + tv1) * mul
      buf[off1 + x] = (tv0 - tv1) * mul
    }
    dct(buf, off0, width, scratch, 0, direction, fused~)
    dct(buf, off1, width, scratch, 0, direction, fused~)
    return
  }
  if width > 1 {
    for y in 0..<height {
      dct(buf, io.row_offset(y), width, scratch, 0, direction, fused~)
    }
  }
  if height > 1 {
    let column = FixedArray::make(height, 0.0F)
    for x in 0..<width {
      let off = io.row_offset(0) + x
      for y in 0..<height {
        column[y] = buf[off + y * io.stride]
      }
      dct(column, 0, height, scratch, 0, direction, fused~)
      for y in 0..<height {
        buf[off + y * io.stride] = column[y]
      }
    }
  }
}

///|
// Split even and odd coefficients as in dct(), with the same operation
// order. Keep the 8/16/32-point inverse in locals for both rows and
// columns, avoiding recursive scratch copies on common VarDCT blocks.
fn idct_line(
  io : FixedArray[Float],
  off : Int32,
  stride : Int32,
  n : Int32,
) -> Unit {
  match n {
    8 => idct8(io, off, stride)
    16 => idct16(io, off, stride)
    32 => idct32(io, off, stride)
    _ => abort("invalid inverse DCT size")
  }
}

///|
// Ordinary tuples allocate at every level of the transform on native.
#valtype
priv struct Dct4(Float, Float, Float, Float)

///|
#valtype
priv struct Dct8(Float, Float, Float, Float, Float, Float, Float, Float)

///|
#valtype
priv struct Dct16(
  Float,
  Float,
  Float,
  Float,
  Float,
  Float,
  Float,
  Float,
  Float,
  Float,
  Float,
  Float,
  Float,
  Float,
  Float,
  Float,
)

///|
#inline
fn idct8_values(
  v0 : Float,
  v1 : Float,
  v2 : Float,
  v3 : Float,
  v4 : Float,
  v5 : Float,
  v6 : Float,
  v7 : Float,
) -> Dct8 {
  let Dct4(a0, a1, a2, a3) = dct4(v0, v2, v4, v6, Inverse)
  let Dct4(b0, b1, b2, b3) = dct4(
    v1 * sqrt_2_f32,
    v3 + v1,
    v5 + v3,
    v7 + v5,
    Inverse,
  )
  let r0 = b0 * sec8.0
  let r1 = b1 * sec8.1
  let r2 = b2 * sec8.2
  let r3 = b3 * sec8.3
  Dct8(a0 + r0, a1 + r1, a2 + r2, a3 + r3, a3 - r3, a2 - r2, a1 - r1, a0 - r0)
}

///|
fn idct8(io : FixedArray[Float], off : Int32, stride : Int32) -> Unit {
  let Dct8(v0, v1, v2, v3, v4, v5, v6, v7) = idct8_values(
    io[off],
    io[off + stride],
    io[off + 2 * stride],
    io[off + 3 * stride],
    io[off + 4 * stride],
    io[off + 5 * stride],
    io[off + 6 * stride],
    io[off + 7 * stride],
  )
  io[off] = v0
  io[off + stride] = v1
  io[off + 2 * stride] = v2
  io[off + 3 * stride] = v3
  io[off + 4 * stride] = v4
  io[off + 5 * stride] = v5
  io[off + 6 * stride] = v6
  io[off + 7 * stride] = v7
}

///|
#inline
fn idct16_values(
  v0 : Float,
  v1 : Float,
  v2 : Float,
  v3 : Float,
  v4 : Float,
  v5 : Float,
  v6 : Float,
  v7 : Float,
  v8 : Float,
  v9 : Float,
  v10 : Float,
  v11 : Float,
  v12 : Float,
  v13 : Float,
  v14 : Float,
  v15 : Float,
) -> Dct16 {
  let Dct8(a0, a1, a2, a3, a4, a5, a6, a7) = idct8_values(
    v0, v2, v4, v6, v8, v10, v12, v14,
  )
  let Dct8(b0, b1, b2, b3, b4, b5, b6, b7) = idct8_values(
    v1 * sqrt_2_f32,
    v3 + v1,
    v5 + v3,
    v7 + v5,
    v9 + v7,
    v11 + v9,
    v13 + v11,
    v15 + v13,
  )
  let r0 = b0 * sec16.0
  let r1 = b1 * sec16.1
  let r2 = b2 * sec16.2
  let r3 = b3 * sec16.3
  let r4 = b4 * sec16.4
  let r5 = b5 * sec16.5
  let r6 = b6 * sec16.6
  let r7 = b7 * sec16.7
  Dct16(
    a0 + r0,
    a1 + r1,
    a2 + r2,
    a3 + r3,
    a4 + r4,
    a5 + r5,
    a6 + r6,
    a7 + r7,
    a7 - r7,
    a6 - r6,
    a5 - r5,
    a4 - r4,
    a3 - r3,
    a2 - r2,
    a1 - r1,
    a0 - r0,
  )
}

///|
// Only called on a fully checked 2D view in dct_2d.
#borrow(io)
fn idct16(io : FixedArray[Float], off : Int32, stride : Int32) -> Unit {
  let Dct16(
    v0,
    v1,
    v2,
    v3,
    v4,
    v5,
    v6,
    v7,
    v8,
    v9,
    v10,
    v11,
    v12,
    v13,
    v14,
    v15,
  ) = idct16_values(
    io.unsafe_get(off),
    io.unsafe_get(off + stride),
    io.unsafe_get(off + 2 * stride),
    io.unsafe_get(off + 3 * stride),
    io.unsafe_get(off + 4 * stride),
    io.unsafe_get(off + 5 * stride),
    io.unsafe_get(off + 6 * stride),
    io.unsafe_get(off + 7 * stride),
    io.unsafe_get(off + 8 * stride),
    io.unsafe_get(off + 9 * stride),
    io.unsafe_get(off + 10 * stride),
    io.unsafe_get(off + 11 * stride),
    io.unsafe_get(off + 12 * stride),
    io.unsafe_get(off + 13 * stride),
    io.unsafe_get(off + 14 * stride),
    io.unsafe_get(off + 15 * stride),
  )
  io.unsafe_set(off, v0)
  io.unsafe_set(off + stride, v1)
  io.unsafe_set(off + 2 * stride, v2)
  io.unsafe_set(off + 3 * stride, v3)
  io.unsafe_set(off + 4 * stride, v4)
  io.unsafe_set(off + 5 * stride, v5)
  io.unsafe_set(off + 6 * stride, v6)
  io.unsafe_set(off + 7 * stride, v7)
  io.unsafe_set(off + 8 * stride, v8)
  io.unsafe_set(off + 9 * stride, v9)
  io.unsafe_set(off + 10 * stride, v10)
  io.unsafe_set(off + 11 * stride, v11)
  io.unsafe_set(off + 12 * stride, v12)
  io.unsafe_set(off + 13 * stride, v13)
  io.unsafe_set(off + 14 * stride, v14)
  io.unsafe_set(off + 15 * stride, v15)
}

///|
// Only called on a fully checked 2D view in dct_2d.
#borrow(io)
fn idct32(io : FixedArray[Float], off : Int32, stride : Int32) -> Unit {
  let Dct16(
    a0,
    a1,
    a2,
    a3,
    a4,
    a5,
    a6,
    a7,
    a8,
    a9,
    a10,
    a11,
    a12,
    a13,
    a14,
    a15,
  ) = idct16_values(
    io.unsafe_get(off),
    io.unsafe_get(off + 2 * stride),
    io.unsafe_get(off + 4 * stride),
    io.unsafe_get(off + 6 * stride),
    io.unsafe_get(off + 8 * stride),
    io.unsafe_get(off + 10 * stride),
    io.unsafe_get(off + 12 * stride),
    io.unsafe_get(off + 14 * stride),
    io.unsafe_get(off + 16 * stride),
    io.unsafe_get(off + 18 * stride),
    io.unsafe_get(off + 20 * stride),
    io.unsafe_get(off + 22 * stride),
    io.unsafe_get(off + 24 * stride),
    io.unsafe_get(off + 26 * stride),
    io.unsafe_get(off + 28 * stride),
    io.unsafe_get(off + 30 * stride),
  )
  let Dct16(
    b0,
    b1,
    b2,
    b3,
    b4,
    b5,
    b6,
    b7,
    b8,
    b9,
    b10,
    b11,
    b12,
    b13,
    b14,
    b15,
  ) = idct16_values(
    io.unsafe_get(off + stride) * sqrt_2_f32,
    io.unsafe_get(off + 3 * stride) + io.unsafe_get(off + stride),
    io.unsafe_get(off + 5 * stride) + io.unsafe_get(off + 3 * stride),
    io.unsafe_get(off + 7 * stride) + io.unsafe_get(off + 5 * stride),
    io.unsafe_get(off + 9 * stride) + io.unsafe_get(off + 7 * stride),
    io.unsafe_get(off + 11 * stride) + io.unsafe_get(off + 9 * stride),
    io.unsafe_get(off + 13 * stride) + io.unsafe_get(off + 11 * stride),
    io.unsafe_get(off + 15 * stride) + io.unsafe_get(off + 13 * stride),
    io.unsafe_get(off + 17 * stride) + io.unsafe_get(off + 15 * stride),
    io.unsafe_get(off + 19 * stride) + io.unsafe_get(off + 17 * stride),
    io.unsafe_get(off + 21 * stride) + io.unsafe_get(off + 19 * stride),
    io.unsafe_get(off + 23 * stride) + io.unsafe_get(off + 21 * stride),
    io.unsafe_get(off + 25 * stride) + io.unsafe_get(off + 23 * stride),
    io.unsafe_get(off + 27 * stride) + io.unsafe_get(off + 25 * stride),
    io.unsafe_get(off + 29 * stride) + io.unsafe_get(off + 27 * stride),
    io.unsafe_get(off + 31 * stride) + io.unsafe_get(off + 29 * stride),
  )
  let r0 = b0 * sec32.0
  let r1 = b1 * sec32.1
  let r2 = b2 * sec32.2
  let r3 = b3 * sec32.3
  let r4 = b4 * sec32.4
  let r5 = b5 * sec32.5
  let r6 = b6 * sec32.6
  let r7 = b7 * sec32.7
  let r8 = b8 * sec32.8
  let r9 = b9 * sec32.9
  let r10 = b10 * sec32.10
  let r11 = b11 * sec32.11
  let r12 = b12 * sec32.12
  let r13 = b13 * sec32.13
  let r14 = b14 * sec32.14
  let r15 = b15 * sec32.15
  io.unsafe_set(off, a0 + r0)
  io.unsafe_set(off + 31 * stride, a0 - r0)
  io.unsafe_set(off + stride, a1 + r1)
  io.unsafe_set(off + 30 * stride, a1 - r1)
  io.unsafe_set(off + 2 * stride, a2 + r2)
  io.unsafe_set(off + 29 * stride, a2 - r2)
  io.unsafe_set(off + 3 * stride, a3 + r3)
  io.unsafe_set(off + 28 * stride, a3 - r3)
  io.unsafe_set(off + 4 * stride, a4 + r4)
  io.unsafe_set(off + 27 * stride, a4 - r4)
  io.unsafe_set(off + 5 * stride, a5 + r5)
  io.unsafe_set(off + 26 * stride, a5 - r5)
  io.unsafe_set(off + 6 * stride, a6 + r6)
  io.unsafe_set(off + 25 * stride, a6 - r6)
  io.unsafe_set(off + 7 * stride, a7 + r7)
  io.unsafe_set(off + 24 * stride, a7 - r7)
  io.unsafe_set(off + 8 * stride, a8 + r8)
  io.unsafe_set(off + 23 * stride, a8 - r8)
  io.unsafe_set(off + 9 * stride, a9 + r9)
  io.unsafe_set(off + 22 * stride, a9 - r9)
  io.unsafe_set(off + 10 * stride, a10 + r10)
  io.unsafe_set(off + 21 * stride, a10 - r10)
  io.unsafe_set(off + 11 * stride, a11 + r11)
  io.unsafe_set(off + 20 * stride, a11 - r11)
  io.unsafe_set(off + 12 * stride, a12 + r12)
  io.unsafe_set(off + 19 * stride, a12 - r12)
  io.unsafe_set(off + 13 * stride, a13 + r13)
  io.unsafe_set(off + 18 * stride, a13 - r13)
  io.unsafe_set(off + 14 * stride, a14 + r14)
  io.unsafe_set(off + 17 * stride, a14 - r14)
  io.unsafe_set(off + 15 * stride, a15 + r15)
  io.unsafe_set(off + 16 * stride, a15 - r15)
}

///|
#inline
fn dct4(
  i0 : Float,
  i1 : Float,
  i2 : Float,
  i3 : Float,
  direction : DctDirection,
) -> Dct4 {
  let sec0 : Float = 0.5411961
  let sec1 : Float = 1.306563
  if direction == Forward {
    let sum03 = i0 + i3
    let sum12 = i1 + i2
    let tmp0 = (i0 - i3) * sec0
    let tmp1 = (i1 - i2) * sec1
    let out0 = (tmp0 + tmp1) / 4.0
    let out1 = (tmp0 - tmp1) / 4.0
    Dct4(
      (sum03 + sum12) / 4.0,
      out0 * sqrt_2_f32 + out1,
      (sum03 - sum12) / 4.0,
      out1,
    )
  } else {
    let tmp0 = i1 * sqrt_2_f32
    let tmp1 = i1 + i3
    let out0 = (tmp0 + tmp1) * sec0
    let out1 = (tmp0 - tmp1) * sec1
    let sum02 = i0 + i2
    let sub02 = i0 - i2
    Dct4(sum02 + out0, sub02 + out1, sub02 - out1, sum02 - out0)
  }
}

///|
/// 1D DCT of `io[off..off + n]`, using `scratch[soff..soff + n]` as scratch space.
fn dct(
  io : FixedArray[Float],
  off : Int32,
  n : Int32,
  scratch : FixedArray[Float],
  soff : Int32,
  direction : DctDirection,
  fused~ : Bool = false,
  scale_dc~ : Bool = false,
) -> Unit {
  if n <= 1 {
    return
  }
  if n == 2 {
    if scale_dc {
      let dc = io[off]
      let ac = io[off + 1]
      io[off] = @color.mul_add_f32(dc, sqrt_2_f32, ac)
      io[off + 1] = @color.mul_add_f32(dc, sqrt_2_f32, -ac)
      return
    }
    let tmp0 = io[off] + io[off + 1]
    let tmp1 = io[off] - io[off + 1]
    if direction == Forward {
      io[off] = tmp0 / 2.0
      io[off + 1] = tmp1 / 2.0
    } else {
      io[off] = tmp0
      io[off + 1] = tmp1
    }
    return
  }
  if !fused && n == 4 {
    let Dct4(o0, o1, o2, o3) = dct4(
      io[off],
      io[off + 1],
      io[off + 2],
      io[off + 3],
      direction,
    )
    io[off] = o0
    io[off + 1] = o1
    io[off + 2] = o2
    io[off + 3] = o3
    return
  }
  if !fused && n == 8 {
    let sec = sec_half_small_table[1]
    if direction == Forward {
      let Dct4(a0, a1, a2, a3) = dct4(
        (io[off] + io[off + 7]) / 2.0,
        (io[off + 1] + io[off + 6]) / 2.0,
        (io[off + 2] + io[off + 5]) / 2.0,
        (io[off + 3] + io[off + 4]) / 2.0,
        Forward,
      )
      let Dct4(b0, b1, b2, b3) = dct4(
        (io[off] - io[off + 7]) * sec[0] / 2.0,
        (io[off + 1] - io[off + 6]) * sec[1] / 2.0,
        (io[off + 2] - io[off + 5]) * sec[2] / 2.0,
        (io[off + 3] - io[off + 4]) * sec[3] / 2.0,
        Forward,
      )
      io[off] = a0
      io[off + 2] = a1
      io[off + 4] = a2
      io[off + 6] = a3
      let b0 = b0 * sqrt_2_f32
      io[off + 1] = b0 + b1
      io[off + 3] = b1 + b2
      io[off + 5] = b2 + b3
      io[off + 7] = b3
    } else {
      idct8(io, off, 1)
    }
    return
  }
  guard n.popcnt() == 1 else { abort("DCT size is not a power of two") }
  let half = n / 2
  let in0 = soff
  let in1 = soff + half
  let sec = sec_half(n)
  if direction == Forward {
    for idx in 0..<half {
      scratch[in0 + idx] = (io[off + idx] + io[off + n - idx - 1]) / 2.0
      scratch[in1 + idx] = (io[off + idx] - io[off + n - idx - 1]) / 2.0
    }
    for idx in 0..<half {
      scratch[in1 + idx] = scratch[in1 + idx] * sec[idx]
    }
    dct(scratch, in0, half, io, off, Forward)
    dct(scratch, in1, half, io, off + half, Forward)
    scratch[in1] = scratch[in1] * sqrt_2_f32
    for idx in 0..<(half - 1) {
      scratch[in1 + idx] = scratch[in1 + idx] + scratch[in1 + idx + 1]
    }
    for idx in 0..<half {
      io[off + idx * 2] = scratch[in0 + idx]
      io[off + idx * 2 + 1] = scratch[in1 + idx]
    }
  } else {
    for idx in 0..<half {
      scratch[in0 + idx] = io[off + idx * 2]
      scratch[in1 + idx] = io[off + idx * 2 + 1]
    }
    for idx in 1..<half {
      scratch[in1 + half - idx] = scratch[in1 + half - idx] +
        scratch[in1 + half - idx - 1]
    }
    if fused {
      // A scaled DC coefficient passes unchanged through the even
      // branches. Defer its multiplication until the final butterfly.
      dct(scratch, in0, half, io, off, Inverse, fused~, scale_dc~)
      dct(scratch, in1, half, io, off + half, Inverse, fused~, scale_dc=true)
      for idx in 0..<half {
        let even = scratch[in0 + idx]
        let odd = scratch[in1 + idx]
        io[off + idx] = @color.mul_add_f32(odd, sec[idx], even)
        io[off + n - idx - 1] = @color.mul_add_f32(-odd, sec[idx], even)
      }
      return
    }
    scratch[in1] = scratch[in1] * sqrt_2_f32
    dct(scratch, in0, half, io, off, Inverse)
    dct(scratch, in1, half, io, off + half, Inverse)
    for idx in 0..<half {
      scratch[in1 + idx] = scratch[in1 + idx] * sec[idx]
    }
    for idx in 0..<half {
      io[off + idx] = scratch[in0 + idx] + scratch[in1 + idx]
      io[off + n - idx - 1] = scratch[in0 + idx] - scratch[in1 + idx]
    }
  }
}
