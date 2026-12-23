// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Reference digests from Python hashlib over struct.pack("<30H", ...).
test "check both image digests in sensor order, including inactive margins" {
  let old = @hex.decode("af634b948e38ec9b289e3283153a44fa")
  let new_digest = @hex.decode("c1a4f8579965e966e7c50b14bc2fa16a")
  for be in [false, true] {
    let a = container_fixture(be~, root_extra={
      50972: (1, old.to_array().map(b => b.to_int())),
      51111: (1, new_digest.to_array().map(b => b.to_int())),
    }).to_array()
    for i in 0..<30 {
      let pos = if i < 18 { 664 + i * 2 } else { 640 + (i - 18) * 2 }
      store_tiff_uint(a, pos, i * 2033, 2, !be)
    }
    let checks = verify_digests(Bytes::from_array(a))
    assert_eq(checks.map(c => c.tag), [50972, 51111])
    assert_true(checks.all(c => c.matches))
    a[664] = 1
    let bad = verify_digests(Bytes::from_array(a))
    assert_true(bad.all(c => !c.matches))
  }
}

///|
test "a missing, ill-typed or orphaned checksum cannot pass as verified" {
  assert_true(verify_digests(container_fixture()).is_empty())
  for
    fields in [
      { 50972: (1, [0]) },
      { 51111: (7, Array::make(16, 0)) },
      { 50973: (1, Array::make(16, 0)) },
    ] {
    let bad = Ok(verify_digests(container_fixture(root_extra=fields))) catch {
      e => Err(e)
    }
    assert_true(bad is Err(Invalid(_)))
  }
}

///|
test "OriginalRawFileDigest covers the exact archived bytes, including offsets" {
  let packed = @hex.decode("000000030000000c00000017789c2b4a2c07000292014b")
  let md5 = @hex.decode("6de6b72f9d0bfd2032bd65e6cef19078")
  let data = container_fixture(root_extra={
    50828: (7, packed.to_array().map(b => b.to_int())),
    50973: (1, md5.to_array().map(b => b.to_int())),
  })
  assert_true(verify_digests(data)[0].matches)
  assert_eq(embedded_original(data).raw, b"raw")
  let mutated = data.to_array()
  guard data[:].find(packed) is Some(pos) else { fail("no archive") }
  mutated[pos + 7] = 11
  let broken = Bytes::from_array(mutated)
  assert_false(verify_digests(broken)[0].matches)
  let bad = Ok(embedded_original(broken)) catch { e => Err(e) }
  assert_true(bad is Err(Invalid("OriginalRawFileDigest mismatch")))
}

///|
async test "BigTIFF checksum fields beyond 4 GiB use the original directory slot" {
  for be in [true, false] {
    let bytes = big_tiff_fixture(be~).to_array()
    store_tiff_uint(bytes, 144, 51111, 2, !be)
    store_tiff_uint(bytes, 146, 1, 2, !be)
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
  }
}
