// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "lossy JPEG XL restores CFA sites, the active origin and black pattern" {
  let width = 261
  let height = 519
  let black = [100.0, 80.0, 45.0, 31.0]
  let camera = {
    ..test_camera(Bayer(GBRG)),
    black: Some(black),
    active: Some({ x: 1, y: 3, width: 257, height: 512, }),
  }
  let data = small(width * height, i => {
    let x = i % width
    let y = i / width
    let cell = ((y - 3) & 1) * 2 + ((x - 1) & 1)
    black[cell].to_int() + 700 * cell + (7 * x + 3 * y) % 1536
  })
  let source = encode(data, width~, height~, bits=12, camera~)
  let edits = parse_edits(b"{\"exposure\":0.5}")
  let result = convert(source, compression=LossyJPEGXL(0.2), edits~)
  let progress = []
  assert_eq(
    convert_verified(source, edits~, lossy=true, progress=p => progress.push(p)),
    result,
  )
  assert_eq(progress[0], 0)
  for step in [1, 9, 10, 12, 15, 25, 50, 99] {
    assert_true(progress.contains(step))
  }
  assert_true(progress.any(p => p > 15 && p < 25))
  assert_eq(progress[progress.length() - 1], 100)
  for i in 1..<progress.length() {
    assert_true(progress[i] > progress[i - 1])
  }
  verify(source, result, lossy_jxl=0.2, edits~)
  verify_prefix(source, result, lossy_jxl=0.2, edits~)
  let original = @dng.decode(source).linearize().values
  let raw = @dng.decode(result)
  let actual = raw.linearize().values
  assert_eq(raw.meta.version, "1.7.1.0")
  assert_eq(raw.meta.compatibility.issues.length(), 0)
  assert_true(@dng.verify_digests(result)[0].matches)
  assert_eq(original.length(), actual.length())
  let mut error = 0.0
  for i in 0..<original.length() {
    error += (original[i] - actual[i]).abs()
  }
  assert_true(error / original.length().to_double() < 0.005)
  let wrong = Ok(verify(source, result, lossy_jxl=0.25)) catch { e => Err(e) }
  assert_true(wrong is Err(@dng.Invalid(_)))
  let exact = Ok(verify(source, result)) catch { e => Err(e) }
  assert_true(exact is Err(@dng.Invalid(_)))
  let corrupt = result.to_array()
  let offset = @dng.decode_header(result).blocks()[2].offset.to_int()
  corrupt[offset] = 0
  let broken = Ok(
    verify_prefix(source, Bytes::from_array(corrupt), lossy_jxl=0.2),
  ) catch {
    e => Err(e)
  }
  assert_true(broken is Err(_))
}

///|
test "verified copies only change samples when explicitly requested" {
  let progress = []
  let bad = Ok(convert_verified(b"invalid", progress=p => progress.push(p))) catch {
    e => Err(e)
  }
  assert_true(bad is Err(_))
  assert_eq(progress, [0])
  for sensor in [Monochrome, Bayer(RGGB), LinearRGB] {
    let (planes, _) = sensor.shape()
    let input = encode(
      small(9 * 11 * planes, i => i * 79 % 1024),
      width=9,
      height=11,
      bits=10,
      camera=test_camera(sensor),
    )
    let copy = convert_verified(input)
    verify(input, copy)
    assert_eq(@dng.inspect_dng(copy).compression, 7)
    let decisions = []
    let compact = convert_verified(input, lossy=true, fallback=v => {
      decisions.push(v)
    })
    assert_eq(decisions, [true])
    assert_eq(compact, copy)
    assert_eq(convert(input, compression=AutoLossyJPEGXL), copy)
    let expected = if sensor is LinearRGB { 0.5 } else { 0.2 }
    let lossy = convert(input, compression=LossyJPEGXL(expected))
    assert_true(lossy.length() > compact.length())
    verify(input, lossy, lossy_jxl=expected)
  }
}

///|
test "Smaller compares complete edited DNGs across bits and partial tiles" {
  let camera = test_camera(Bayer(RGGB))
  let edits = parse_edits(b"{\"exposure\":0.5}")
  for (bits, width, height) in [(8, 13, 21), (12, 261, 259), (16, 513, 19)] {
    let data = small(width * height, i => {
      // Include the special zero-suffix category 16, a short final band
      // and partial tiles. These are the edges of the SOF3 size bound.
      if bits == 16 {
        (i & 2) << 14
      } else {
        (i * 1999) & ((1 << bits) - 1)
      }
    })
    let source = encode(
      data,
      width~,
      height~,
      camera~,
      bits~,
      compression=Uncompressed,
    )
    let exact = convert(source, edits~)
    let forced = convert(source, edits~, compression=LossyJPEGXL(0.2))
    let use_exact = exact.length() <= forced.length()
    let decisions = []
    let result = convert_verified(source, edits~, lossy=true, fallback=v => {
      decisions.push(v)
    })
    assert_eq(decisions, [use_exact])
    assert_eq(result, if use_exact { exact } else { forced })
    if use_exact {
      check_dng(data, result)
    }
  }
}

///|
test "detect VarDCT without a distance hint in both grayscale and RGB" {
  for sensor in [Monochrome, LinearRGB] {
    let (planes, _) = sensor.shape()
    let input = encode(
      small(16 * 16 * planes, i => i * 79 % 4096),
      width=16,
      height=16,
      bits=12,
      camera=test_camera(sensor),
    )
    assert_false(@dng.read_rows(input).is_lossy())
    for compression in [LosslessJPEGXL, LossyJPEGXL(0.5)] {
      let (enc, reader) = transcode(input, compression~)
      // Use a private tag in place of JXLDistance to keep the same prefix.
      let fields = enc.file.raw.fields
      fields[65101] = fields[52553]
      fields.remove(52553)
      let source = enc.collect(reader).1
      let rows = @dng.read_rows(source)
      assert_eq(rows.meta.jxl_distance, None)
      assert_eq(rows.is_lossy(), compression is LossyJPEGXL(_))
      let (writer, input) = transcode(source, compression=AutoLossyJPEGXL)
      assert_eq(writer.kept_original(), rows.is_lossy())
      // Inspect the first candidate itself, before any size comparison.
      let output = writer.assemble(writer.pull(input))
      if rows.is_lossy() {
        assert_eq(writer.lossy_distance(), None)
        verify_prefix(source, output, kept_original=true)
      } else {
        assert_true(writer.lossy_distance() is Some(_))
        verify_prefix(source, output, lossy_jxl?=writer.lossy_distance())
      }
    }
  }
}

///|
test "explicit lossy distance works for one tile, short edges and linear color" {
  for
    (sensor, distance, w, h) in [
      (Monochrome, 3.0, 1, 1),
      (Bayer(RGGB), 0.1, 13, 7),
      (LinearRGB, 0.5, 19, 263),
    ] {
    let camera = test_camera(sensor)
    let (planes, _) = sensor.shape()
    let data = small(w * h * planes, i => (i * 13 + 25) % 256)
    let input = encode(
      data,
      width=w,
      height=h,
      bits=8,
      camera~,
      compression=Uncompressed,
    )
    let output = convert(input, compression=LossyJPEGXL(distance))
    verify(input, output, lossy_jxl=distance)
    verify_prefix(input, output, lossy_jxl=distance)
    let image = @dng.decode(output)
    // Invert the companding curve independently of the renderer. The
    // wrap at 255 puts hard red and blue transitions inside 8x8 blocks.
    if sensor is LinearRGB {
      let mut linear_error = 0.0
      for i in 0..<(w * h * planes) {
        let code = image.value_at(i / 3 % w, i / 3 / w, plane=i % 3).unwrap() /
          65535.0
        let actual = 255.0 * code * (1.0 + 15.0 * code * code) / 16.0
        let expected = ((i * 13 + 25) % 256).to_double()
        let diff = (actual - expected).abs()
        linear_error += diff
      }
      assert_true(linear_error < (w * h * planes * 8).to_double())
    }
    assert_eq(image.meta.opcode_lists[1].length(), planes)
    assert_eq(image.meta.compatibility.issues.length(), 0)
    assert_true(@dng.verify_digests(output)[0].matches)
    let before = @dng.decode(input).develop(bits=8).pixels
    let after = image.develop(bits=8).pixels
    assert_eq(before.length(), after.length())
    let mut error = 0
    for i in 0..<after.length() {
      error += (before[i].to_int() - after[i].to_int()).abs()
    }
    assert_true(
      error < after.length() * 8,
      msg="width=\{w}, error=\{error}, length=\{after.length()}",
    )
  }
}

///|
test "linear RGB uses an empty ProRAW table as identity and applies a populated table once" {
  let l = layout(17, 13, 3, 0, 0, Unsigned(16), Uncompressed)
  let camera = test_camera(LinearRGB)
  let codes = small(17 * 13 * 3, i => i % 256)
  for table in [[], Array::makei(256, i => i * 257)] {
    let file = camera.container(l)
    file.raw.fields[50712] = shorts(true, table)
    let enc = start(file, l, None)
    let source = enc.assemble(enc.push(codes))
    let mapped = small(17 * 13 * 3, i => {
      if table.is_empty() {
        i % 256
      } else {
        table[i % 256]
      }
    })
    let reference = encode(mapped, width=17, height=13, camera~)
    let result = convert(source, compression=LossyJPEGXL(0.5))
    verify(source, result, lossy_jxl=0.5)
    assert_eq(@dng.inspect_dng(result).linearization_entries, 0)
    let expected = convert(reference, compression=LossyJPEGXL(0.5))
    assert_eq(
      difference(@dng.decode(result).data, @dng.decode(expected).data),
      None,
    )
  }
}

///|
test "underexposed linear RGB restores separate channel ranges" {
  let data = small(64 * 32 * 3, i => {
    let x = i / 3 % 64
    let y = i / 3 / 64
    match i % 3 {
      0 => 12 + 36 * x + 8 * y
      1 => 26 + 70 * x + 16 * y
      _ => 18 + 52 * x + 12 * y
    }
  })
  let source = encode(data, width=64, height=32, camera=test_camera(LinearRGB))
  let result = convert(source, compression=LossyJPEGXL(0.5))
  verify(source, result, lossy_jxl=0.5)
  let original = @dng.decode(source).scene(highlights=false).data
  let copy = @dng.decode(result).scene(highlights=false).data
  assert_eq(copy.length(), original.length())
  for c in 0..<3 {
    let mut error = 0.0
    for i = c; i < copy.length(); i = i + 3 {
      error += (original[i] - copy[i]).abs().to_double()
    }
    assert_true(error / (64.0 * 32.0) < 0.0005)
  }
}

///|
test "lossy copies retain frame identity and the camera noise-reduction hint" {
  let l = layout(9, 7, 1, 0, 0, Unsigned(16), Uncompressed)
  let file = test_camera(Monochrome).container(l)
  let id = b"sequence\x00Burst\x00\x00\x00\x00\x00\x02\x00\x00\x00\x03\x00"
  file.raw.fields[52548] = Field(7, id.length(), id[:])
  file.raw.fields[50935] = rationals(true, [0.25])
  let enc = start(file, l, None)
  let data = enc.assemble(enc.push(small(63, i => i * 512)))
  let copy = convert(data, compression=LossyJPEGXL(0.5))
  verify(data, copy, lossy_jxl=0.5)
  let seq = @dng.inspect_dng(copy).sequence.unwrap()
  assert_eq(seq.id, "sequence")
  assert_eq(seq.index, 2U)
  assert_eq(
    @dng.tag_bytes(copy, "ifd0", 50935),
    @dng.tag_bytes(data, "ifd0", 50935),
  )
}

///|
test "lossy JPEG XL cannot silently change create or lossless modes" {
  let camera = test_camera(Monochrome)
  let data = small(16 * 16, i => i)
  let src = encode(data, width=16, height=16, camera~)
  for d in [0.0, -1.0, 0.09, 3.1, 0.0 / 0.0] {
    let result = Ok(convert(src, compression=LossyJPEGXL(d))) catch {
      e => Err(e)
    }
    assert_true(result is Err(@dng.InvalidOption(_)))
  }
  let lossless = convert(src, compression=LosslessJPEGXL)
  assert_eq(@dng.inspect_dng(lossless).jxl_distance, Some(0.0))
  verify(src, lossless)
  let wrong = Ok(verify(src, lossless, lossy_jxl=0.2)) catch { e => Err(e) }
  assert_true(wrong is Err(@dng.Invalid(_)))
  let create = Ok(
    encode(data, width=16, height=16, camera~, compression=LossyJPEGXL(1.0)),
  ) catch {
    e => Err(e)
  }
  assert_true(create is Err(@dng.InvalidOption(_)))
  let fuji = encode(data, width=16, height=16, camera=test_camera(xtrans()))
  let unsupported = Ok(convert(fuji, compression=LossyJPEGXL(1.0))) catch {
    e => Err(e)
  }
  assert_true(unsupported is Err(@dng.Unsupported(_)))
}
