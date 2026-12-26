///|
test "single-pass chroma matches the dense operation for sparse X, Y and B" {
  let planes = FixedArray::makei(3, _ => {
    @grid.Grid::new(8, 2, 0.0F).as_subgrid()
  })
  let k = HfCorrelation(-0.25, 1.375)
  for row in 0..<2 {
    for mask in 0..<8 {
      let value = if row == 0 {
        1.875F
      } else {
        Float::reinterpret_from_int(0x80000000)
      }
      let x = if (mask & 1) != 0 { value } else { 0.0F }
      let y = if (mask & 2) != 0 { value } else { 0.0F }
      let b = if (mask & 4) != 0 { value } else { 0.0F }
      if (mask & 2) != 0 {
        k.write(planes, 1, mask, row, y)
      }
      if (mask & 1) != 0 {
        k.write(planes, 0, mask, row, x)
      }
      if (mask & 4) != 0 {
        k.write(planes, 2, mask, row, b)
      }
      let expected = [x + k.0 * y, y, b + k.1 * y]
      for c in 0..<3 {
        assert_eq(
          planes[c].get(mask, row).reinterpret_as_int(),
          expected[c].reinterpret_as_int(),
        )
      }
    }
  }
}
