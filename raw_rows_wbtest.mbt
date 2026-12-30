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
    let progress = []
    let full = rows.decode_image(progress=(done, total) => {
      progress.push((done, total))
    })
    assert_eq(full.to_le_bytes(), expected.to_le_bytes())
    let n = expected.blocks().length()
    assert_eq(progress, Array::makei(n, i => (i + 1, n)))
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
test "reuse the single preview block for highlights, tone statistics and encoding" {
  let source = jxl_fixture(jxl_mono, bits=12)
  let reader = read_rows(source)
  let raw = reader.decode_image(share_single=true)
  assert_true(reader.has_overrange())
  let mut shared = false
  reader.scan((_, data) => {
    shared = data is U16(buf) && physical_equal(buf, raw.samples)
  })
  assert_true(shared)
  assert_eq(reader.read(2).to_le_bytes(), raw.to_le_bytes()[:24].to_owned())
  assert_eq(reader.read(3).to_le_bytes(), raw.to_le_bytes()[24:].to_owned())
  assert_eq(reader.band.length(), 0)
  // General callers retain independent samples and a copy verifier
  // still reads and checks the source payload even after rendering.
  let separate = read_rows(source)
  ignore(separate.decode_image())
  assert_eq(separate.band.length(), 0)
  let check = read_rows(source, original=separate)
  ignore(check.decode_image(share_single=true))
  assert_eq(check.band.length(), 0)
}

///|
test "checking highlights cannot bypass the original block comparison" {
  let source = jxl_fixture(jxl_mono, bits=13)
  let changed = source.to_array()
  let last = changed.length() - 1
  changed[last] = changed[last] ^ 1
  let original = read_rows(Bytes::from_array(changed))
  let reader = read_rows(source, original~)
  let result = try {
    ignore(reader.has_overrange())
    Ok(reader.read(5))
  } catch {
    e => Err(e)
  }
  assert_true(result is Err(Invalid("copied RAW block 0 changed")))
}

///|
test "checking highlights preserves the requested storage order" {
  let source = jxl_fixture(jxl_mono, bits=13, extra={ 50975: (4, [2]) })
  let stored = decode(jxl_fixture(jxl_mono, bits=13)).to_le_bytes()
  let reader = read_rows(source, storage_order=true)
  assert_false(reader.has_overrange())
  assert_eq(reader.read(2).to_le_bytes(), stored[:24].to_owned())
  assert_eq(reader.read(3).to_le_bytes(), stored[24:].to_owned())
}

///|
test "rendering from a row reader includes the profile's semantic masks" {
  let data = big_profile_fixture()
  let reader = read_rows(data)
  let full = reader.decode_image()
  assert_eq(full.masks.length(), 1)
  assert_eq(full.masks[0].name, "Sky region")
  assert_eq(full.masks[0].weight(0.5, 0.5), 128.0 / 255.0)
  assert_eq(reader.read(reader.meta.height).to_le_bytes(), full.to_le_bytes())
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
