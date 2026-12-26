// Port of jxl-color/src/ciexyz.rs.

///|
let mat_bradford : FixedArray[Float] = [
  0.8951, 0.2664, -0.1614, -0.7502, 1.7135, 0.0367, 0.0389, -0.0685, 1.0296,
]

///|
let mat_bradford_inv : FixedArray[Float] = [
  0.9869929, -0.1470543, 0.1599627, 0.4323053, 0.5183603, 0.0492912, -0.0085287,
  0.0400428, 0.9684867,
]

///|
/// Types that represent an illuminant (white point) as xy-chromaticity.
pub(open) trait AsIlluminant {
  fn as_illuminant(Self) -> FixedArray[Float]
}

///|
/// Types that represent RGB primaries as xy-chromaticity (`[[x, y]; 3]`).
pub(open) trait AsPrimaries {
  fn as_primaries(Self) -> FixedArray[FixedArray[Float]]
}

///|
pub impl AsIlluminant for FixedArray[Float] with fn as_illuminant(self) {
  self
}

///|
pub impl AsIlluminant for WhitePoint with fn as_illuminant(self) {
  match self {
    D65 => illuminant_d65
    Custom(xy) => xy.as_float()
    E => illuminant_e
    Dci => illuminant_dci
  }
}

///|
pub impl AsPrimaries for FixedArray[FixedArray[Float]] with fn as_primaries(
  self,
) {
  self
}

///|
pub impl AsPrimaries for Primaries with fn as_primaries(self) {
  match self {
    Srgb => primaries_srgb
    Custom(red~, green~, blue~) =>
      [red.as_float(), green.as_float(), blue.as_float()]
    Bt2100 => primaries_bt2100
    P3 => primaries_p3
  }
}

///|
pub fn matmul3(
  a : FixedArray[Float],
  b : FixedArray[Float],
) -> FixedArray[Float] {
  let bcol0 : FixedArray[Float] = [b[0], b[3], b[6]]
  let bcol1 : FixedArray[Float] = [b[1], b[4], b[7]]
  let bcol2 : FixedArray[Float] = [b[2], b[5], b[8]]
  [
    a[0] * bcol0[0] + a[1] * bcol0[1] + a[2] * bcol0[2],
    a[0] * bcol1[0] + a[1] * bcol1[1] + a[2] * bcol1[2],
    a[0] * bcol2[0] + a[1] * bcol2[1] + a[2] * bcol2[2],
    a[3] * bcol0[0] + a[4] * bcol0[1] + a[5] * bcol0[2],
    a[3] * bcol1[0] + a[4] * bcol1[1] + a[5] * bcol1[2],
    a[3] * bcol2[0] + a[4] * bcol2[1] + a[5] * bcol2[2],
    a[6] * bcol0[0] + a[7] * bcol0[1] + a[8] * bcol0[2],
    a[6] * bcol1[0] + a[7] * bcol1[1] + a[8] * bcol1[2],
    a[6] * bcol2[0] + a[7] * bcol2[1] + a[8] * bcol2[2],
  ]
}

///|
pub fn matmul3vec(
  a : FixedArray[Float],
  b : FixedArray[Float],
) -> FixedArray[Float] {
  [
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2],
    a[3] * b[0] + a[4] * b[1] + a[5] * b[2],
    a[6] * b[0] + a[7] * b[1] + a[8] * b[2],
  ]
}

///|
pub fn matinv(mat : FixedArray[Float]) -> FixedArray[Float] {
  let det = mat[0] * (mat[4] * mat[8] - mat[5] * mat[7]) +
    mat[1] * (mat[5] * mat[6] - mat[3] * mat[8]) +
    mat[2] * (mat[3] * mat[7] - mat[4] * mat[6])
  [
    (mat[4] * mat[8] - mat[5] * mat[7]) / det,
    (mat[7] * mat[2] - mat[8] * mat[1]) / det,
    (mat[1] * mat[5] - mat[2] * mat[4]) / det,
    (mat[5] * mat[6] - mat[3] * mat[8]) / det,
    (mat[8] * mat[0] - mat[6] * mat[2]) / det,
    (mat[2] * mat[3] - mat[0] * mat[5]) / det,
    (mat[3] * mat[7] - mat[4] * mat[6]) / det,
    (mat[6] * mat[1] - mat[7] * mat[0]) / det,
    (mat[0] * mat[4] - mat[1] * mat[3]) / det,
  ]
}

///|
pub fn[I : AsIlluminant] illuminant_to_xyz(illuminant : I) -> FixedArray[Float] {
  let xy = illuminant.as_illuminant()
  let x = xy[0]
  let y = xy[1]
  [x / y, 1.0, ((1.0 : Float) - x) / y - 1.0]
}

///|
pub fn[F : AsIlluminant, T : AsIlluminant] adapt_mat(
  from_illuminant : F,
  to_illuminant : T,
) -> FixedArray[Float] {
  let from_w = illuminant_to_xyz(from_illuminant)
  let to_w = illuminant_to_xyz(to_illuminant)
  if from_w[0] == to_w[0] && from_w[1] == to_w[1] && from_w[2] == to_w[2] {
    return [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
  }
  let from_lms = matmul3vec(mat_bradford, from_w)
  let to_lms = matmul3vec(mat_bradford, to_w)
  let mul : FixedArray[Float] = [
    to_lms[0] / from_lms[0],
    to_lms[1] / from_lms[1],
    to_lms[2] / from_lms[2],
  ]
  let multiplied = FixedArray::makei(9, idx => mat_bradford[idx] * mul[idx / 3])
  matmul3(mat_bradford_inv, multiplied)
}

///|
fn primaries_matrix(p : FixedArray[FixedArray[Float]]) -> FixedArray[Float] {
  [
    p[0][0],
    p[1][0],
    p[2][0],
    p[0][1],
    p[1][1],
    p[2][1],
    (1.0 : Float) - p[0][0] - p[0][1],
    (1.0 : Float) - p[1][0] - p[1][1],
    (1.0 : Float) - p[2][0] - p[2][1],
  ]
}

///|
pub fn[P : AsPrimaries, W : AsIlluminant] primaries_to_xyz_mat(
  primaries : P,
  wp : W,
) -> FixedArray[Float] {
  let primaries = primaries_matrix(primaries.as_primaries())
  let primaries_inv = matinv(primaries)
  let w_xyz = illuminant_to_xyz(wp)
  let mul = matmul3vec(primaries_inv, w_xyz)
  for idx in 0..<9 {
    primaries[idx] = primaries[idx] * mul[idx % 3]
  }
  primaries
}

///|
pub fn[P : AsPrimaries, W : AsIlluminant] xyz_to_primaries_mat(
  primaries : P,
  wp : W,
) -> FixedArray[Float] {
  let primaries = primaries_matrix(primaries.as_primaries())
  let primaries_inv = matinv(primaries)
  let w_xyz = illuminant_to_xyz(wp)
  let mul = matmul3vec(primaries_inv, w_xyz)
  for idx in 0..<9 {
    primaries_inv[idx] = primaries_inv[idx] / mul[idx / 3]
  }
  primaries_inv
}

///|
// Like libjxl's Matrix3x3, accumulate products and determinants in
// double precision, then round once per output element.
fn matrix_product(
  a : FixedArray[Float],
  b : FixedArray[Float],
) -> FixedArray[Float] {
  let cols = b.length() / 3
  FixedArray::makei(3 * cols, i => {
    let row = i / cols * 3
    let col = i % cols
    Float::from_double(
      a[row].to_double() * b[col].to_double() +
      a[row + 1].to_double() * b[col + cols].to_double() +
      a[row + 2].to_double() * b[col + 2 * cols].to_double(),
    )
  })
}

///|
fn matrix_inverse(m : FixedArray[Float]) -> FixedArray[Float] {
  let d = m.map(x => x.to_double())
  let adj = FixedArray::makei(9, i => {
    let a = (i % 3 + 1) % 3 * 3
    let b = (i % 3 + 2) % 3 * 3
    let c = (i / 3 + 1) % 3
    let e = (i / 3 + 2) % 3
    d[a + c] * d[b + e] - d[a + e] * d[b + c]
  })
  let det = d[0] * adj[0] + d[1] * adj[3] + d[2] * adj[6]
  adj.map(x => Float::from_double(x / det))
}

///|
fn rgb_to_d50(primaries : Primaries, wp : WhitePoint) -> FixedArray[Float] {
  let xy = AsIlluminant::as_illuminant(wp)
  let white : FixedArray[Float] = [
    xy[0] / xy[1],
    1.0,
    (1.0F - xy[0] - xy[1]) / xy[1],
  ]
  let m = primaries_matrix(AsPrimaries::as_primaries(primaries))
  let scale = matrix_product(matrix_inverse(m), white)
  let rgb = FixedArray::makei(9, i => m[i] * scale[i % 3])
  let src = matrix_product(mat_bradford, white)
  let dst = matrix_product(mat_bradford, [0.96422, 1.0, 0.82521])
  let cones = FixedArray::makei(9, i => {
    mat_bradford[i] * (dst[i / 3] / src[i / 3])
  })
  matrix_product(matrix_product(mat_bradford_inv, cones), rgb)
}

///|
/// Compose the two D50 transforms before scaling for intensity. Cancelling
/// the white-point adaptations algebraically changes near-black PQ codes.
pub fn opsin_to_linear(
  enc : @image.EnumColourEncoding,
  inverse : FixedArray[FixedArray[Float]],
  scale : Float,
) -> FixedArray[Float] {
  let opsin = FixedArray::makei(9, i => inverse[i / 3][i % 3])
  let matrix = if enc.colour_space == Grey {
    let y : FixedArray[Float] = [0.2126, 0.7152, 0.0722]
    matrix_product(FixedArray::makei(9, i => y[i % 3]), opsin)
  } else if enc.white_point == D65 && enc.primaries == Srgb {
    opsin
  } else {
    let from_d50 = matrix_inverse(rgb_to_d50(enc.primaries, enc.white_point))
    let to_d50 = rgb_to_d50(Srgb, D65)
    matrix_product(matrix_product(from_d50, to_d50), opsin)
  }
  matrix.map(v => v * scale)
}
