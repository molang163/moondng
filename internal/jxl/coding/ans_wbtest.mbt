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
