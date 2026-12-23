// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "CFA codes use active coordinates and plane order is independent of the tile" {
  let meta = inspect_dng(container_fixture(extra={ 50710: (1, [2, 1, 0]) }))
  assert_eq(meta.cfa_plane_color, [2, 1, 0])
  assert_eq(meta.bayer, GBRG)
  assert_eq(meta.camera.profile1.calibration, [
    1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 2.0,
  ])
  assert_eq(meta.color_at(0, 0), Some(1))
  assert_eq(meta.color_at(0, 1), Some(0))
  assert_eq(meta.color_at(5, 0), None)
  for extra in [{ 50711: (3, [2]) }, { 33422: (1, [0, 0, 1, 2]) }] {
    let raw = decode(container_fixture(extra~))
    assert_eq(raw.meta.bayer, OtherCFA)
    assert_eq(raw.sensor_plane().length(), 20)
    ignore(raw.develop(stage=Demosaic))
    assert_true(
      (Ok(raw.develop(stage=Demosaic, algorithm=AHD)) catch { e => Err(e) })
      is Err(InvalidOption(_)),
    )
  }
  for
    extra in [
      { 50710: (1, [1, 1, 2]) },
      { 50711: (3, [10]) },
      { 33422: (1, [0, 0, 0, 2]) },
      { 33421: (3, [2, 0]) },
      { 33422: (1, [0, 1, 2, 3]) },
    ] {
    assert_true(container_error(container_fixture(extra~)) is Invalid(_))
  }
  assert_true(
    container_error(
      container_fixture(root_extra={ 50706: (1, [1, 2, 0, 0]) }, extra={
        50711: (3, [6]),
      }),
    )
    is Invalid(_),
  )
}

///|
test "stagger phases are one-based and each direction has its own physical position" {
  for
    i, shift in [
      (0, 0),
      (0, 1),
      (0, -1),
      (1, 0),
      (-1, 0),
      (-1, -1),
      (1, -1),
      (-1, 1),
      (1, 1),
    ] {
    assert_eq(site_shift(i + 1, 1, 1), shift)
    assert_eq(site_shift(i + 1, 0, 0), (0, 0))
  }
}

///|
test "all translations of X-Trans retain measured values, including tiny boundaries" {
  let pattern = [
    0, 1, 0, 2, 1, 2, 1, 2, 1, 1, 0, 1, 1, 0, 1, 1, 2, 1, 2, 1, 2, 0, 1, 0, 1, 0,
    1, 1, 2, 1, 1, 2, 1, 1, 0, 1,
  ]
  for dy in 0..<6 {
    for dx in 0..<6 {
      let shifted = Array::makei(36, i => {
        pattern[(i / 6 + dy) % 6 * 6 + (i % 6 + dx) % 6]
      })
      let raw = decode(
        container_fixture(extra={
          33421: (3, [6, 6]),
          33422: (1, shifted),
          50714: (3, [0, 0]),
          50717: (3, [100]),
        }),
      )
      assert_eq(raw.meta.bayer, XTrans)
      for y in 0..<4 {
        for x in 0..<5 {
          raw.samples[(y + 1) * 6 + x + 1] = (20 * (1 + shifted[y * 6 + x])).to_uint16()
        }
      }
      let image = raw.develop(stage=Demosaic, tone=Linear)
      for i, v in image.pixels {
        assert_eq(v.to_int(), (i % 3 + 1) * 51)
      }
    }
  }
}

///|
test "a sparse odd CFA period still uses only real neighbors" {
  let raw = decode(
    container_fixture(extra={
      33421: (3, [3, 3]),
      33422: (1, [0, 1, 1, 1, 1, 1, 1, 1, 2]),
      50711: (3, [9]),
      50714: (3, [0, 0]),
      50717: (3, [100]),
    }),
  )
  raw.samples.fill(60)
  let image = raw.develop(stage=Demosaic, tone=Linear)
  assert_true(image.pixels.iter().all(b => b == 153))
  let missing = decode(
    container_fixture(extra={ 33421: (3, [5, 1]), 33422: (1, [0, 1, 1, 1, 2]) }),
  )
  assert_true(
    (Ok(missing.develop(stage=Demosaic)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
}
