// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Two interleaved RGB rows in reverse strip order. Different per-plane
// white levels, a horizontal black pattern and a rotated default crop.
fn linear_fixture(
  be~ : Bool = false,
  extra~ : Map[Int32, (Int32, Array[Int32])] = Map([]),
) -> Bytes {
  let tags = {
    256: (4, [3]),
    257: (4, [2]),
    258: (3, [16, 16, 16]),
    262: (3, [34892]),
    277: (3, [3]),
    278: (4, [1]),
    279: (4, [18, 18]),
    339: (3, [1, 1, 1]),
    50714: (3, [0, 1, 2, 4, 5, 6]),
    50717: (3, [104, 205, 406]),
    50719: (3, [1, 0]),
    50720: (3, [2, 2]),
  }
  for k, v in extra {
    tags[k] = v
  }
  let data = container_fixture(be~, omit=[33421, 33422, 50829], extra=tags).to_array()
  for
    i, v in [
      0, 0, 0, 54, 55, 406, 100, 1, 202, 42, 43, 44, 4, 205, 106, 65535, 101, 0,
    ] {
    let pos = (if i < 9 { 664 } else { 640 }) + 2 * (i % 9)
    data[if be { pos + 1 } else { pos }] = v.to_byte()
    data[if be { pos } else { pos + 1 }] = (v >> 8).to_byte()
  }
  Bytes::from_array(data)
}

///|
test "LinearRaw channels, black repeats, white levels, crop and rotation" {
  for be in [false, true] {
    let raw = decode(linear_fixture(be~))
    assert_eq(raw.meta.bayer, NoCFA)
    assert_eq(raw.meta.samples_per_pixel, 3)
    assert_eq(raw.meta.bayer.channel(1, 0), -1)
    assert_eq(raw.meta.white_levels, [104.0, 205.0, 406.0])
    assert_eq(raw.samples.length(), 18)
    assert_eq(raw.samples[15], 65535)
    assert_eq(raw.sample_at(2, 1), Some(65535))
    assert_eq(raw.sample_at(2, 1, plane=1), Some(101))
    assert_eq(raw.sample_at(2, 1, plane=2), Some(0))
    assert_true(raw.sample_at(2, 1, plane=3) is None)
    assert_true(raw.sample_at(2, 1, plane=-1) is None)
    assert_true(raw.sample_at(0x7fff_ffff, 1) is None)
    let bytes = raw.to_le_bytes()
    assert_eq(bytes[30:36].to_owned(), b"\xff\xff\x65\x00\x00\x00")
    let im = raw.develop(stage=Sensor, tone=Linear, bits=16)
    assert_eq(
      im.pixels,
      b"\x00\x00\xff\xff\x40\x00\x80\x00\x40\x00\xff\xff\xff\xff\x80\x00\x00\x00\xff\xff\x00\x00\x80\x00",
    )
    assert_eq(
      raw.develop(stage=Demosaic, tone=Linear, bits=16).pixels,
      im.pixels,
    )
    assert_eq(raw.to_le_bytes(), bytes)
  }
}

///|
test "LinearRaw preserves the sensor codes when applying a short LUT and rejects CFA-only controls" {
  let raw = decode(linear_fixture(extra={ 50712: (3, [0, 25, 50]) }))
  assert_eq(raw.to_le_bytes(linearized=true)[30], 50)
  assert_eq(raw.samples[15], 65535)
  let src = LinearSource::new(raw, [1.0, 2.0, 4.0], true)
  let (r, g, b) = src.pixel(2, 0)
  assert_true((r - 0.5).abs() < 1.0e-10)
  assert_true((g - 0.24).abs() < 1.0e-10)
  assert_true((b - 0.48).abs() < 1.0e-10)
  assert_true(
    (Ok(raw.linearize()) catch { e => Err(e) }) is Err(InvalidOption(_)),
  )
  for algorithm in [AHD, Malvar] {
    assert_true(
      (Ok(raw.develop(stage=Demosaic, algorithm~)) catch { e => Err(e) })
      is Err(InvalidOption(_)),
    )
  }
  assert_true(
    (Ok(raw.develop(stage=Sensor, highlights=true)) catch { e => Err(e) })
    is Err(InvalidOption(_)),
  )
}

///|
test "LinearRaw rejects mixed depths, planar formats, short strips and inconsistent per-channel levels" {
  for
    extra in [
      { 258: (3, [16, 16, 12]) },
      { 258: (3, [16]) },
      { 277: (3, [1]) },
      { 284: (3, [2]) },
      { 339: (3, [1, 3, 1]) },
      { 279: (4, [18, 16]) },
      { 50717: (3, [104, 205, 6]) },
      { 50714: (3, [1, 2]) },
      { 50717: (3, [65535]) },
    ] {
    let _ = container_error(linear_fixture(extra~))
  }
}
