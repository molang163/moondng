// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "CFA metadata accepts a 64x64 period and seven distinct colors" {
  fn fixture(rows : Int32, cols : Int32, colors : Int32) -> Bytes {
    container_fixture(root_omit=[50723], extra={
      33421: (3, [rows, cols]),
      33422: (1, Array::makei(rows * cols, i => i % colors)),
      50710: (1, Array::makei(colors, i => i)),
    })
  }
  let meta = inspect_dng(fixture(64, 64, 7))
  assert_eq(meta.cfa_repeat_dim, [64, 64])
  assert_eq(meta.cfa_plane_color, [0, 1, 2, 3, 4, 5, 6])
  assert_eq(meta.color_at(4, 2), Some(6))
  for data in [fixture(65, 1, 7), fixture(1, 65, 7)] {
    assert_true(
      container_error(data) is Unsupported("CFA period exceeds 64x64"),
    )
  }
  assert_true(
    container_error(fixture(2, 4, 8)) is Invalid("invalid CFAPlaneColor count"),
  )
}

///|
test "the million-entry BlackLevel limit counts all storage planes" {
  fn fixture(cols : Int32) -> Bytes {
    // Two 8-bit samples keep the strip sizes. Let BlackLevel default to zero.
    container_fixture(omit=[50714], extra={
      258: (3, [8, 8]),
      277: (3, [2]),
      50713: (3, [500, cols]),
    })
  }
  let meta = inspect_dng(fixture(1000))
  assert_eq(meta.black.length(), 1_000_000)
  assert_true(
    container_error(fixture(1001)) is Unsupported("too many BlackLevel entries"),
  )
}

///|
test "floating samples accept an empty LinearizationTable but reject a nonempty one" {
  let pixels = Bytes::make(60, 0)
  let empty = numeric_fixture(16, 3, pixels, extra={ 50712: (3, []) })
  assert_eq(inspect_dng(empty).linearization_entries, 0)
  let table = numeric_fixture(16, 3, pixels, extra={ 50712: (3, [0]) })
  guard container_error(table) is Unsupported(msg) else {
    fail("expected unsupported floating-point lookup")
  }
  assert_true(msg.contains("LinearizationTable"))
}

///|
test "ReductionMatrix3 selects the white channel at the third calibration white" {
  fn matrix(values : Array[Int32]) -> (Int32, Array[Int32]) {
    let data = []
    for v in values {
      data.push(v)
      data.push(1)
    }
    (10, data)
  }

  // RGBW measures X, Y, Z and X+Y+Z. At D50 use W, G, B instead of R, G, B.
  let color = matrix([1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 1, 1])
  let rgb = matrix([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0])
  let wgb = matrix([0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 1, 0])
  let m = inspect_dng(
    container_fixture(
      root_omit=[254, 262, 50723, 50730, 50931, 50932],
      root_extra={
        50706: (1, [1, 6, 0, 0]),
        50708: (2, [82, 71, 66, 87, 0]),
        50721: color,
        50722: color,
        50725: rgb,
        50726: rgb,
        50729: (5, [34567, 100000, 35850, 100000]),
        50778: (3, [17]),
        50779: (3, [21]),
        52529: (3, [23]),
        52531: color,
        52538: wgb,
      },
      extra={ 33422: (1, [0, 1, 2, 6]), 50710: (1, [0, 1, 2, 6]) },
    ),
  )
  let t = color_transform(m.camera)
  assert_eq(t.profile3_weight, 1.0)
  for row in 0..<3 {
    assert_eq(t.matrix[row * 4], 0.0)
  }
  assert_true(t.matrix[3] != 0.0)
}

///|
test "ProfileGroupName retains UTF-8 independently of ProfileName" {
  let m = inspect_dng(
    container_fixture(root_extra={
      50706: (1, [1, 7, 0, 0]),
      50936: (2, [83, 68, 82, 0]),
      52552: (1, [229, 164, 156, 230, 153, 175, 0]),
    }),
  )
  assert_eq(m.camera_profiles[0].name, "SDR")
  assert_eq(m.camera_profiles[0].group, "夜景")
}

///|
test "BYTE and LONG orientations apply to both the raw image and IFD 0 preview" {
  for be in [true, false] {
    for kind in [1, 4] {
      let raw = decode(container_fixture(be~, root_extra={ 274: (kind, [6]) }))
      assert_eq(raw.meta.orientation, 6)
      assert_eq(raw.meta.auxiliary[0].orientation, 6)
      let issues = raw.meta.compatibility.issues.filter(i => {
        i.field == "Orientation"
      })
      assert_eq(issues.length(), 1)
      assert_true(issues[0].message.contains("SHORT"))
      assert_eq(raw.to_le_bytes(), decode(container_fixture(be~)).to_le_bytes())
    }
  }
  for entry in [(1, [6, 7]), (1, [10]), (1, [255]), (7, [6])] {
    assert_true(
      container_error(container_fixture(root_extra={ 274: entry }))
      is Invalid(_),
    )
  }
}
