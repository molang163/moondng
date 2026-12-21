///|
test "strip order, unsigned samples above 32767, partial last strip and raw export" {
  let expected : Array[UInt16] = [
    0, 1, 255, 256, 1023, 1024, 4095, 4096, 16383, 16384, 32767, 32768, 60000, 65534,
    65535, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
  ]
  for be in [true, false] {
    let data = container_fixture(be~).to_array()
    for i, v in expected {
      let addr = if i < 18 { 664 + i * 2 } else { 640 + (i - 18) * 2 }
      let lo = if be { addr + 1 } else { addr }
      let hi = if be { addr } else { addr + 1 }
      data[lo] = v.to_byte()
      data[hi] = (v.to_int() >> 8).to_byte()
    }
    let raw = decode(Bytes::from_array(data))
    let exported = raw.to_le_bytes()
    assert_eq(raw.samples.length(), 30)
    assert_eq(exported.length(), 60)
    for i, v in expected {
      assert_eq(raw.samples[i], v)
      let actual = exported[2 * i].to_int() + 256 * exported[2 * i + 1].to_int()
      assert_eq(actual, v.to_int())
    }
  }
}
