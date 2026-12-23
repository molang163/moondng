///|
test "black pattern is active-relative and its maximum sets the common scale" {
  let raw = decode(
    container_fixture(extra={
      50713: (3, [2, 2]),
      50714: (3, [10, 20, 30, 40]),
      50717: (3, [140]),
    }),
  )
  // Active (0,0) is sensor (1,1). The surrounding margins stay unused.
  raw.samples[7] = 60
  raw.samples[8] = 70
  raw.samples[13] = 80
  raw.samples[14] = 90
  raw.samples[9] = 1
  raw.samples[10] = 65535
  let plane = raw.linearize()
  assert_eq(plane.width, 5)
  assert_eq(plane.height, 4)
  for i in [0, 1, 5, 6] {
    assert_eq(plane.values[i], 0.5)
  }
  assert_eq(plane.values[2], 0.0)
  assert_eq(plane.values[3], 1.0)
  let balanced = raw.linearize(gains=[4.0, 1.0, 3.0])
  assert_eq(balanced.values[0], 0.5)
  assert_eq(balanced.values[1], 1.5)
  assert_eq(balanced.values[5], 2.0)
  assert_eq(balanced.values[6], 0.5)
  assert_eq(balanced.values[3], 3.0)
  assert_eq(raw.samples[7].to_int(), 60)
  for gains in [[1.0], [1.0, -1.0, 2.0]] {
    assert_true(
      (Ok(raw.linearize(gains~)) catch { e => Err(e) }) is Err(InvalidOption(_)),
    )
  }
}

///|
test "constant RGB fields reconstruct exactly including tiny and odd edges" {
  for pattern in [Bayer::RGGB, GRBG, GBRG, BGGR] {
    for (w, h) in [(2, 2), (3, 2), (5, 7)] {
      let values = FixedArray::makei(w * h, i => {
        [0.25, 0.5, 0.75][pattern.channel(i % w, i / w)]
      })
      let m = Mosaic::{ width: w, height: h, bayer: pattern, values, }
      for y in 0..<h {
        for x in 0..<w {
          assert_eq(m.bilinear(x, y), Some((0.25, 0.5, 0.75)))
        }
      }
      assert_true(m.bilinear(-1, 0) is None)
      assert_true(m.bilinear(0, h) is None)
    }
  }
}

///|
test "bilinear preserves measured sites and weights real neighbors at the edge" {
  let m = Mosaic::{
    width: 4,
    height: 3,
    bayer: RGGB,
    values: [10.0, 8.0, 20.0, 4.0, 2.0, 16.0, 3.0, 32.0, 40.0, 7.0, 50.0, 5.0],
  }
  assert_eq(m.bilinear(0, 0), Some((10.0, 5.0, 16.0)))
  assert_eq(m.bilinear(2, 0), Some((20.0, 5.0, 24.0)))
  assert_eq(m.bilinear(1, 1), Some((30.0, 5.0, 16.0)))
  assert_eq(m.bilinear(2, 1), Some((35.0, 3.0, 24.0)))
  assert_eq(m.bilinear(1, 0), Some((15.0, 8.0, 16.0)))
}

///|
test "black deltas combine only at reachable row and column phases" {
  let raw = decode(
    container_fixture(extra={
      50713: (3, [3, 2]),
      50714: (3, [8, 15, 1, 2, 3, 4]),
      50715: (10, [-6, 1, -8, 1, -1, 1, -20, 1, -3, 1]),
      50716: (10, [-9, 1, -7, 1, 12, 1, -2, 1]),
      50717: (3, [114]),
    }),
  )
  // max(8-1-2, 15-8-2, 1-1-7, 2-8-7, 3-1+12, 4-8+12) = 14.
  assert_eq(raw.meta.black_max, [14.0])
  assert_eq(raw.meta.black_at(0, 0), Some(-7.0))
  assert_eq(raw.meta.black_at(2, 2), Some(14.0))
  assert_eq(raw.meta.black_at(1, 3), Some(5.0))
  assert_eq(raw.meta.black_at(0, 4), None)
  assert_eq(raw.meta.black_at(1, 1, sample=1), None)
  raw.samples[7] = 43
  let mosaic = raw.linearize()
  assert_eq(mosaic.values[0], 0.5)
}

///|
test "singleton BlackLevelRepeatDim requires a single explicit level" {
  let meta = inspect_dng(
    container_fixture(extra={ 50713: (3, [1]), 50714: (4, [64]) }),
  )
  assert_eq(meta.black_repeat_dim, [1, 1])
  assert_eq(meta.black, [64.0, 64.0, 64.0, 64.0])
  for
    extra in [
      { 50713: (3, [1]) },
      { 50713: (3, [2]), 50714: (4, [64]) },
      { 50713: (3, [0, 1]) },
      { 50715: (10, [1, 1]) },
      { 50716: (10, [1, 1, 1, 1, 1, 0, 1, 1]) },
      { 50715: (10, [0, 1, 0, 1, 0, 1, 1, 1, 0, 1]), 50717: (3, [33]) },
    ] {
    assert_true(container_error(container_fixture(extra~)) is Invalid(_))
  }
}
