// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "Auto copies compressed originals and only compact mode changes lossless samples" {
  let data = small(17 * 267, i => i * 917 % 4096)
  let camera = test_camera(Bayer(RGGB))
  let results = []
  let report = fn(value) { results.push(value) }
  let input = encode(
    data,
    width=17,
    height=267,
    camera~,
    bits=12,
    compression=Uncompressed,
  )
  let jpeg = convert_verified(input, kept=report)
  let xl = convert(input, compression=LosslessJPEGXL)
  let compact = convert_verified(xl, lossy=true, kept=report)
  assert_eq(compact, convert(xl))
  let lossy = convert(xl, compression=LossyJPEGXL(0.2))
  assert_eq(results, [false, true])
  let edits = parse_edits(b"{\"exposure\":0.8}")
  for src in [jpeg, xl, lossy] {
    let progress = []
    let dst = convert_verified(src, edits~, progress=p => progress.push(p), kept=kept => {
      progress.push(-1)
      report(kept)
    })
    assert_eq(progress[0], 0)
    assert_true(progress.contains(9) && progress.contains(15))
    assert_true(progress.contains(50))
    let n = progress.length()
    assert_eq(progress[n - 3:], [99, -1, 100][:])
    for i in 1..<(n - 2) {
      assert_true(progress[i] > progress[i - 1])
    }
    verify(src, dst, edits~, kept_original=true)
    verify_prefix(src, dst, edits~, kept_original=true)
    assert_eq(
      @dng.inspect_dng(dst).compression,
      @dng.inspect_dng(src).compression,
    )
    assert_eq(
      @dng.inspect_dng(dst).jxl_distance,
      @dng.inspect_dng(src).jxl_distance,
    )
  }
  let kept = convert_verified(lossy, lossy=true, kept=report)
  verify_prefix(lossy, kept, kept_original=true)
  verify_prefix(lossy, kept)
  let mismatch = Ok(verify(jpeg, xl, kept_original=true)) catch { e => Err(e) }
  assert_true(mismatch is Err(@dng.Invalid("copied RAW layout changed")))
  let invalid = Ok(verify(lossy, kept, kept_original=true, lossy_jxl=0.2)) catch {
    e => Err(e)
  }
  assert_true(invalid is Err(@dng.InvalidOption(_)))
  assert_eq(results, [false, true, true, true, true, true])
  let (enc, reader) = transcode(lossy, compression=LossyJPEGXL(0.7))
  assert_false(enc.kept_original())
  assert_eq(enc.lossy_distance(), Some(0.7))
  verify(lossy, enc.collect(reader).1, lossy_jxl=0.7)
  let bad = Ok(convert_verified(b"invalid", kept=report)) catch { e => Err(e) }
  assert_true(bad is Err(_))
  assert_eq(results.length(), 6)
}

///|
test "manual bands after a copied band are compared to the corresponding original rows" {
  let w = 8
  let src = encode(
    small(w * 259, i => i),
    width=w,
    height=259,
    camera=test_camera(Monochrome),
    compression=LosslessJPEGXL,
  )
  for change in [0, 1] {
    let (writer, reader) = transcode(src)
    let chunks = writer.pull(reader)
    let result = Ok(writer.push(small(w * 3, i => w * 256 + i + change))) catch {
      e => Err(e)
    }
    if change == 0 {
      guard result is Ok(last) else { fail("rejected unchanged rows") }
      chunks.append(last)
      verify(src, writer.assemble(chunks), kept_original=true)
    } else {
      assert_true(result is Err(@dng.InvalidOption(_)))
    }
  }
}

///|
test "a different valid zlib header passes pixel comparison but fails copied byte checks" {
  let data = @dng.SampleData::U32(
    FixedArray::makei(7 * 19, i => i.reinterpret_as_uint()),
  )
  let src = encode(
    data,
    width=7,
    height=19,
    camera=test_camera(Monochrome),
    bits=32,
  )
  let dst = convert_verified(src)
  verify_prefix(src, dst, kept_original=true)
  // The FLEVEL hint and FCHECK can change without touching the DEFLATE stream.
  let pos = @dng.decode_header(dst).blocks()[0].offset.to_int()
  let bytes = dst.to_array()
  assert_eq(bytes[pos], 0x78)
  bytes[pos + 1] = if bytes[pos + 1] == 1 { 0x9c } else { 1 }
  let changed = Bytes::from_array(bytes)
  verify(src, changed)
  let all = Ok(verify(src, changed, kept_original=true)) catch { e => Err(e) }
  let bands = Ok(verify_prefix(src, changed, kept_original=true)) catch {
    e => Err(e)
  }
  assert_true(all is Err(@dng.Invalid("copied RAW block 0 changed")))
  assert_true(bands is Err(@dng.Invalid("copied RAW block 0 changed")))
}

///|
test "Auto reads back separate planes and globally interleaved strips in logical order" {
  let l = layout(8, 257, 3, 0, 0, Unsigned(12), LosslessJPEG)
  for planar in [true, false] {
    let file = test_camera(LinearRGB).container(l)
    let enc = start(file, l, None)
    let fields = file.raw.fields
    for tag in [322, 323, 324, 325] {
      fields.remove(tag)
    }
    fields[273] = longs(true, [])
    fields[278] = longs(true, [129])
    fields[279] = longs(true, [])
    if planar {
      fields[284] = shorts(true, [2])
    } else {
      fields[50975] = longs(true, [2])
      file.dirs[0].fields[50707] = version_bytes(0x01020000)
    }
    let chunks = []
    let count = if planar { 6 } else { 2 }
    for i in 0..<count {
      let rows = 129 - i % 2
      let planes = if planar { 1 } else { 3 }
      let samples = FixedArray::makei(8 * rows * planes, j => {
        ((i * 313 + j) % 4096).to_uint16()
      })
      enc.emit(chunks, @ljpeg.encode(samples, 8, rows, planes, 12))
    }
    let header_size = file.prefix(false, enc.sizes, 0L).length
    let src = { ..enc, header_size, }.seal(chunks)
    let kept = convert_verified(src)
    verify_prefix(src, kept, kept_original=true)
    assert_true(@dng.verify_digests(kept)[0].matches)
    assert_eq(@dng.decode(kept).to_le_bytes(), @dng.decode(src).to_le_bytes())
  }
}

///|
fn jpeg_strips(
  width : Int32,
  height : Int32,
  rows : Int32,
  bits : Int32,
) -> Container raise @dng.DngError {
  let l = layout(width, height, 1, 0, 0, Unsigned(bits), LosslessJPEG)
  let file = test_camera(Monochrome).container(l)
  ignore(start(file, l, None))
  let fields = file.raw.fields
  for tag in [322, 323, 324, 325] {
    fields.remove(tag)
  }
  fields[273] = longs(true, [])
  fields[278] = longs(true, [rows])
  fields[279] = longs(true, [])
  file
}

///|
// The last strip can fill a 512-byte sector (DJI FC4382) or an entire
// 4096-byte page (FC9287). Repacking the metadata moves both strips.
fn padded_jpeg(
  length : Int32,
  padding : Byte,
  shift~ : Int32 = 0,
  trailer~ : Bytes = b"",
) -> Bytes raise @dng.DngError {
  let file = jpeg_strips(2, 4, 2, 8)
  let block = @ljpeg.encode(FixedArray::make(4, 128), 2, 2, 1, 8)
  let first = 5120 + shift
  let second = if length == 504 { 8200 } else { 8192 }
  let size = second - 5120
  let header = file.prefix(false, [size, length], first.to_int64())
  header.flatten([
    Bytes::make(first - header.length, 0),
    block,
    Bytes::make(size - block.length(), 0),
    block,
    Bytes::make(length - block.length() - trailer.length(), padding),
    trailer,
  ])
}

///|
test "Auto re-encodes JPEG when a later strip needs sector alignment" {
  for length in [504, 4096] {
    let source = padded_jpeg(length, 0xa5)
    let expected = small(8, _ => 128)
    assert_eq(@dng.decode(source).data.to_le_bytes(), expected.to_le_bytes())
    let kept = []
    let result = convert_verified(source, kept=b => kept.push(b))
    assert_eq(kept, [false])
    check_dng(expected, result)
    assert_eq(result, convert(source, compression=LosslessJPEG))
    assert_eq(convert_verified(source, lossy=true), result)
    // The padding can itself end in a second EOI or EOI plus zeroes.
    for trailer in [b"\xff\xd9", b"\xff\xd9\x00\x00"] {
      let embedded = padded_jpeg(length, 0xa5, trailer~)
      assert_eq(convert_verified(embedded), result)
      assert_eq(convert_verified(embedded, lossy=true), result)
    }
    let zeros = padded_jpeg(length, 0)
    let same = convert_verified(zeros, kept=b => kept.push(b))
    assert_eq(kept, [false, true])
    verify_prefix(zeros, same, kept_original=true)
    let invalid = padded_jpeg(length, 0xa5, shift=2)
    let bad = Ok(convert_verified(invalid)) catch { e => Err(e) }
    assert_true(bad is Err(@dng.Invalid(_)))
  }
}

///|
test "Auto rewrites DNG 1.0 SOF3 before upgrading the version" {
  let cat16 = b"\xff\xc4\x00\x15\x00\x01\x01" + Bytes::make(14, 0) + b"\x10\x01"
  let zero = b"\xff\xc4\x00\x14\x00\x01" + Bytes::make(16, 0)
  // Same hand-coded scans as jpeg_wbtest: full-width differences from
  // YIAC 3, legacy fill after a whole byte, and a modern category 16.
  for
    (bits, dht, scan, values, legacy) in [
      (
        16,
        cat16,
        b"\x28\xdf\xa5\xe0\x0e\xd7\xf7",
        [53696, 26944, 57344, 57345],
        true,
      ),
      (16, cat16, b"\x3f\xff\x00\x5f", [65535, 0], true),
      (8, zero, b"\x00\xff\x00", Array::make(8, 128), true),
      (16, cat16, b"\x5f", [0, 1], false),
    ] {
    let width = values.length()
    let file = jpeg_strips(width, 1, 1, bits)
    let version = version_bytes(if legacy { 0x01000000 } else { 0x01010000 })
    file.dirs[0].fields[50706] = version
    file.dirs[0].fields[50707] = version
    file.raw.fields.remove(51111)
    let block = b"\xff\xd8\xff\xc3\x00\x0b" +
      Bytes::from_array([bits.to_byte(), 0, 1, 0, width.to_byte()]) +
      b"\x01\x00\x11\x00" +
      dht +
      b"\xff\xda\x00\x08\x01\x00\x00\x01\x00\x00" +
      scan +
      b"\xff\xd9"
    let sizes = [block.length()]
    let pos = file.prefix(false, sizes, 0L).length.to_int64()
    let src = file.prefix(false, sizes, pos).flatten([block])
    let expected = small(width, i => values[i])
    assert_eq(@dng.decode(src).data.to_le_bytes(), expected.to_le_bytes())
    let kept = []
    let result = convert_verified(src, kept=b => kept.push(b))
    assert_eq(kept, [!legacy])
    check_dng(expected, result)
    assert_eq(convert_verified(src, lossy=true), result)
  }
}
