// SPDX-License-Identifier: Apache-2.0

///|
test "uneven strips share one zlib stream, including large incompressible rows" {
  let (w, h) = (513, 117)
  for bits in [8, 16] {
    let stride = w * 3 * (bits / 8)
    let mut seed = 42U
    let source = @buffer.Buffer(capacity=stride * h)
    for _ in 0..<(stride * h) {
      seed = seed * 1664525U + 1013904223U
      source.write_byte((seed >> 24).to_byte())
    }
    let pixels = source.to_bytes()
    let single = encode(w, h, bits, pixels, None, linear=false, srgb=true)
    let png = Writer::new(w, h, bits)
    let compressed = @buffer.Buffer()
    for (top, bottom) in [(0, 1), (1, 71), (71, h)] {
      let part = png.push(pixels[top * stride:bottom * stride].to_owned())
      let start = if top == 0 { 46 } else { 0 }
      let stop = part.length() - (if bottom == h { 12 } else { 0 })
      if top == 0 {
        assert_eq(part[:start].to_owned(), single[:start].to_owned())
      }
      if bottom == h {
        assert_eq(
          part[stop:].to_owned(),
          single[single.length() - 12:].to_owned(),
        )
      }
      if stop > start {
        assert_eq(part[start + 4:start + 8].to_owned(), b"IDAT")
        compressed.write_bytesview(part[start + 8:stop - 4])
      }
    }
    let rows = @zlib.decompress(compressed.to_bytes())
    assert_true(rows == filter_rows(w, bits, pixels, None))
  }
}
