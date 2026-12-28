///|
test "ANS reads the hybrid payload even without renormalizing" {
  // Unary distributions for 0 and 9, each with 32 buckets. Use the last
  // bucket in each. Neither distribution changes the state.
  let hist = AnsHistogram::parse(@bitstream.Bitstream::new(b"\xe9\x02"), 2, 5)
  assert_eq(hist.single_symbols[0], 0)
  assert_eq(hist.single_symbols[1], 9)
  let ans : AnsCoder = { dist: hist, state: 0x130fff, initial: false, }
  let config : IntegerConfig = {
    split_exponent: 0,
    split: 1,
    msb_in_token: 0,
    lsb_in_token: 0,
  }
  let decoder : DecoderInner = {
    clusters: [0, 1],
    configs: [config, config],
    code: Ans(ans),
  }
  let bs = @bitstream.Bitstream::new(b"\x37\xfb")
  assert_eq(decoder.read_varint_with_multiplier_clustered(bs, 0), 0U)
  assert_eq(decoder.read_varint_with_multiplier_clustered(bs, 1), 0x137U)
  assert_eq(decoder.read_varint_with_multiplier_clustered(bs, 1), 0x1fbU)
  assert_eq(ans.state, 0x130fffU)
  assert_eq(bs.num_read_bits(), 16)
  let short : Result[UInt32, @bitstream.JxlError] = Ok(
    decoder.read_varint_with_multiplier_clustered(bs, 1),
  ) catch {
    e => Err(e)
  }
  assert_true(short is Err(@bitstream.Eof))
}

///|
test "ANS renormalization consumes a full 16-bit word or reports EOF" {
  // Symbols 0 and 1 both have frequency 2048. Decoding 0 halves 0x10000.
  let hist = AnsHistogram::parse(
    @bitstream.Bitstream::new(b"\x0b\x00\x04"),
    1,
    5,
  )
  let ans : AnsCoder = { dist: hist, state: 0, initial: true, }
  let config : IntegerConfig = {
    split_exponent: 1,
    split: 2,
    msb_in_token: 0,
    lsb_in_token: 0,
  }
  let decoder : Decoder = {
    lz77: Disabled,
    inner: { clusters: [0], configs: [config], code: Ans(ans), },
  }
  let bs = @bitstream.Bitstream::new(b"\x00\x00\x01\x00\xcd\xab")
  decoder.begin(bs)
  assert_eq(decoder.read_varint_with_multiplier_clustered(bs, 0, 0), 0U)
  assert_eq(ans.state, 0x8000abcdU)
  assert_eq(bs.num_read_bits(), 48)
  let tail = @bitstream.Bitstream::new(b"\x00\x00\x01\x00\xcd")
  decoder.begin(tail)
  let short : Result[UInt32, @bitstream.JxlError] = Ok(
    decoder.read_varint_with_multiplier_clustered(tail, 0, 0),
  ) catch {
    e => Err(e)
  }
  assert_true(short is Err(@bitstream.Eof))
}
