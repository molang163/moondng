// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Reference digests from Python hashlib over struct.pack("<30H", ...).
test "check both image digests in sensor order, including inactive margins" {
  let old = @hex.decode("af634b948e38ec9b289e3283153a44fa")
  let new_digest = @hex.decode("c1a4f8579965e966e7c50b14bc2fa16a")
  for be in [false, true] {
    for kind in [1, 7] {
      let a = container_fixture(be~, root_extra={
        50972: (kind, old.to_array().map(b => b.to_int())),
        51111: (kind, new_digest.to_array().map(b => b.to_int())),
      }).to_array()
      for i in 0..<30 {
        let pos = if i < 18 { 664 + i * 2 } else { 640 + (i - 18) * 2 }
        store_tiff_uint(a, pos, i * 2033, 2, !be)
      }
      let checks = verify_digests(Bytes::from_array(a))
      assert_eq(checks.map(c => c.tag), [50972, 51111])
      assert_true(checks.all(c => c.matches))
      let (_, image) = check_dng(Bytes::from_array(a))
      assert_eq(image.map(c => c.tag), [50972, 51111])
      assert_true(image.all(c => c.matches))
      let info = inspect_dng(Bytes::from_array(a))
      assert_eq(info.capture.raw_image_digest, Some(@hex.encode(old)))
      assert_eq(
        info.compatibility.issues.any(i => i.field == "RawImageDigest"),
        kind == 7,
      )
      assert_eq(
        info.compatibility.issues.any(i => i.field == "NewRawImageDigest"),
        kind == 7,
      )
      a[664] = 1
      let bad = verify_digests(Bytes::from_array(a))
      assert_true(bad.all(c => !c.matches))
      let (_, damaged) = check_dng(Bytes::from_array(a))
      assert_eq(damaged.map(c => c.matches), [false, false])
    }
  }
}

///|
test "a missing, ill-typed or orphaned checksum cannot pass as verified" {
  assert_true(verify_digests(container_fixture()).is_empty())
  for
    fields in [
      { 50972: (1, [0]) },
      { 51111: (2, Array::make(16, 0)) },
      { 50973: (1, Array::make(16, 0)) },
    ] {
    let bad = Ok(verify_digests(container_fixture(root_extra=fields))) catch {
      e => Err(e)
    }
    assert_true(bad is Err(Invalid(_)))
  }
  let data = container_fixture(root_extra={ 51111: (7, Array::make(16, 0)) })
  assert_false(verify_digests(data)[0].matches)
}

///|
test "bad digest metadata is advisory during decode and fatal during verification" {
  let data = container_fixture(root_extra={
    50972: (7, Array::make(15, 0)),
    51111: (2, Array::make(16, 0)),
    50973: (3, Array::make(8, 0)),
  })
  let m = decode(data).meta
  assert_eq(m.capture.raw_image_digest, None)
  assert_eq(m.capture.new_raw_image_digest, None)
  assert_eq(m.capture.original_raw_file_digest, None)
  for name in ["RawImageDigest", "NewRawImageDigest", "OriginalRawFileDigest"] {
    assert_true(m.compatibility.issues.any(i => i.field == name))
  }
  let result = Ok(verify_digests(data)) catch { e => Err(e) }
  assert_true(result is Err(DngError::Invalid(_)))
  let check = Ok(check_dng(data)) catch { e => Err(e) }
  assert_true(check is Err(DngError::Invalid(_)))
}

///|
test "OriginalRawFileDigest covers the exact archived bytes, including offsets" {
  let packed = @hex.decode("000000030000000c00000017789c2b4a2c07000292014b")
  let md5 = @hex.decode("6de6b72f9d0bfd2032bd65e6cef19078")
  for kind in [1, 7] {
    let data = container_fixture(root_extra={
      50828: (7, packed.to_array().map(b => b.to_int())),
      50973: (kind, md5.to_array().map(b => b.to_int())),
    })
    assert_true(verify_digests(data)[0].matches)
    assert_eq(embedded_original(data).raw, b"raw")
    let mutated = data.to_array()
    guard data[:].find(packed) is Some(pos) else { fail("no archive") }
    mutated[pos + 7] = 11
    let broken = Bytes::from_array(mutated)
    assert_false(verify_digests(broken)[0].matches)
    let (_, image) = check_dng(broken)
    assert_true(image.is_empty())
    let bad = Ok(embedded_original(broken)) catch { e => Err(e) }
    assert_true(bad is Err(Invalid("OriginalRawFileDigest mismatch")))
  }
}

///|
async test "BigTIFF checksum fields beyond 4 GiB use the original directory slot" {
  for be in [true, false] {
    let bytes = big_tiff_fixture(be~).to_array()
    store_tiff_uint(bytes, 144, 51111, 2, !be)
    store_tiff_uint(bytes, 146, if be { 7 } else { 1 }, 2, !be)
    store_tiff_uint(bytes, 148, 16, 8, !be)
    store_tiff_uint(bytes, 156, 0, 8, !be)
    bytes[156 + (if be { 3 } else { 4 })] = 1
    let data = Bytes::from_array(bytes)
    let expected = @hex.decode("67c206bab690190cd7154d916512683c")
    async fn read(pos : Int64, n : Int32) -> Bytes {
      @async.pause()
      if pos == 4294967296L {
        assert_eq(n, 16)
        return expected
      }
      data[pos.to_int():pos.to_int() + n].to_owned()
    }
    let checks = verify_digests_at(4294967312L, read)
    assert_eq(checks.length(), 1)
    assert_true(checks[0].matches)
    let (_, image) = check_dng_at(4294967312L, read)
    assert_eq(image.map(c => c.tag), [51111])
    assert_true(image[0].matches)
  }
}
