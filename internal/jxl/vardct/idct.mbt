// The same even/odd split as dct(), specialized to the common inverse
// sizes. Unboxed stages avoid a scratch copy at each level. See lanes.mbt
// for the native and portable implementations of a lane.

///|
#valtype
priv struct Idct16(
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
)

///|
#valtype
priv struct Idct8(
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
  DctLane,
)

///|
#valtype
priv struct Idct4(DctLane, DctLane, DctLane, DctLane)

///|
#inline
fn idct4_values(
  i0 : DctLane,
  i1 : DctLane,
  i2 : DctLane,
  i3 : DctLane,
) -> Idct4 {
  let tmp0 = i1.scale(sqrt_2_f32)
  let tmp1 = i1 + i3
  let out0 = (tmp0 + tmp1).scale(0.5411961F)
  let out1 = (tmp0 - tmp1).scale(1.306563F)
  let sum02 = i0 + i2
  let sub02 = i0 - i2
  Idct4(sum02 + out0, sub02 + out1, sub02 - out1, sum02 - out0)
}

///|
#inline
fn idct8_values(
  v0 : DctLane,
  v1 : DctLane,
  v2 : DctLane,
  v3 : DctLane,
  v4 : DctLane,
  v5 : DctLane,
  v6 : DctLane,
  v7 : DctLane,
) -> Idct8 {
  let Idct4(a0, a1, a2, a3) = idct4_values(v0, v2, v4, v6)
  let Idct4(b0, b1, b2, b3) = idct4_values(
    v1.scale(sqrt_2_f32),
    v3 + v1,
    v5 + v3,
    v7 + v5,
  )
  let r0 = b0.scale(sec8.0)
  let r1 = b1.scale(sec8.1)
  let r2 = b2.scale(sec8.2)
  let r3 = b3.scale(sec8.3)
  Idct8(a0 + r0, a1 + r1, a2 + r2, a3 + r3, a3 - r3, a2 - r2, a1 - r1, a0 - r0)
}

///|
#inline
fn idct16_values(
  v0 : DctLane,
  v1 : DctLane,
  v2 : DctLane,
  v3 : DctLane,
  v4 : DctLane,
  v5 : DctLane,
  v6 : DctLane,
  v7 : DctLane,
  v8 : DctLane,
  v9 : DctLane,
  v10 : DctLane,
  v11 : DctLane,
  v12 : DctLane,
  v13 : DctLane,
  v14 : DctLane,
  v15 : DctLane,
) -> Idct16 {
  let Idct8(a0, a1, a2, a3, a4, a5, a6, a7) = idct8_values(
    v0, v2, v4, v6, v8, v10, v12, v14,
  )
  let Idct8(b0, b1, b2, b3, b4, b5, b6, b7) = idct8_values(
    v1.scale(sqrt_2_f32),
    v3 + v1,
    v5 + v3,
    v7 + v5,
    v9 + v7,
    v11 + v9,
    v13 + v11,
    v15 + v13,
  )
  let r0 = b0.scale(sec16.0)
  let r1 = b1.scale(sec16.1)
  let r2 = b2.scale(sec16.2)
  let r3 = b3.scale(sec16.3)
  let r4 = b4.scale(sec16.4)
  let r5 = b5.scale(sec16.5)
  let r6 = b6.scale(sec16.6)
  let r7 = b7.scale(sec16.7)
  Idct16(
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
fn idct32(
  io : FixedArray[Float],
  off : Int32,
  stride : Int32,
  pitch : Int32,
) -> Unit {
  let Idct16(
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
    DctLane::load(io, off, pitch),
    DctLane::load(io, off + 2 * stride, pitch),
    DctLane::load(io, off + 4 * stride, pitch),
    DctLane::load(io, off + 6 * stride, pitch),
    DctLane::load(io, off + 8 * stride, pitch),
    DctLane::load(io, off + 10 * stride, pitch),
    DctLane::load(io, off + 12 * stride, pitch),
    DctLane::load(io, off + 14 * stride, pitch),
    DctLane::load(io, off + 16 * stride, pitch),
    DctLane::load(io, off + 18 * stride, pitch),
    DctLane::load(io, off + 20 * stride, pitch),
    DctLane::load(io, off + 22 * stride, pitch),
    DctLane::load(io, off + 24 * stride, pitch),
    DctLane::load(io, off + 26 * stride, pitch),
    DctLane::load(io, off + 28 * stride, pitch),
    DctLane::load(io, off + 30 * stride, pitch),
  )
  let Idct16(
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
    DctLane::load(io, off + stride, pitch).scale(sqrt_2_f32),
    DctLane::load(io, off + 3 * stride, pitch) +
    DctLane::load(io, off + stride, pitch),
    DctLane::load(io, off + 5 * stride, pitch) +
    DctLane::load(io, off + 3 * stride, pitch),
    DctLane::load(io, off + 7 * stride, pitch) +
    DctLane::load(io, off + 5 * stride, pitch),
    DctLane::load(io, off + 9 * stride, pitch) +
    DctLane::load(io, off + 7 * stride, pitch),
    DctLane::load(io, off + 11 * stride, pitch) +
    DctLane::load(io, off + 9 * stride, pitch),
    DctLane::load(io, off + 13 * stride, pitch) +
    DctLane::load(io, off + 11 * stride, pitch),
    DctLane::load(io, off + 15 * stride, pitch) +
    DctLane::load(io, off + 13 * stride, pitch),
    DctLane::load(io, off + 17 * stride, pitch) +
    DctLane::load(io, off + 15 * stride, pitch),
    DctLane::load(io, off + 19 * stride, pitch) +
    DctLane::load(io, off + 17 * stride, pitch),
    DctLane::load(io, off + 21 * stride, pitch) +
    DctLane::load(io, off + 19 * stride, pitch),
    DctLane::load(io, off + 23 * stride, pitch) +
    DctLane::load(io, off + 21 * stride, pitch),
    DctLane::load(io, off + 25 * stride, pitch) +
    DctLane::load(io, off + 23 * stride, pitch),
    DctLane::load(io, off + 27 * stride, pitch) +
    DctLane::load(io, off + 25 * stride, pitch),
    DctLane::load(io, off + 29 * stride, pitch) +
    DctLane::load(io, off + 27 * stride, pitch),
    DctLane::load(io, off + 31 * stride, pitch) +
    DctLane::load(io, off + 29 * stride, pitch),
  )
  let r0 = b0.scale(sec32.0)
  let r1 = b1.scale(sec32.1)
  let r2 = b2.scale(sec32.2)
  let r3 = b3.scale(sec32.3)
  let r4 = b4.scale(sec32.4)
  let r5 = b5.scale(sec32.5)
  let r6 = b6.scale(sec32.6)
  let r7 = b7.scale(sec32.7)
  let r8 = b8.scale(sec32.8)
  let r9 = b9.scale(sec32.9)
  let r10 = b10.scale(sec32.10)
  let r11 = b11.scale(sec32.11)
  let r12 = b12.scale(sec32.12)
  let r13 = b13.scale(sec32.13)
  let r14 = b14.scale(sec32.14)
  let r15 = b15.scale(sec32.15)
  (a0 + r0).store(io, off, pitch)
  (a0 - r0).store(io, off + 31 * stride, pitch)
  (a1 + r1).store(io, off + stride, pitch)
  (a1 - r1).store(io, off + 30 * stride, pitch)
  (a2 + r2).store(io, off + 2 * stride, pitch)
  (a2 - r2).store(io, off + 29 * stride, pitch)
  (a3 + r3).store(io, off + 3 * stride, pitch)
  (a3 - r3).store(io, off + 28 * stride, pitch)
  (a4 + r4).store(io, off + 4 * stride, pitch)
  (a4 - r4).store(io, off + 27 * stride, pitch)
  (a5 + r5).store(io, off + 5 * stride, pitch)
  (a5 - r5).store(io, off + 26 * stride, pitch)
  (a6 + r6).store(io, off + 6 * stride, pitch)
  (a6 - r6).store(io, off + 25 * stride, pitch)
  (a7 + r7).store(io, off + 7 * stride, pitch)
  (a7 - r7).store(io, off + 24 * stride, pitch)
  (a8 + r8).store(io, off + 8 * stride, pitch)
  (a8 - r8).store(io, off + 23 * stride, pitch)
  (a9 + r9).store(io, off + 9 * stride, pitch)
  (a9 - r9).store(io, off + 22 * stride, pitch)
  (a10 + r10).store(io, off + 10 * stride, pitch)
  (a10 - r10).store(io, off + 21 * stride, pitch)
  (a11 + r11).store(io, off + 11 * stride, pitch)
  (a11 - r11).store(io, off + 20 * stride, pitch)
  (a12 + r12).store(io, off + 12 * stride, pitch)
  (a12 - r12).store(io, off + 19 * stride, pitch)
  (a13 + r13).store(io, off + 13 * stride, pitch)
  (a13 - r13).store(io, off + 18 * stride, pitch)
  (a14 + r14).store(io, off + 14 * stride, pitch)
  (a14 - r14).store(io, off + 17 * stride, pitch)
  (a15 + r15).store(io, off + 15 * stride, pitch)
  (a15 - r15).store(io, off + 16 * stride, pitch)
}

///|
#borrow(io)
fn idct8(
  io : FixedArray[Float],
  off : Int32,
  stride : Int32,
  pitch : Int32,
) -> Unit {
  let Idct8(v0, v1, v2, v3, v4, v5, v6, v7) = idct8_values(
    DctLane::load(io, off, pitch),
    DctLane::load(io, off + stride, pitch),
    DctLane::load(io, off + 2 * stride, pitch),
    DctLane::load(io, off + 3 * stride, pitch),
    DctLane::load(io, off + 4 * stride, pitch),
    DctLane::load(io, off + 5 * stride, pitch),
    DctLane::load(io, off + 6 * stride, pitch),
    DctLane::load(io, off + 7 * stride, pitch),
  )
  v0.store(io, off, pitch)
  v1.store(io, off + stride, pitch)
  v2.store(io, off + 2 * stride, pitch)
  v3.store(io, off + 3 * stride, pitch)
  v4.store(io, off + 4 * stride, pitch)
  v5.store(io, off + 5 * stride, pitch)
  v6.store(io, off + 6 * stride, pitch)
  v7.store(io, off + 7 * stride, pitch)
}

///|
#borrow(io)
fn idct16(
  io : FixedArray[Float],
  off : Int32,
  stride : Int32,
  pitch : Int32,
) -> Unit {
  let Idct16(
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
    DctLane::load(io, off, pitch),
    DctLane::load(io, off + stride, pitch),
    DctLane::load(io, off + 2 * stride, pitch),
    DctLane::load(io, off + 3 * stride, pitch),
    DctLane::load(io, off + 4 * stride, pitch),
    DctLane::load(io, off + 5 * stride, pitch),
    DctLane::load(io, off + 6 * stride, pitch),
    DctLane::load(io, off + 7 * stride, pitch),
    DctLane::load(io, off + 8 * stride, pitch),
    DctLane::load(io, off + 9 * stride, pitch),
    DctLane::load(io, off + 10 * stride, pitch),
    DctLane::load(io, off + 11 * stride, pitch),
    DctLane::load(io, off + 12 * stride, pitch),
    DctLane::load(io, off + 13 * stride, pitch),
    DctLane::load(io, off + 14 * stride, pitch),
    DctLane::load(io, off + 15 * stride, pitch),
  )
  v0.store(io, off, pitch)
  v1.store(io, off + stride, pitch)
  v2.store(io, off + 2 * stride, pitch)
  v3.store(io, off + 3 * stride, pitch)
  v4.store(io, off + 4 * stride, pitch)
  v5.store(io, off + 5 * stride, pitch)
  v6.store(io, off + 6 * stride, pitch)
  v7.store(io, off + 7 * stride, pitch)
  v8.store(io, off + 8 * stride, pitch)
  v9.store(io, off + 9 * stride, pitch)
  v10.store(io, off + 10 * stride, pitch)
  v11.store(io, off + 11 * stride, pitch)
  v12.store(io, off + 12 * stride, pitch)
  v13.store(io, off + 13 * stride, pitch)
  v14.store(io, off + 14 * stride, pitch)
  v15.store(io, off + 15 * stride, pitch)
}
