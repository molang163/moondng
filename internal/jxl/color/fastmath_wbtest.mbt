///|
test "inverse XYB fused multiply-add rounds once at a binary32 midpoint" {
  // Both products land halfway between two Float values. A Double sum
  // loses the final term (2^-60), which decides which side to round to.
  let a = Float::reinterpret_from_uint(0x3f800001)
  let b = Float::reinterpret_from_uint(0x3f800003)
  let tiny = Float::reinterpret_from_uint(0x21800000)
  assert_eq(mul_add_f32(a, 1.5, 0.0).reinterpret_as_uint(), 0x3fc00002)
  assert_eq(mul_add_f32(a, 1.5, -tiny).reinterpret_as_uint(), 0x3fc00001)
  assert_eq(mul_add_f32(b, 1.5, tiny).reinterpret_as_uint(), 0x3fc00005)
  assert_eq(mul_add_f32(-a, 1.5, tiny).reinterpret_as_uint(), 0xbfc00001)
  assert_eq(mul_add_f32(-b, 1.5, -tiny).reinterpret_as_uint(), 0xbfc00005)
}
