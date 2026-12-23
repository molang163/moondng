// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn archive_index(size : Int32, streams : Array[Bytes]) -> Bytes {
  let p = @buffer.Buffer()
  p.write_int_be(size)
  let mut at = 4 * (streams.length() + 2)
  p.write_int_be(at)
  for stream in streams {
    at += stream.length()
    p.write_int_be(at)
  }
  for stream in streams {
    p.write_bytesview(stream)
  }
  p.to_bytes()
}

///|
test "OriginalRawFileData uses fork-relative big-endian offsets without alignment" {
  // Python zlib.compress(b"raw") with a one-block index; ends on an odd byte.
  let raw = b"\x00\x00\x00\x03\x00\x00\x00\x0c\x00\x00\x00\x17\x78\x9c\x2b\x4a\x2c\x07\x00\x02\x92\x01\x4b"
  let packed = raw +
    archive_index(3, [@zlib.compress(b"res")]) +
    b"RAW \xffABC" +
    archive_index(7, [@zlib.compress(b"sidecar")]) +
    archive_index(5, [@zlib.compress(b"macOS")]) +
    b"THM JPEG" +
    b"\xff"
  let inside = b"-" + packed + b"-"
  let a = unpack_original(inside[1:1 + packed.length()])
  assert_eq(a.raw, b"raw")
  assert_eq(a.resource, b"res")
  assert_eq(a.raw_type, 0x52415720U)
  assert_eq(a.raw_creator, 0xff414243U)
  assert_eq(a.thm, b"sidecar")
  assert_eq(a.thm_resource, b"macOS")
  assert_eq(a.thm_type, 0x54484d20U)
  assert_eq(a.thm_creator, 0x4a504547U)
}

///|
test "OriginalRawFileData distinguishes absent tails, empty forks and partial fields" {
  let empty = Bytes::make(32, 0)
  for n in 0..<=32 {
    let result = Ok(unpack_original(empty[:n])) catch { e => Err(e) }
    if n % 4 == 0 {
      guard result is Ok(a) else { fail("missing tail must default") }
      assert_eq(a.raw, b"")
      assert_eq(a.resource, b"")
      assert_eq(a.raw_type, 0U)
      assert_eq(a.raw_creator, 0U)
      assert_eq(a.thm, b"")
      assert_eq(a.thm_resource, b"")
      assert_eq(a.thm_type, 0U)
      assert_eq(a.thm_creator, 0U)
    } else {
      assert_true(result is Err(Invalid(_)))
    }
  }
  let thm_only = empty[:16].to_owned() +
    archive_index(1, [@zlib.compress(b"x")])
  assert_eq(unpack_original(thm_only).thm, b"x")
}

///|
test "OriginalRawFileData handles full 64 KiB streams and a short last stream" {
  let first = Bytes::make(65536, 0x13)
  let second = Bytes::make(65536, 0x42)
  let a = @zlib.compress(first)
  let b = @zlib.compress(second)
  assert_eq(unpack_original(archive_index(65536, [a])).raw, first)
  let exact = archive_index(131072, [a, b])
  assert_eq(unpack_original(exact).raw, first + second)
  let tail = archive_index(131073, [a, b, @zlib.compress(b"!")])
  assert_eq(unpack_original(tail).raw, first + second + b"!")
}

///|
test "OriginalRawFileData rejects bad indexes, damaged streams and wrong block sizes" {
  let stream = @zlib.compress(b"a")
  let data = archive_index(1, [stream])
  let damaged = data.to_array()
  damaged[damaged.length() - 1] = 0
  let short = @zlib.compress(Bytes::make(65535, 1))
  let long = @zlib.compress(Bytes::make(65537, 1))
  for
    bad in [
      data[:11].to_owned(),
      data[:data.length() - 1].to_owned(),
      b"\x00\x00\x00\x01\x00\x00\x00\x0b\x00\x00\x00\x0c",
      b"\x00\x00\x00\x01\x00\x00\x00\x0c\xff\xff\xff\xff",
      archive_index(1, [b""]),
      archive_index(1, [stream + b"!"]),
      archive_index(1, [stream[:stream.length() - 1].to_owned()]),
      archive_index(2, [stream]),
      archive_index(1, [@zlib.compress(b"ab")]),
      archive_index(65537, [short, @zlib.compress(b"ab")]),
      archive_index(65537, [long, @zlib.compress(b"")]),
      Bytes::from_array(damaged),
      data + Bytes::from_array(damaged),
    ] {
    let result = Ok(unpack_original(bad)) catch { e => Err(e) }
    assert_true(result is Err(Invalid(_)))
  }
}

///|
test "OriginalRawFileData limits combined output before allocating a large fork" {
  let first = archive_index(1, [@zlib.compress(b"a")])
  for bad in [b"\xff\xff\xff\xff", first + b"\x20\x00\x00\x00"] {
    let result = Ok(unpack_original(bad)) catch { e => Err(e) }
    assert_true(result is Err(Unsupported(_)))
  }
}
