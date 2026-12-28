// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn icc_fixture(
  space : Bytes,
  key : Bytes,
  payload : Bytes,
  version~ : Int32 = 4,
  offset~ : Int32 = 144,
) -> Array[Int32] {
  let padding = (4 - payload.length() % 4) % 4
  let header = opcode_words([144 + payload.length() + padding, 0, version << 24]) +
    b"scnr" +
    space +
    b"XYZ " +
    Bytes::make(12, 0) +
    b"acsp" +
    Bytes::make(88, 0)
  let data = header +
    opcode_words([1]) +
    key +
    opcode_words([offset, payload.length()]) +
    payload +
    Bytes::make(padding, 0)
  data.to_array().map(b => b.to_int())
}

///|
test "ICC is always big-endian, with separate as-shot and current matrices" {
  let curve = b"curv" + opcode_words([0, 1]) + b"\x02\x00"
  let gray = icc_fixture(b"GRAY", b"kTRC", curve)
  for be in [false, true] {
    let (root, _, _) = raw_ifds(
      container_fixture(be~, root_extra={
        50831: (7, gray),
        50832: (10, [1, 2]),
        50833: (7, gray),
      }),
    )
    let shot = root.icc_profile(50831, 1).unwrap()
    let current = root.icc_profile(50833, 1).unwrap()
    assert_eq(shot.info.pre_matrix, [0.5])
    assert_eq(current.info.pre_matrix, [])
    assert_eq(shot.apply([0.5, 0.0, 0.0]).tuple(), (0.0625, 0.0625, 0.0625))
    assert_eq(current.apply([0.5]).tuple(), (0.25, 0.25, 0.25))
    assert_eq(shot.apply([3.0]).tuple(), (1.0, 1.0, 1.0))
  }
}

///|
test "ICC B-only mAB accepts a 3 by N camera projection and preserves D50" {
  let curve = b"curv" + opcode_words([0, 0])
  let table = b"mAB " +
    opcode_words([0, 0x03030000, 32, 0, 0, 0, 0]) +
    curve.repeat(3)
  let rgb = icc_fixture(b"RGB ", b"A2B0", table)
  let pre = [
    1, 1, 0, 1, 0, 1, 0, 1, 0, 1, 1, 2, 0, 1, 1, 2, 0, 1, 0, 1, 1, 1, 0, 1,
  ]
  let (root, _, _) = raw_ifds(
    container_fixture(root_extra={ 50833: (7, rgb), 50834: (10, pre) }),
  )
  let current = root.icc_profile(50833, 4).unwrap()
  let k = 32768.0 / 65535.0
  let RGB(r, g, b) = current.apply([0.9642 * k, 0.5 * k, 0.8249 * k, 1.5 * k])
  check_rgb([r, g, b], [1.0, 1.0, 1.0])
  assert_true(root.icc_profile(50831, 4) is None)
  pre[2] = 1
  pre[3] = 0
  let (broken, _, _) = raw_ifds(
    container_fixture(root_extra={ 50833: (7, rgb), 50834: (10, pre) }),
  )
  let issues = []
  let repaired = broken.embedded_icc(4, [], issues)
  assert_eq(repaired.current.unwrap().info.pre_matrix, current.info.pre_matrix)
  assert_true(issues.any(i => i.field == "CurrentPreProfileMatrix"))
}

///|
test "a broken as-shot ICC is unavailable on request but does not block a standard decode" {
  for be in [true, false] {
    let data = container_fixture(be~, root_extra={ 50831: (7, [1, 2, 3]) })
    let raw = decode(data)
    assert_eq(raw.to_le_bytes(), decode(container_fixture(be~)).to_le_bytes())
    assert_true(raw.meta.as_shot_icc is None)
    assert_eq(raw.meta.icc_warnings.length(), 1)
    assert_true(
      raw.meta.compatibility.issues.any(i => i.field == "AsShotICCProfile"),
    )
    assert_true(
      (Ok(raw.develop(icc=AsShot)) catch { e => Err(e) }) is Err(Unsupported(_)),
    )
  }
}

///|
test "ICC rejects out-of-bounds records, incomplete curves and invalid CLUT dimensions" {
  let trc = b"curv" + opcode_words([0, 0])
  fn read(data : Array[Int32], planes : Int32) -> IccProfile? raise DngError {
    let (root, _, _) = raw_ifds(
      container_fixture(root_extra={ 50831: (7, data) }),
    )
    root.icc_profile(50831, planes)
  }
  for
    data in [
      [1, 2, 3],
      icc_fixture(b"GRAY", b"kTRC", trc, offset=0x7ffffffc),
      icc_fixture(b"GRAY", b"kTRC", b"curv" + opcode_words([0, -1])),
      icc_fixture(b"GRAY", b"kTRC", b"curv" + opcode_words([0, 1])),
      icc_fixture(b"GRAY", b"kTRC", b"para" + opcode_words([0, 4 << 16])),
      icc_fixture(
        b"GRAY",
        b"A2B0",
        b"mAB " + opcode_words([0, 0x01030000, 32, 0, 0, 0, 0]) + trc,
      ),
    ] {
    assert_true((Ok(read(data, 1)) catch { e => Err(e) }) is Err(Invalid(_)))
  }
  let gray = icc_fixture(b"GRAY", b"kTRC", trc)
  assert_true((Ok(read(gray, 3)) catch { e => Err(e) }) is Err(Invalid(_)))
  let newer = icc_fixture(b"GRAY", b"kTRC", trc, version=5)
  assert_true((Ok(read(newer, 1)) catch { e => Err(e) }) is Err(Unsupported(_)))
  for dims in [[1], [2, 2, 3], Array::make(15, 255)] {
    assert_true(
      (Ok(icc_grid(Bytes::make(24, 0)[:], dims, 1)) catch { e => Err(e) })
      is Err(Invalid(_)),
    )
  }
}

///|
test "ICC curves may share an entire data record but may not overlap partially" {
  fn tags(at : Int32) -> Bytes {
    opcode_words([172]) +
    Bytes::make(32, 0) +
    b"acsp" +
    Bytes::make(88, 0) +
    opcode_words([2]) +
    b"rTRC" +
    opcode_words([156, 12]) +
    b"gTRC" +
    opcode_words([at, 12]) +
    b"curv" +
    opcode_words([0, 0, 0])
  }
  assert_eq(icc_tags(tags(156)[:]).length(), 2)
  assert_true(
    (Ok(icc_tags(tags(160)[:])) catch { e => Err(e) }) is Err(Invalid(_)),
  )
}
