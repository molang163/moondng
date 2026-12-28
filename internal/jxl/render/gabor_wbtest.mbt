///|
test "Gabor interior keeps the scalar addition order across row tails" {
  let w0 = 0.11516953F
  let w1 = 0.06124859F
  let weight = 1.0F / (1.0F + w0 * 4.0F + w1 * 4.0F)
  for width in 3..<=17 {
    let stride = width + 2
    let buf = FixedArray::makei(3 * stride, i => {
      Float::from_int(i % 3 - 1) * (if i % 5 == 0 { 1.0e8F } else { 0.1F })
    })
    let out = FixedArray::make(stride, -2.0F)
    run_gabor_row_generic(
      buf,
      1,
      stride + 1,
      2 * stride + 1,
      out,
      1,
      width,
      w0,
      w1,
    )
    assert_eq(out[0], -2.0F)
    assert_eq(out[width + 1], -2.0F)
    for x in 2..<width {
      let c = x + stride
      let b = c + stride
      let side = buf[x] + buf[c - 1] + buf[c + 1] + buf[b]
      let diag = buf[x - 1] + buf[x + 1] + buf[b - 1] + buf[b + 1]
      let expected = (buf[c] + side * w0 + diag * w1) * weight
      assert_eq(out[x].reinterpret_as_int(), expected.reinterpret_as_int())
    }
  }
}

///|
test "Gabor with two scratch rows matches a full plane and leaves padding alone" {
  for width in [1, 2, 3, 6, 17] {
    for height in [1, 2, 3, 4, 7, 16] {
      let stride = width + 2
      let src = FixedArray::makei(stride * (height + 2), i => {
        Float::from_int(i * 71 % 101 - 50) * 0.125F
      })
      let view = @grid.SubGrid::from_buf(src, stride + 1, width, height, stride)
      let full = @grid.Grid::new(width, height, 0.0F)
      let pair = @grid.Grid::new(width, height.min(2), 0.0F)
      run_gabor_rows(view, full, 0.11516953F, 0.06124859F, in_place=false)
      run_gabor_rows(view, pair, 0.11516953F, 0.06124859F, in_place=true)
      for i, value in src {
        let x = i % stride - 1
        let y = i / stride - 1
        let expected = if x >= 0 && x < width && y >= 0 && y < height {
          full.buf[y * width + x]
        } else {
          Float::from_int(i * 71 % 101 - 50) * 0.125F
        }
        assert_eq(value.reinterpret_as_int(), expected.reinterpret_as_int())
      }
    }
  }
}
