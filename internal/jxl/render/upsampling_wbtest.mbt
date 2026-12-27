///|
test "upsampling mirrors a single input row or column into the entire border" {
  for (w, h) in [(1, 1), (3, 1), (1, 3)] {
    let stride = w + 4
    let buf = FixedArray::make(stride * (h + 4), 0.0F)
    for y in 0..<h {
      for x in 0..<w {
        buf[(y + 2) * stride + x + 2] = Float::from_int(1 + x + y)
      }
    }
    upsampling_mirror_edges_padding(buf, stride, h, 2)
    let expected : FixedArray[Float] = [2, 1, 1, 2, 3, 3, 2]
    for y in 0..<(h + 4) {
      for x in 0..<stride {
        let v = if w == 3 {
          expected[x]
        } else if h == 3 {
          expected[y]
        } else {
          1.0F
        }
        assert_eq(buf[y * stride + x], v)
      }
    }
  }
}
