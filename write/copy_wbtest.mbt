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
