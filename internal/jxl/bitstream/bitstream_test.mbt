///|
test "read bits lsb first" {
  let bs = @bitstream.Bitstream::new(
    b"\xb5\x01\xff\xff\xff\xff\xff\xff\xff\x7f",
  )
  assert_eq(bs.read_bits(1), 1)
  assert_eq(bs.read_bits(2), 2)
  assert_eq(bs.read_bits(5), 0x16)
  assert_eq(bs.read_bits(8), 1)
  assert_eq(bs.num_read_bits(), 16)
  assert_eq(bs.read_bits(32), 0xffffffff)
  bs.skip_bits(20)
  assert_eq(bs.read_bits(12), 0x7ff)
  let r : Result[UInt32, @bitstream.JxlError] = Ok(bs.read_bits(1)) catch {
    e => Err(e)
  }
  assert_true(r is Err(@bitstream.Eof))
}

///|
test "u32 and signed" {
  // selector 2 -> 2 + u(4); bits: 01 (sel=2 lsb first is 0b10) then 4 bits 0b0011
  let bs = @bitstream.Bitstream::new(b"\x0e")
  let v = bs.read_u32(
    @bitstream.c(0),
    @bitstream.c(1),
    @bitstream.cu(2, 4),
    @bitstream.cu(18, 6),
  )
  assert_eq(v, 5)
  assert_eq(@bitstream.unpack_signed(0), 0)
  assert_eq(@bitstream.unpack_signed(1), -1)
  assert_eq(@bitstream.unpack_signed(4), 2)
  assert_eq(@bitstream.unpack_signed(0xffffffff), -2147483648)
}

///|
test "f16" {
  let bs = @bitstream.Bitstream::new(b"\x00\x3c\x00\xc0")
  assert_eq(bs.read_f16_as_f32(), 1.0)
  assert_eq(bs.read_f16_as_f32(), -2.0)
}

///|
test "unaligned refills stay within the entropy group and preserve the last bits" {
  let data = b"\xff\xcc\x53\xd6\xaa\x1f\x21\xcb\x89\x12\x34\x56\x78\x9a\xbc\xde\xf0\x55\x49\x5a\xff\xff"
  for shift in 0..<8 {
    let bs = @bitstream.Bitstream::new_range(data, 1, 19)
    bs.skip_bits(shift)
    let mut bit = shift
    for n in [1, 16, 31, 32, 7, 15, 31] {
      let mut value = 0U
      for i in 0..<n {
        let index = bit + i
        value = value |
          (((data[1 + index / 8].to_uint() >> (index % 8)) & 1) << i)
      }
      assert_eq(bs.read_bits(n), value)
      bit += n
    }
    let left = 152 - bit
    assert_eq(bs.bits_left(), left)
    assert_eq(bs.peek_bits(32) >> left, 0)
    bs.skip_bits(left)
    let result : Result[UInt32, @bitstream.JxlError] = Ok(bs.read_bits(1)) catch {
      e => Err(e)
    }
    assert_true(result is Err(@bitstream.Eof))
  }
}
