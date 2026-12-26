///|
test "prefix RLE consumes a whole literal, including second-level codes" {
  let sizes = FixedArray::make(225, 0)
  for i in 0..<10 {
    sizes[i] = i + 1
  }
  sizes[32] = 11
  sizes[224] = 11
  let histogram = PrefixHistogram::with_code_lengths(sizes)
  let config : IntegerConfig = {
    split_exponent: 0,
    split: 1,
    msb_in_token: 0,
    lsb_in_token: 0,
  }
  let decoder : DecoderRleMode = {
    inner: { clusters: [0], configs: [config], code: PrefixCode([histogram]), },
    min_symbol: 224,
    min_length: 7,
    len_config: config,
  }
  let table = decoder.literal_table(0)
  assert_eq(table.length(), 1024)
  for i in 0..<1024 {
    let input = Bytes::from_array([i.to_byte(), (i >> 8).to_byte(), 0, 0, 0, 0])
    let fast = @bitstream.Bitstream::new(input)
    let slow = @bitstream.Bitstream::new(input)
    let value = read_rle_literal(fast, table)
    let expected = decoder.read_varint_clustered_packed(slow, 0)
    if slow.num_read_bits() <= 10 {
      assert_eq(value.to_int64(), expected)
      assert_eq(fast.num_read_bits(), slow.num_read_bits())
    } else {
      assert_eq(value, -1)
      assert_eq(fast.num_read_bits(), 0)
      assert_eq(decoder.read_varint_clustered_packed(fast, 0), expected)
    }
  }
  // Ten bits are needed for this six-bit prefix and its four-bit payload.
  let truncated = @bitstream.Bitstream::new(b"\x1f")
  let incomplete : Result[Int32, @bitstream.JxlError] = Ok(
    read_rle_literal(truncated, table),
  ) catch {
    e => Err(e)
  }
  assert_true(incomplete is Err(@bitstream.Eof))
  // The final one-bit zero still works without a full table key.
  let last = @bitstream.Bitstream::new(b"\x00")
  last.skip_bits(7)
  assert_eq(read_rle_literal(last, table), 0)
  assert_eq(last.bits_left(), 0)
  // Ten one bits, zero, 31 one bits and six zeros (LSB first).
  let bs = @bitstream.Bitstream::new(b"\xff\xfb\xff\xff\xff\x03")
  assert_eq(decoder.read_varint_clustered_packed(bs, 0), 0xffffffffL)
  assert_eq(bs.num_read_bits(), 42)
  assert_eq(decoder.read_varint_clustered_packed(bs, 0), 0L)
  assert_eq(bs.num_read_bits(), 43)
  let bs = @bitstream.Bitstream::new(b"\xff\x07")
  assert_eq(decoder.read_varint_clustered_packed(bs, 0), -8L)
  assert_eq(bs.num_read_bits(), 11)
  let short = @bitstream.Bitstream::new(b"\xff\xfb\xff\xff\xff")
  let result : Result[Int64, @bitstream.JxlError] = Ok(
    decoder.read_varint_clustered_packed(short, 0),
  ) catch {
    e => Err(e)
  }
  assert_true(result is Err(@bitstream.Eof))
}
