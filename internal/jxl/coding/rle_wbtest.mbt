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
