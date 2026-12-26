// Port of jxl-color `fastmath/rational_poly.rs` (generic implementation).

///|
/// Evaluates the rational polynomial `P(x) / Q(x)` with Horner's method.
/// Coefficients are in ascending order of degree.
fn rational_poly_eval_generic(
  x : Float,
  p : FixedArray[Float],
  q : FixedArray[Float],
  fused~ : Bool = false,
) -> Float {
  let mut yp = p[p.length() - 1]
  for i = p.length() - 2; i >= 0; i = i - 1 {
    yp = if fused { mul_add_f32(yp, x, p[i]) } else { yp * x + p[i] }
  }
  let mut yq = q[q.length() - 1]
  for i = q.length() - 2; i >= 0; i = i - 1 {
    yq = if fused { mul_add_f32(yq, x, q[i]) } else { yq * x + q[i] }
  }
  yp / yq
}
