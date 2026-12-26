// Port of jxl-color `xyb.rs` (generic implementation).

///|
/// Per-image constants for the inverse XYB nonlinearity.
pub struct XybBias {
  priv ob0 : Float
  priv ob1 : Float
  priv ob2 : Float
  priv cbrt0 : Float
  priv cbrt1 : Float
  priv cbrt2 : Float
}

///|
pub fn XybBias::new(ob : FixedArray[Float]) -> XybBias {
  {
    ob0: ob[0],
    ob1: ob[1],
    ob2: ob[2],
    cbrt0: @math.cbrtf(ob[0]),
    cbrt1: @math.cbrtf(ob[1]),
    cbrt2: @math.cbrtf(ob[2]),
  }
}

///|
/// Unboxed values passed from the inverse nonlinearity to the matrix.
#valtype
pub(all) struct MixedLms(Float, Float, Float)

///|
/// Invert the XYB mixing and gamma, before intensity scaling.
#inline
pub fn XybBias::mixed_lms(
  self : XybBias,
  x : Float,
  y : Float,
  b : Float,
) -> MixedLms {
  let l = y + x - self.cbrt0
  let m = y - x - self.cbrt1
  let s = b - self.cbrt2
  MixedLms(
    mul_add_f32(l * l, l, self.ob0),
    mul_add_f32(m * m, m, self.ob1),
    mul_add_f32(s * s, s, self.ob2),
  )
}

///|
/// Converts XYB samples to (scaled) linear mixed LMS samples, in place.
///
/// `ob` is the opsin bias. Panics if the channel lengths differ.
fn xyb_run(
  x : FixedArray[Float],
  y : FixedArray[Float],
  b : FixedArray[Float],
  ob : FixedArray[Float],
  intensity_target : Float,
  start~ : Int32 = 0,
  len~ : Int32 = x.length() - start,
) -> Unit {
  let itscale = (255.0 : Float) / intensity_target
  if x.length() != y.length() || y.length() != b.length() {
    abort("Grid size mismatch")
  }
  let bias = XybBias::new(ob)
  for i in start..<(start + len) {
    let MixedLms(l, m, s) = bias.mixed_lms(x[i], y[i], b[i])
    x[i] = l * itscale
    y[i] = m * itscale
    b[i] = s * itscale
  }
}
