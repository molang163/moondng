// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn illuminant_payload(
  kind : Int32,
  words : Array[Int32],
  be~ : Bool = false,
) -> (Int32, Array[Int32]) {
  let data = Array::make(2 + 4 * words.length(), b'\x00')
  store_tiff_uint(data, 0, kind, 2, !be)
  for i, v in words {
    store_tiff_uint(data, 2 + 4 * i, v, 4, !be)
  }
  (7, data.map(v => v.to_int()))
}

///|
test "IlluminantData uses the selected slot and TIFF byte order" {
  for be in [false, true] {
    // IlluminantData3 is the x-y pair from raw.pixls.us #7751.
    let (root, _, _) = raw_ifds(
      container_fixture(be~, root_extra={
        52533: illuminant_payload(0, [45, 100, 40, 100], be~),
        52534: illuminant_payload(0, [32, 100, 32, 100], be~),
        52535: illuminant_payload(
          0,
          [345794328, 1073741824, 350733538, 1073741824],
          be~,
        ),
      }),
    )
    assert_eq(root.illuminant_xy(1, 255), [0.45, 0.40])
    assert_eq(root.illuminant_xy(2, 255), [0.32, 0.32])
    assert_eq(root.illuminant_xy(3, 255), [
      345794328.0 / 1073741824.0,
      350733538.0 / 1073741824.0,
    ])
    assert_eq(root.illuminant_xy(3, 21), [])
  }
}

///|
test "IlluminantData integrates linear segments and extends both endpoints" {
  // dng_validate 1.7.1 prints six decimal places for spectrum-derived xy.
  let full = [48, 360, 1, 10, 1]
  for i in 0..<48 {
    full.push(i)
    full.push(1)
  }
  for be in [false, true] {
    for
      (words, x, y) in [
        (full, 0.418478, 0.395628),
        ([2, 450, 1, 150, 1, 10, 1, 100, 1], 0.462897, 0.436994),
        ([2, 450, 1, 150, 1, 100, 1, 10, 1], 0.197624, 0.224755),
        ([2, 450, 1, 150, 1, 1, 1, 1, 1], 0.333333, 0.333333),
        ([4, 1893, 4, 95, 2, 10, 1, 30, 1, 2, 1, 20, 1], 0.336011, 0.380704),
      ] {
      let (root, _, _) = raw_ifds(
        container_fixture(be~, root_extra={
          52535: illuminant_payload(1, words, be~),
        }),
      )
      let xy = root.illuminant_xy(3, 255)
      assert_true((xy[0] - x).abs() < 0.0000005)
      assert_true((xy[1] - y).abs() < 0.0000005)
    }
  }
}

///|
test "IlluminantData is required and validated only for Other" {
  let (empty, _, _) = raw_ifds(container_fixture())
  assert_true(
    (Ok(empty.illuminant_xy(2, 255)) catch { e => Err(e) }) is Err(Invalid(_)),
  )
  for
    field in [
      (1, [0, 0]),
      (7, [0]),
      illuminant_payload(2, []),
      illuminant_payload(0, [1, 3]),
      illuminant_payload(0, [1, 0, 1, 3]),
      illuminant_payload(0, [1, 2, 1, 2]),
      illuminant_payload(1, [2]),
      illuminant_payload(1, [1, 360, 1, 10, 1, 2, 1]),
      // Multiplying this count by eight would wrap to 16 in 32 bits.
      illuminant_payload(1, [536870914, 360, 1, 10, 1, 2, 1, 3, 1]),
      illuminant_payload(1, [2, 360, 1, 0, 1, 2, 1, 3, 1]),
      illuminant_payload(1, [2, 360, 1, 10, 1, 2, 1, 3, 0]),
      illuminant_payload(1, [2, 360, 1, 10, 1, 0, 1, 0, 1]),
    ] {
    let (root, _, _) = raw_ifds(container_fixture(root_extra={ 52534: field }))
    assert_eq(root.illuminant_xy(2, 17), [])
    assert_true(
      (Ok(root.illuminant_xy(2, 255)) catch { e => Err(e) }) is Err(Invalid(_)),
    )
  }
}
