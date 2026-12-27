// One inverse transform spans 1 or 4 neighboring rows or columns.
// Rows advance by one sample and lanes by the image stride. Columns
// exchange those increments. The butterfly and rounding order are shared.

///|
#cfg(target="native")
const DCT_LANES : Int32 = 4

///|
#cfg(target="native")
priv struct DctLane(V128)

///|
#cfg(target="native")
#warnings("-alert_experimental")
#inline
fn DctLane::scale(self : DctLane, f : Float) -> DctLane {
  DctLane(@simd.f32x4_mul(self.0, @simd.f32x4_splat(f)))
}

///|
#cfg(target="native")
#warnings("-alert_experimental")
#inline
#borrow(io)
fn DctLane::load(io : FixedArray[Float], i : Int32, pitch : Int32) -> DctLane {
  DctLane(
    @simd.f32x4_const(
      io.unsafe_get(i),
      io.unsafe_get(i + pitch),
      io.unsafe_get(i + 2 * pitch),
      io.unsafe_get(i + 3 * pitch),
    ),
  )
}

///|
#cfg(target="native")
#warnings("-alert_experimental")
#inline
#borrow(io)
fn DctLane::store(
  self : DctLane,
  io : FixedArray[Float],
  i : Int32,
  pitch : Int32,
) -> Unit {
  io.unsafe_set(i, @simd.f32x4_extract_lane(self.0, 0))
  io.unsafe_set(i + pitch, @simd.f32x4_extract_lane(self.0, 1))
  io.unsafe_set(i + 2 * pitch, @simd.f32x4_extract_lane(self.0, 2))
  io.unsafe_set(i + 3 * pitch, @simd.f32x4_extract_lane(self.0, 3))
}

///|
#cfg(target="native")
#warnings("-alert_experimental")
#inline
impl Add for DctLane with fn add(self, b) {
  DctLane(@simd.f32x4_add(self.0, b.0))
}

///|
#cfg(target="native")
#warnings("-alert_experimental")
#inline
impl Sub for DctLane with fn sub(self, b) {
  DctLane(@simd.f32x4_sub(self.0, b.0))
}

///|
#cfg(not(target="native"))
const DCT_LANES : Int32 = 1

///|
#cfg(not(target="native"))
priv struct DctLane(Float)

///|
#cfg(not(target="native"))
#inline
fn DctLane::scale(self : DctLane, f : Float) -> DctLane {
  DctLane(self.0 * f)
}

///|
#cfg(not(target="native"))
#inline
fn DctLane::load(io : FixedArray[Float], i : Int32, _pitch : Int32) -> DctLane {
  DctLane(io.unsafe_get(i))
}

///|
#cfg(not(target="native"))
#inline
fn DctLane::store(
  self : DctLane,
  io : FixedArray[Float],
  i : Int32,
  _pitch : Int32,
) -> Unit {
  io.unsafe_set(i, self.0)
}

///|
#cfg(not(target="native"))
#inline
impl Add for DctLane with fn add(self, b) {
  DctLane(self.0 + b.0)
}

///|
#cfg(not(target="native"))
#inline
impl Sub for DctLane with fn sub(self, b) {
  DctLane(self.0 - b.0)
}
