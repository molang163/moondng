// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "sequential bands span packed tiles, strips, field order and compressed rows" {
  for
    fixture in [
      container_fixture(),
      container_fixture(be=true),
      tile_fixture(),
      tile_fixture(be=true),
      container_fixture(extra={ 50975: (4, [2]) }),
      zip_fixture(32, 1, 2, @zlib.compress(Bytes::make(120, 1))),
      zip_fixture(16, 3, 3, @zlib.compress(Bytes::make(60, 0))),
      dct_fixture(),
      jxl_fixture(jxl_mono),
    ] {
    let bytes = fixture.to_array()
    if bytes.length() == 700 {
      for i in 640..<700 {
        bytes[i] = (i * 17).to_byte()
      }
    }
    let source = Bytes::from_array(bytes)
    let expected = decode(source)
    let rows = read_rows(source)
    let out = @buffer.Buffer()
    for i in 0..<rows.meta.height {
      ignore(i)
      out.write_bytesview(rows.read(1).to_le_bytes())
    }
    assert_eq(out.to_bytes(), expected.to_le_bytes())
    assert_eq(rows.band.length(), 0)
    assert_eq(rows.image.data.length(), 0)
    assert_eq(rows.image.samples.length(), 0)
    let whole = read_rows(source)
    let full = whole.read(rows.meta.height)
    assert_eq(whole.band.length(), 0)
    assert_eq(full.to_le_bytes(), expected.to_le_bytes())
    let result = Ok(rows.read(1)) catch { e => Err(e) }
    assert_true(result is Err(InvalidOption(_)))
  }
}

///|
test "streaming digest uses logical tiles and includes the short bottom edge" {
  let n = 257 * 3
  let a = FixedArray::makei(257 * n, i => i.reinterpret_as_uint())
  let expected = SampleData::U32(a).tile_digest(257, 257, 3, false)
  let digest = RawDigest::new()
  digest.rows(U32(FixedArray::makei(256 * n, i => a[i])), width=257, planes=3)
  digest.rows(
    U32(FixedArray::makei(n, i => a[256 * n + i])),
    width=257,
    planes=3,
  )
  assert_eq(digest.finish(), expected)
}
