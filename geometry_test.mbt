///|
test "four CFA patterns repeat from the active origin" {
  for pattern in [@moondng.Bayer::RGGB, GRBG, GBRG, BGGR] {
    let codes = ['R', 'G', 'B']
    let row = StringBuilder()
    for y in 2..<4 {
      for x in 4..<6 {
        row.write_char(codes[pattern.channel(x, y)])
      }
    }
    assert_eq(row.to_string(), Show::to_string(pattern))
  }
}

///|
test "all eight orientations on a non-square cropped image" {
  let crop : @moondng.Rect = { x: 5, y: 3, width: 3, height: 2, }
  let expected = [
    "abcdef", "cbafed", "fedcba", "defabc", "adbecf", "daebfc", "fcebda", "cfbead",
  ]
  for i, order in expected {
    guard crop.layout(i + 1) is Some(layout) else { fail("missing layout") }
    assert_eq(layout.width, if i < 4 { 3 } else { 2 })
    assert_eq(layout.height, if i < 4 { 2 } else { 3 })
    for y in 0..<2 {
      for x in 0..<3 {
        let dest = layout.origin + x * layout.step_x + y * layout.step_y
        assert_eq(order[dest], "abcdef"[y * 3 + x])
        assert_eq(
          crop.sensor_position(dest % layout.width, dest / layout.width, i + 1),
          Some((x + 5, y + 3)),
        )
      }
    }
  }
  assert_true(crop.sensor_position(2, 2, 6) is None)
  assert_true(crop.sensor_position(-1, 1, 1) is None)
  assert_true(crop.layout(9) is None)
  assert_true({ ..crop, width: 0x7fff_ffff, }.layout(1) is None)
}

///|
test "layout accepts the last complete row that fits a signed pixel index" {
  let crop : @moondng.Rect = { x: 0, y: 0, width: 0x3fff_ffff, height: 2, }
  guard crop.layout(3) is Some(layout) else { fail("valid area rejected") }
  assert_eq(layout.origin, 0x7fff_fffd)
  assert_true({ ..crop, width: crop.width + 1, }.layout(3) is None)
}
