// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "big-endian sequence and ImageStats records inside either TIFF byte order" {
  let id = b"sequence\x00Burst\x00\x00\x00\x00\x00\x02\x80\x00\x00\x00\xff"
  let half = 0x3f000000
  let one = 0x3f800000
  let words = [
    6, 5, 20, 1, half, 0, half, one, 77, 4, -1, 4, 12, half, 0, one, 1, 4, half,
    2, 20, 2, 0, -1082130432, one, 0x40000000, 3, 12, half, 0, half,
  ]
  for be in [false, true] {
    let m = inspect_dng(
      container_fixture(
        be~,
        root_extra={ 52548: (7, id.to_array().map(v => v.to_int())) },
        extra={
          52550: (7, opcode_words(words).to_array().map(v => v.to_int())),
        },
      ),
    )
    let seq = m.sequence.unwrap()
    assert_eq(seq.id, "sequence")
    assert_eq(seq.sequence_type, "Burst")
    assert_eq(seq.frame_info, "")
    assert_eq(seq.count, 0x80000000U)
    assert_eq(seq.index, 2U)
    assert_eq(seq.is_final, None)
    let stats = m.image_stats.unwrap()
    assert_eq(stats.weighted_average, Some(0.5))
    assert_eq(stats.weights, [0.5, 0.0, 0.5])
    assert_eq(stats.averages, [0.5, 0.0, 1.0])
    assert_eq(stats.weighted_samples[0].values, [-1.0])
    assert_eq(stats.weighted_samples[1].values, [2.0])
    assert_eq(stats.samples[0].position, 0.5)
    assert_eq(stats.samples[0].values, [0.0, 0.5, 1.0])
  }
  let empty = inspect_dng(container_fixture(extra={ 52550: (7, [0, 0, 0, 0]) })).image_stats.unwrap()
  assert_eq(empty.weighted_average, None)
  assert_eq(empty.samples.length(), 0)
}

///|
test "malformed record sizes, duplicate keys, bad floats and out-of-order samples" {
  for
    words in [
      [1],
      [1, 1, 4],
      [1, 1, 4, 0x7f800000],
      [1, 3, 4, 0],
      [0, 0],
      [2, 42, 0, 42, 0],
      [1, 2, 4, 0],
      [1, 5, 4, 1025],
      [1, 2, 20, 2, 0, 0, 0, 0],
      [1, 2, 12, 1, 0x40000000, 0],
      [1, 5, 12, 1, 0, 0],
      [2, 1, 4, 0, 1, 4, 0],
      [1, 99, -1],
    ] {
    let bytes = opcode_words(words).to_array().map(v => v.to_int())
    let data = container_fixture(extra={ 52550: (7, bytes) })
    let (_, dir, _) = raw_ifds(data)
    assert_true(
      (Ok(dir.image_stats(3)) catch { e => Err(e) }) is Err(Invalid(_)),
    )
    let m = decode(data).meta
    assert_true(m.image_stats is None)
    assert_true(m.compatibility.issues.any(i => i.field == "ImageStats"))
  }
  for
    bytes in [
      b"too\x00short\x00", b"12345678\x00A\x00\x00", b"12345678\x00\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xff",
      b"12345678\x00A\x00\x00\x00\x00\x00\x05\x00\x00\x00\x04\xff",
    ] {
    let data = container_fixture(root_extra={
      52548: (7, bytes.to_array().map(v => v.to_int())),
    })
    let (root, _, _) = raw_ifds(data)
    assert_true(
      (Ok(root.image_sequence()) catch { e => Err(e) }) is Err(Invalid(_)),
    )
    let m = decode(data).meta
    assert_true(m.sequence is None)
    assert_true(m.compatibility.issues.any(i => i.field == "ImageSequenceInfo"))
  }
}

///|
test "the last frame of a one-based image sequence can equal its count" {
  let last = b"12345678\x00Burst\x00\x00\x00\x00\x00\x04\x00\x00\x00\x04\x01"
  let m = inspect_dng(
    container_fixture(root_extra={
      52548: (7, last.to_array().map(v => v.to_int())),
    }),
  )
  let seq = m.sequence.unwrap()
  assert_eq(seq.index, 4U)
  assert_eq(seq.count, 4U)
  assert_eq(seq.is_final, Some(true))
}
