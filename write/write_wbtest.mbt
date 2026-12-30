// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
#cfg(not(target="js"))
fn small(n : Int32, f : (Int32) -> Int32) -> @dng.SampleData {
  U16(FixedArray::makei(n, i => f(i).to_uint16()))
}

///|
#cfg(target="js")
fn small(
  n : Int32,
  f : (Int32) -> Int32,
) -> @dng.SampleData raise @dng.DngError {
  let data = FixedArray::makei(n * 2, i => (f(i / 2) >> (i % 2 * 8)).to_byte())
  U16(@dng.Samples::from_le_bytes(data))
}

///|
fn test_camera(sensor : Sensor) -> Camera {
  if sensor is Monochrome {
    return Camera::new("Mono", sensor)
  }
  Camera::new(
    "Reference",
    sensor,
    make="Lab",
    color_matrix=[0.65, -0.2, 0.04, -0.07, 1.1, 0.03, 0.1, 0.22, 0.7],
    neutral=[0.5, 1.0, 0.75],
  )
}

///|
fn check_dng(data : @dng.SampleData, file : Bytes) -> Unit raise {
  let raw = @dng.decode(file)
  assert_eq(raw.data.to_le_bytes(), data.to_le_bytes())
  let digests = @dng.verify_digests(file)
  assert_eq(digests.length(), 1)
  assert_eq(digests[0].tag, 51111)
  assert_true(digests[0].matches)
  assert_eq(raw.meta.compatibility.issues.length(), 0)
}

///|
fn xtrans() -> Sensor {
  let cell = [0, 1, 0, 1, 2, 1, 1, 0, 1]
  XTrans(
    Array::makei(36, i => {
      let x = i % 6
      let y = i / 6
      let v = cell[y % 3 * 3 + x % 3]
      if (x / 3 + y / 3) % 2 == 0 {
        v
      } else {
        2 - v
      }
    }),
  )
}

///|
test "create packed mono, Bayer, X-Trans and linear DNG with exact row padding" {
  for sensor in [Monochrome, Bayer(GRBG), xtrans(), LinearRGB] {
    let camera = test_camera(sensor)
    let (planes, _) = sensor.shape()
    for bits in 8..<=16 {
      let width = bits + 3
      let height = 11
      let data = small(width * height * planes, i => {
        (((i + 1) * 99133) ^ (i << 2)) & ((1 << bits) - 1)
      })
      let file = encode(
        data,
        width~,
        height~,
        bits~,
        camera~,
        compression=Uncompressed,
      )
      check_dng(data, file)
      let m = @dng.inspect_dng(file)
      assert_eq(m.bits, bits)
      assert_eq(m.compatibility.backward_version, "1.1.0.0")
      if sensor is XTrans(_) {
        assert_eq(m.bayer, XTrans)
      }
      if sensor is Bayer(order) {
        assert_eq(m.bayer, order)
      }
    }
  }
}

///|
test "Deflate integer prediction and byte-shuffled floating-point prediction" {
  for sensor in [Monochrome, Bayer(RGGB), LinearRGB] {
    let (planes, _) = sensor.shape()
    let camera = test_camera(sensor)
    for width in [1, 17, 32] {
      let height = 13
      let n = width * height * planes
      let wide = @dng.SampleData::U32(
        FixedArray::makei(n, i => {
          0xffffffffU - i.reinterpret_as_uint() * 1664525U
        }),
      )
      let codes : Array[Float] = [
        -0.0,
        0.0,
        -1.25,
        4.75,
        Float::reinterpret_from_int(0x33800000),
        65504.0,
      ]
      let real = @dng.SampleData::F32(
        FixedArray::makei(n, i => codes[i % codes.length()]),
      )
      for (data, bits) in [(wide, 32), (real, 16), (real, 24), (real, 32)] {
        let compressed = encode(data, width~, height~, camera~, bits~)
        check_dng(data, compressed)
        let m = @dng.inspect_dng(compressed)
        assert_eq(m.compression, 8)
        assert_eq(m.compatibility.backward_version, "1.4.0.0")
        let unpacked = convert(compressed, compression=Uncompressed)
        verify(compressed, unpacked)
        check_dng(data, unpacked)
      }
    }
  }
}

///|
test "replace a reference with 16 bit and float merged sensor data" {
  let camera = test_camera(Bayer(BGGR))
  let reference = encode(
    small(99, i => i),
    width=11,
    height=9,
    camera~,
    bits=8,
    compression=Uncompressed,
  )
  let merged = small(99, i => i * 500)
  let file = replace(
    reference,
    merged,
    black=[4.0, 5.0, 5.0, 6.0],
    white=[65535.0],
    noise_profile=[0.02, 0.0001],
    compression=Uncompressed,
  )
  check_dng(merged, file)
  let m = @dng.inspect_dng(file)
  assert_eq(m.black, [4.0, 5.0, 5.0, 6.0])
  assert_eq(m.white_levels, [65535.0])
  assert_eq(m.bayer, BGGR)
  assert_eq(m.crop, @dng.inspect_dng(reference).crop)
  assert_eq(
    @dng.tag_bytes(reference, "ifd0", 50721),
    @dng.tag_bytes(file, "ifd0", 50721),
  )
  assert_eq(@dng.tag_bytes(file, "ifd0", 51041).length(), 16)
  let hdr = @dng.SampleData::F32(
    FixedArray::makei(99, i => Float::from_int(i) / 17.0),
  )
  let result = replace(file, hdr)
  check_dng(hdr, result)
  assert_eq(@dng.inspect_dng(result).sample_format, 3)
}

///|
test "replacing a RAW SubIFD does not inherit the preview's opcodes or crop" {
  let l = layout(12, 10, 1, 2, 2, Unsigned(16), Uncompressed)
  let file = test_camera(Bayer(RGGB)).container(l)
  file.raw.fields[50737] = rationals(true, [0.5])
  let root : Directory = {
    id: 100,
    next: 0,
    fields: {
      330: Directories(4, [file.raw.id]),
      50727: rationals(true, [1.0, 1.0, 1.0]),
      50739: rationals(true, [1.0]),
      51009: ascii("com.adobe"),
      51125: rationals(true, [0.25, 0.25, 0.75, 0.75]),
    },
  }
  let enc = start({ ..file, dirs: [root, file.raw], }, l, None)
  let pixels = small(120, i => i * 17)
  let source = enc.assemble(enc.push(pixels))
  let result = replace(source, pixels)
  check_dng(pixels, result)
  let fields = @dng.tiff_directories(result)[0].fields
  assert_false(fields.contains(51009))
  assert_false(fields.contains(51125))
  for tag in [50727, 50737, 50739] {
    assert_true(fields.contains(tag))
  }
}

///|
test "replacing a RAW SubIFD keeps the metadata directories linked from IFD0" {
  let l = layout(12, 10, 1, 2, 2, Unsigned(16), Uncompressed)
  let pixels = small(120, i => i * 17)
  for (tag, name) in [(34665, "exif"), (34853, "gps"), (40965, "interop")] {
    let file = test_camera(Bayer(RGGB)).container(l)
    file.raw.fields[tag] = Directories(4, [0])
    let root : Directory = {
      id: 100,
      next: 0,
      fields: { 330: Directories(4, [file.raw.id]) },
    }
    let child : Directory = {
      id: 200,
      next: 0,
      fields: { 65000: ascii("kept") },
    }
    root.fields[tag] = Directories(4, [child.id])
    let enc = start({ ..file, dirs: [root, file.raw, child], }, l, None)
    let source = enc.assemble(enc.push(pixels))
    let result = replace(source, pixels)
    check_dng(pixels, result)
    assert_eq(
      @dng.tag_bytes(result, name, 65000),
      @dng.tag_bytes(source, name, 65000),
    )
  }
}

///|
test "replacing a RAW SubIFD uses the IFD0 camera identity when present" {
  let l = layout(12, 10, 1, 2, 2, Unsigned(16), Uncompressed)
  let pixels = small(120, i => i * 17)
  for primary in [true, false] {
    let file = test_camera(Bayer(RGGB)).container(l)
    file.raw.fields[50708] = ascii("autel camera")
    let root : Directory = {
      id: 100,
      next: 0,
      fields: { 330: Directories(4, [file.raw.id]) },
    }
    if primary {
      root.fields[50708] = ascii("autelModel 323")
    }
    let enc = start({ ..file, dirs: [root, file.raw], }, l, None)
    let source = enc.assemble(enc.push(pixels))
    let result = replace(source, pixels)
    let expected = if primary { "autelModel 323" } else { "autel camera" }
    assert_eq(
      @dng.inspect_dng(result).capture.unique_camera_model,
      Some(expected),
    )
  }
}

///|
test "reject precision loss and detect mismatched samples or a damaged image digest" {
  let camera = test_camera(Monochrome)
  let invalid = small(1, _ => 256)
  let a = Ok(
    encode(
      invalid,
      width=1,
      height=1,
      camera~,
      bits=8,
      compression=Uncompressed,
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(a is Err(@dng.InvalidOption(_)))
  for bits in [16, 24] {
    let b = Ok(encode(F32([0.1]), width=1, height=1, camera~, bits~)) catch {
      e => Err(e)
    }
    assert_true(b is Err(@dng.InvalidOption(_)))
  }
  let reference = encode(
    small(1, _ => 42),
    width=1,
    height=1,
    camera~,
    compression=Uncompressed,
  )
  verify(reference, reference)
  let data = reference.to_array()
  let tag = @dng.tag_bytes(reference, "ifd0", 51111)
  guard reference[:].find(tag) is Some(at) else { fail("no digest") }
  for i in [at, data.length() - 1] {
    data[i] = data[i] ^ 1
    let bad = Ok(verify(reference, Bytes::from_array(data))) catch {
      e => Err(e)
    }
    assert_true(bad is Err(@dng.Invalid(_)))
    let prefix = Ok(verify_prefix(reference, Bytes::from_array(data))) catch {
      e => Err(e)
    }
    assert_true(prefix is Err(@dng.Invalid(_)))
    data[i] = data[i] ^ 1
  }
}

///|
test "streaming output spans physical tile rows and a short last digest band" {
  let camera = test_camera(Monochrome)
  let width = 259
  let height = 513
  let data = FixedArray::makei(width * height, i => {
    (i % 31).reinterpret_as_uint()
  })
  let file = encode(U32(data), width~, height~, camera~)
  let (enc, input) = transcode(file)
  let chunks = []
  for rows in [256, 256, 1] {
    assert_eq(enc.rows_needed(), rows)
    chunks.append(enc.push(input.read(rows)))
  }
  assert_eq(enc.rows_needed(), 0)
  let header = enc.finish()
  assert_eq(header.length(), enc.header_size)
  let out = @buffer.Buffer()
  out.write_bytesview(header)
  for chunk in chunks {
    out.write_bytesview(chunk)
  }
  assert_eq(file, out.to_bytes())
  let repeated = Ok(enc.finish()) catch { e => Err(e) }
  assert_true(repeated is Err(@dng.InvalidOption(_)))
}

///|
test "select TIFF width at the actual 4 GiB boundary without allocating gigabytes" {
  let camera = test_camera(Monochrome)
  let enc = Encoder::new(
    width=65536,
    height=32768,
    format=Unsigned(16),
    camera~,
    compression=Uncompressed,
  )
  let size = 65536 * 256 * 2
  for _ in 0..<128 {
    enc.sizes.push(size)
  }
  enc.sizes[127] -= enc.header_size
  assert_eq(enc.seal([])[:4].to_owned(), b"II\x2a\x00")
  enc.sizes[127] += 2
  assert_eq(enc.seal([])[:4].to_owned(), b"II\x2b\x00")
  // A Bytes result cannot hold even 2 GiB. Reuse one chunk to exercise
  // the size check before allocating the destination.
  let chunks = Array::make(2048, Bytes::make(1024 * 1024, 0))
  let full = Ok(enc.seal(chunks)) catch { e => Err(e) }
  assert_true(full is Err(@dng.Unsupported(_)))
}

///|
fn big_tiff_with_tag(
  kind : Int32,
  values : Array[Int64],
) -> Bytes raise @dng.DngError {
  let enc = Encoder::new(
    width=2,
    height=2,
    format=Unsigned(16),
    camera=test_camera(Monochrome),
    compression=Uncompressed,
  )
  let chunks = enc.push(small(4, i => i))
  ignore(enc.finish()) // Fill the digest before emitting a BigTIFF header.
  let buf = @buffer.Buffer()
  for x in values {
    buf.write_int64_le(x)
  }
  enc.file.raw.fields[65000] = Field(kind, values.length(), buf.to_bytes()[:])
  let first = enc.file.prefix(true, enc.sizes, 0L).length
  enc.file.prefix(true, enc.sizes, first.to_int64()).flatten(chunks)
}

///|
test "BigTIFF narrows signed and unsigned private tags without changing values" {
  let signed = convert(big_tiff_with_tag(17, [-2147483648L, -1L, 2147483647L]))
  guard @dng.tiff_directories(signed)[0].fields[65000]
    is Field(9, 3, [i32le(lo), i32le(neg), i32le(hi)]) else {
    fail("expected three SLONG values")
  }
  assert_eq([lo, neg, hi], [-2147483648, -1, 2147483647])
  let unsigned = convert(big_tiff_with_tag(16, [4294967295L]))
  assert_true(
    @dng.tiff_directories(unsigned)[0].fields[65000] is Field(4, 1, [u32le(x)]) &&
    x == 0xffffffffU,
  )
}

///|
test "BigTIFF rejects private tags outside the destination type's range" {
  for (kind, x) in [(17, 2147483648L), (17, -2147483649L), (16, 4294967296L)] {
    let source = big_tiff_with_tag(kind, [x])
    let result = Ok(convert(source)) catch { e => Err(e) }
    assert_true(result is Err(@dng.Unsupported(_)))
  }
}

///|
test "opaque MakerNote, GPS, XMP, private subdirectory and mask survive relocation" {
  let l = layout(9, 7, 1, 0, 0, Unsigned(16), Uncompressed)
  let base = test_camera(Monochrome).container(l)
  let note = Bytes::makei(179, i => i.to_byte())[128:179]
  let fields = base.raw.fields
  fields[34665] = Directories(4, [200])
  fields[34853] = Directories(4, [301])
  fields[330] = Directories(4, [400])
  fields[700] = bytes(b"<x:xmpmeta/>")
  fields[50740] = bytes(b"vendor\x00test\x00")
  fields[50781] = bytes(Bytes::make(16, 1))
  fields[52545] = @dng.TiffValue::Field(7, 8, b"manifest"[:])
  fields[52550] = @dng.TiffValue::Field(7, 4, b"\x00\x00\x00\x00"[:])
  fields[65000] = Directories(13, [501])
  let alpha = Bytes::makei(63, i => (i * 31).to_byte())
  base.dirs.push({
    id: 200,
    next: 0,
    fields: { 37500: @dng.TiffValue::Field(7, 51, note) },
  })
  base.dirs.push({
    id: 301,
    next: 0,
    fields: { 0: bytes(b"\x02\x03\x00\x00") },
  })
  base.dirs.push({
    id: 400,
    next: 0,
    fields: {
      254: longs(true, [4]),
      256: longs(true, [9]),
      257: longs(true, [7]),
      258: shorts(true, [8]),
      259: shorts(true, [1]),
      262: shorts(true, [4]),
      273: @dng.TiffValue::Payloads([alpha[:]]),
      277: shorts(true, [1]),
      278: longs(true, [7]),
      279: longs(true, [63]),
    },
  })
  base.dirs.push({
    id: 501,
    next: 0,
    fields: { 65001: bytes(b"private data") },
  })
  let mask = @dng.RawDigest::new()
  mask.rows(
    small(63, i => alpha[i].to_int()),
    width=9,
    planes=1,
    byte_codes=true,
  )
  let file = { ..base, movable_notes: false, mask: Some(mask.finish()), }
  let enc = start(file, l, None)
  let pixels = small(63, i => i * 256)
  let original = enc.assemble(enc.push(pixels))
  let result = convert(original, compression=Uncompressed)
  verify(original, result)
  verify_prefix(original, result)
  let xl = convert(original, compression=LosslessJPEGXL)
  check_dng(pixels, xl)
  verify_prefix(original, xl)
  verify(xl, convert(xl))
  let lossy = convert(original, compression=LossyJPEGXL(0.2))
  verify(original, lossy, lossy_jxl=0.2)
  let input_fields = @dng.tiff_directories(original)[0].fields
  let lossy_fields = @dng.tiff_directories(lossy)[0].fields
  for tag in [50781, 52545, 52550] {
    assert_true(input_fields.contains(tag))
    assert_false(lossy_fields.contains(tag))
  }
  assert_eq(@dng.tag_bytes(lossy, "ifd0", 50740), b"vendor\x00test\x00")
  assert_eq(
    @dng.decode_auxiliary(lossy, index=0).data[62],
    alpha[62].to_int().to_double(),
  )
  guard result[:].find(alpha[:]) is Some(pos) else { fail("no alpha channel") }
  let changed = result.to_array()
  changed[pos] = changed[pos] ^ 1
  let bad_mask = Ok(verify_prefix(original, Bytes::from_array(changed))) catch {
    e => Err(e)
  }
  assert_true(
    bad_mask is Err(@dng.Invalid("missing or mismatched NewRawImageDigest")),
  )
  for data in [original, result] {
    check_dng(pixels, data)
    assert_eq(data[128:179].to_owned(), note.to_owned())
    assert_eq(@dng.tag_bytes(data, "exif", 37500), note.to_owned())
    assert_eq(@dng.tag_bytes(data, "gps", 0), b"\x02\x03\x00\x00")
    assert_eq(@dng.tag_bytes(data, "ifd0.65000.0", 65001), b"private data")
    assert_eq(@dng.tag_bytes(data, "ifd0", 700), b"<x:xmpmeta/>")
    assert_eq(@dng.tag_bytes(data, "ifd0", 50740), b"vendor\x00test\x00")
    let layer = @dng.decode_auxiliary(data, index=0)
    assert_eq(layer.data[62], alpha[62].to_int().to_double())
  }
  let merged = replace(result, pixels, compression=Uncompressed)
  check_dng(pixels, merged)
  assert_true(@dng.inspect_dng(merged).auxiliary.is_empty())
  assert_eq(@dng.inspect_dng(merged).compatibility.backward_version, "1.1.0.0")
}

///|
test "automatic lossless JPEG keeps all codes across sensor patterns and tile boundaries" {
  let mut seed = 734927
  for sensor in [Monochrome, Bayer(RGGB), xtrans(), LinearRGB] {
    let camera = test_camera(sensor)
    let (planes, _) = sensor.shape()
    for bits in 8..<=16 {
      let (width, height) = match bits {
        8 => (1, 1)
        9 => (1, 259)
        10 => (321, 1)
        12 => (256, 17)
        16 => (263, 257)
        _ => (17, 13)
      }
      let data = small(width * height * planes, i => {
        // Deterministic on both JS (which requests each byte) and native.
        let x = i * 1664525 + seed
        ((x >> 9) ^ (i * 19937)) & ((1 << bits) - 1)
      })
      seed = seed * 1664525 + 1013904223
      let plain = encode(
        data,
        width~,
        height~,
        camera~,
        bits~,
        compression=Uncompressed,
      )
      let jpeg = convert(plain)
      let m = @dng.inspect_dng(jpeg)
      assert_eq(m.compression, 7)
      assert_eq(m.bits, bits)
      assert_true(m.first_sof3 is Some(_))
      check_dng(data, jpeg)
      verify(plain, jpeg)
      verify(jpeg, convert(jpeg, compression=Uncompressed))
      if bits == 16 {
        assert_true(m.tile_count > 1)
        assert_eq(
          jpeg,
          encode(
            data,
            width~,
            height~,
            camera~,
            bits~,
            compression=LosslessJPEG,
          ),
        )
      }
    }
  }
}

///|
test "reject lossless JPEG when the sample type exceeds its precision" {
  for data in [@dng.SampleData::U32([42U]), F32([1.5])] {
    let file = Ok(
      encode(
        data,
        width=1,
        height=1,
        camera=test_camera(Monochrome),
        compression=LosslessJPEG,
      ),
    ) catch {
      e => Err(e)
    }
    assert_true(file is Err(@dng.InvalidOption(_)))
  }
}

///|
test "only complete X-Trans cells and standard illuminants can be written" {
  guard xtrans() is XTrans(codes) else { fail("invalid test pattern") }
  assert_true(@dng.is_xtrans(codes))
  let too_long = codes.copy()
  too_long.push(0)
  let short = codes.copy()
  ignore(short.pop())
  for pattern in [[], short, too_long, Array::makei(36, i => i % 3)] {
    assert_false(@dng.is_xtrans(pattern))
    let camera = test_camera(XTrans(pattern))
    let out = Ok(encode(small(9, i => i), width=3, height=3, camera~)) catch {
      e => Err(e)
    }
    assert_true(out is Err(@dng.InvalidOption(_)))
  }
  for illuminant in [-1, 5, 8, 25, 254, 255] {
    let camera = Camera::new(
      "Camera",
      Bayer(RGGB),
      color_matrix=[1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0],
      neutral=[1.0, 1.0, 1.0],
      illuminant~,
    )
    let out = Ok(encode(small(9, i => i), width=3, height=3, camera~)) catch {
      e => Err(e)
    }
    assert_true(out is Err(@dng.InvalidOption(_)))
  }
  let mono = encode(
    small(9, i => i),
    width=3,
    height=3,
    camera=test_camera(Monochrome),
  )
  let result = Ok(replace(mono, small(9, i => i), black=[])) catch {
    e => Err(e)
  }
  assert_true(result is Err(@dng.InvalidOption(_)))
}

///|
test "a missing orientation and subfile type get TIFF defaults on transcode" {
  let l = layout(7, 5, 1, 0, 0, Unsigned(16), Uncompressed)
  let file = test_camera(Monochrome).container(l)
  file.raw.fields.remove(274)
  file.raw.fields.remove(254)
  file.raw.fields[330] = Directories(4, [0])
  let enc = start(file, l, None)
  let src = enc.assemble(enc.push(small(35, i => i)))
  let dst = convert(src)
  verify(src, dst)
  assert_false(@dng.list_tags(dst).any(t => t.tag == 330))
  assert_eq(@dng.tag_bytes(dst, "ifd0", 274), b"\x01\x00")
  assert_eq(@dng.tag_bytes(dst, "ifd0", 254), b"\x00\x00\x00\x00")
}

///|
test "Auto preserves lossy RGB JPEG strips and tiles, including shared tables" {
  // One zero DC and one end-of-block bit per plane, then two one bits.
  let table = b"\x01" + Bytes::make(16, 0)
  let tables = b"\xff\xdb\x00\x43\x00" +
    Bytes::make(64, 1) +
    b"\xff\xc4\x00\x26\x00" +
    table +
    b"\x10" +
    table
  let frame = b"\xff\xc0\x00\x11\x08\x00\x08\x00\x08\x03\x01\x11\x00\x02\x11\x00\x03\x11\x00"
  let scan = b"\xff\xda\x00\x0c\x03\x01\x00\x02\x00\x03\x00\x00\x3f\x00\x03\xff\xd9"
  for shared in [false, true] {
    let l = layout(8, 8, 3, 0, 0, Unsigned(8), LosslessJPEG)
    let base = test_camera(LinearRGB).container(l)
    let enc = start(base, l, None)
    let fields = base.raw.fields
    fields[259] = shorts(true, [34892])
    let block = if shared {
      let common = b"\xff\xd8" + tables + b"\xff\xd9"
      fields[347] = Field(7, common.length(), common[:])
      for tag in [322, 323, 324, 325] {
        fields.remove(tag)
      }
      fields[273] = longs(true, [])
      fields[278] = longs(true, [8])
      fields[279] = longs(true, [])
      b"\xff\xd8" + frame + scan
    } else {
      b"\xff\xd8" + tables + frame + scan + b"\x00"
    }
    let header_size = base.prefix(false, [0], 0L).length
    let source = { ..enc, header_size, sizes: [block.length()], }.seal([block])
    let copied = convert(source)
    verify(source, copied, kept_original=true)
    verify_prefix(source, copied, kept_original=true)
    let compact = convert_verified(source, lossy=true)
    verify(source, compact, kept_original=true)
    if shared {
      let bad = copied.to_array()
      guard copied[:].find(tables) is Some(pos) else { fail("no tables") }
      // The all-zero coefficients are unaffected by the quantizer.
      bad[pos + 5] = 2
      let changed = Bytes::from_array(bad)
      assert_eq(
        @dng.decode(changed).to_le_bytes(),
        @dng.decode(source).to_le_bytes(),
      )
      let mismatch = Ok(verify_prefix(source, changed, kept_original=true)) catch {
        e => Err(e)
      }
      assert_true(mismatch is Err(@dng.Invalid("copied JPEGTables changed")))
    }
    check_dng(small(8 * 8 * 3, _ => 128), copied)
    assert_eq(@dng.inspect_dng(copied).compression, 34892)
    let tags = @dng.tiff_directories(copied)[0].fields
    let tag = if shared { 273 } else { 324 }
    assert_true(tags[tag] is Payloads([stored]) && stored.to_owned() == block)
    let forced = convert(source, compression=LosslessJPEG)
    verify(source, forced)
    assert_eq(@dng.inspect_dng(forced).compression, 7)
    // The original DCT block is readable only at a sector boundary.
    // Relocating it verbatim would invalidate the nonzero padding.
    let pad = (0 - header_size - block.length()) & 511
    assert_true(pad > 0)
    let padded = block + Bytes::make(pad, 0xa5)
    let aligned = { ..enc, header_size, sizes: [padded.length()], }.seal([
      padded,
    ])
    for lossy in [false, true] {
      let result = convert_verified(aligned, lossy~)
      assert_eq(@dng.inspect_dng(result).compression, 7)
      check_dng(small(8 * 8 * 3, _ => 128), result)
    }
    let (writer, _) = transcode(source)
    let changed = Ok(writer.push(small(8 * 8 * 3, _ => 127))) catch {
      e => Err(e)
    }
    assert_true(changed is Err(@dng.InvalidOption(_)))
  }
}

///|
test "LinearRaw SOF3 overrange widens only the container and preserves white" {
  // As in the Galaxy S23, the JPEG frame and the TIFF both declare 12 bits.
  // Put the outlier in the last sample, after a complete digest band.
  for (high, blocks) in [(4095, 1), (4183, 1), (4183, 2)] {
    let (width, height) = (8, 257 * blocks)
    let base = layout(width, height, 3, 0, 0, Unsigned(12), LosslessJPEG)
    let l = { ..base, th: 257, blocks, }
    let file = test_camera(LinearRGB).container(l)
    file.raw.fields.remove(50717)
    let enc = start(file, l, None)
    let n = width * l.th * 3
    let payload = @buffer.Buffer()
    for j in 0..<blocks {
      let samples = FixedArray::makei(n, i => {
        (if i == n - 1 && j == blocks - 1 { high } else { i % 4096 }).to_uint16()
      })
      let tile = @ljpeg.encode(samples, width, l.th, 3, 12)
      enc.sizes.push(tile.length())
      payload.write_bytesview(tile)
      if tile.length() % 2 != 0 {
        payload.write_byte(0)
      }
    }
    let src = enc.seal([payload.to_bytes()])
    assert_eq(@dng.decode(src).sof3_overrange, if high > 4095 { 1 } else { 0 })
    for compression in [LosslessJPEG, LosslessJPEGXL, Uncompressed] {
      let dst = convert(src, compression~)
      verify(src, dst)
      let raw = @dng.decode(dst)
      assert_eq(raw.meta.bits, if high > 4095 { 16 } else { 12 })
      assert_eq(raw.meta.white_levels, [4095.0, 4095.0, 4095.0])
      assert_eq(raw.value_at(7, height - 1, plane=2), Some(high.to_double()))
      assert_eq(raw.sof3_overrange, 0)
    }
  }
}

///|
test "a later frame keeps its own full-resolution RAW SubIFD and Exif" {
  let l = layout(9, 7, 1, 0, 0, Unsigned(16), Uncompressed)
  let file = test_camera(Monochrome).container(l)
  file.dirs[0] = { ..file.dirs[0], next: 100, }
  file.dirs.push({
    id: 100,
    next: 0,
    fields: { 330: Directories(4, [200]), 34665: Directories(4, [300]) },
  })
  let second = Bytes::makei(9 * 7 * 2, i => (i + 1).to_byte())
  file.dirs.push({
    id: 200,
    next: 0,
    fields: {
      254: longs(true, [0]),
      256: longs(true, [9]),
      257: longs(true, [7]),
      258: shorts(true, [16]),
      259: shorts(true, [1]),
      262: shorts(true, [34892]),
      273: Payloads([second[:]]),
      278: longs(true, [7]),
      279: longs(true, [second.length()]),
    },
  })
  file.dirs.push({ id: 300, next: 0, fields: { 34855: shorts(true, [800]) }, })
  let enc = start(file, l, None)
  let src = enc.assemble(enc.push(small(63, i => i)))
  let dst = convert(src)
  verify(src, dst)
  let dirs = @dng.tiff_directories(dst)
  let tables = Map([])
  for d in dirs {
    tables[d.offset] = d.fields
  }
  let frame = tables[dirs[0].next]
  guard frame[330] is Directories(_, [raw]) &&
    frame[34665] is Directories(_, [exif]) &&
    tables[raw][273] is Payloads([pixels]) &&
    tables[exif][34855] is Field(3, 1, iso) else {
    fail("missing frame data")
  }
  assert_eq(pixels.to_owned(), second)
  assert_eq(iso.to_owned(), b"\x20\x03")
}

///|
test "auxiliary SOF3 sectors stay readable after relocating the strip or tile" {
  let samples = FixedArray::makei(256, i => (i * 17).to_uint16())
  let jpeg = @ljpeg.encode(samples, 16, 16, 1, 16)
  for
    (role, photometric, tag, sector, skip) in [
      (8, 51177, 273, 512, 6),
      (1, 1, 324, 4096, 0),
    ] {
    let l = layout(2, 2, 1, 0, 0, Unsigned(16), Uncompressed)
    let file = test_camera(Monochrome).container(l)
    file.raw.fields[330] = Directories(4, [100])
    let block = jpeg + Bytes::make(sector - skip - jpeg.length(), 0xa5)
    let aux : Directory = {
      id: 100,
      next: 0,
      fields: {
        254: longs(true, [role]),
        256: longs(true, [16]),
        257: longs(true, [16]),
        258: shorts(true, [16]),
        259: shorts(true, [7]),
        262: shorts(true, [photometric]),
        277: shorts(true, [1]),
        284: shorts(true, [1]),
      },
    }
    aux.fields[tag] = longs(true, [0])
    if tag == 273 {
      aux.fields[278] = longs(true, [16])
      aux.fields[279] = longs(true, [block.length()])
    } else {
      aux.fields[322] = longs(true, [16])
      aux.fields[323] = longs(true, [16])
      aux.fields[325] = longs(true, [block.length()])
    }
    file.dirs.push(aux)
    let enc = start(file, l, None)
    let pos = (enc.header_size + 8 + sector - 1) / sector * sector + skip
    aux.fields[tag] = longs(true, [pos])
    let header = enc.assemble(enc.push(small(4, i => i)))
    let src = header + Bytes::make(pos - header.length(), 0) + block
    let expected = small(256, i => i * 17).to_le_bytes()
    assert_eq(@dng.decode_auxiliary(src, index=0).data.to_le_bytes(), expected)
    let dst = convert(src)
    assert_eq(@dng.decode_auxiliary(dst, index=0).data.to_le_bytes(), expected)
    guard @dng.tiff_directories(dst)[1].fields[tag] is Payloads([stored]) else {
      fail("missing auxiliary payload")
    }
    assert_eq(stored.to_owned(), block)
  }
}

///|
test "preserve a packed YCbCr preview only when its entire strip ends at EOF" {
  // Two 2x2 cells. The first has Cr=192, Cb=64 and the other is neutral.
  let payload = b"\x80\x80\x00\xff\x80\x80\x10\xeb\xc0\x40\x80\x80"
  for bits in [[4, 2, 0], [12], [8, 8, 8]] {
    let l = layout(2, 2, 1, 0, 0, Unsigned(16), Uncompressed)
    let file = test_camera(Monochrome).container(l)
    file.raw.fields[330] = Directories(4, [100])
    let preview : Directory = {
      id: 100,
      next: 0,
      fields: {
        254: longs(true, [1]),
        256: longs(true, [4]),
        257: longs(true, [2]),
        258: shorts(true, bits),
        259: shorts(true, [1]),
        262: shorts(true, [6]),
        273: longs(true, [0]),
        277: shorts(true, [3]),
        278: longs(true, [2]),
        279: longs(true, [24]),
        284: shorts(true, [1]),
      },
    }
    file.dirs.push(preview)
    let enc = start(file, l, None)
    preview.fields[273] = longs(true, [enc.header_size + 8])
    let base = enc.assemble(enc.push(small(4, i => i)))
    let src = base + payload
    for
      invalid in [
        src[:src.length() - 1].to_owned(),
        src + b"x",
        base[:base.length() - 1].to_owned(),
      ] {
      let bad = Ok(convert(invalid)) catch { e => Err(e) }
      assert_true(bad is Err(@dng.Invalid(_)))
      assert_true(
        (Ok(@dng.decode_auxiliary(invalid)) catch { e => Err(e) }) is Err(_),
      )
    }
    if bits == [8, 8, 8] {
      let bad = Ok(convert(src)) catch { e => Err(e) }
      assert_true(bad is Err(@dng.Invalid(_)))
      assert_true(
        (Ok(@dng.decode_auxiliary(src)) catch { e => Err(e) }) is Err(_),
      )
      continue
    }
    let dst = convert(src)
    verify(src, dst)
    for data in [src, dst] {
      let image = @dng.decode_auxiliary(data)
      assert_eq(image.info.bits, 8)
      assert_eq(image.info.samples_per_pixel, 3)
      assert_eq(
        image.develop(orientation=1).pixels,
        b"\xda\x68\x0f\xda\x68\x0f\x00\x00\x00\xff\xff\xff" +
        b"\xda\x68\x0f\xda\x68\x0f\x10\x10\x10\xeb\xeb\xeb",
      )
    }
    let old = @dng.tiff_directories(src)[1].fields
    let new = @dng.tiff_directories(dst)[1].fields
    guard old[279] is Field(4, 1, reported) &&
      new[279] is Field(4, 1, actual) &&
      new[273] is Payloads([stored]) &&
      old[258] is Field(3, _, prev) &&
      new[258] is Field(3, _, next) else {
      fail("missing preview")
    }
    assert_eq(reported.to_owned(), b"\x18\x00\x00\x00")
    assert_eq(actual.to_owned(), b"\x0c\x00\x00\x00")
    assert_eq(stored.to_owned(), payload)
    assert_eq(prev.to_owned(), next.to_owned())
  }
}

///|
fn verify_prefix(
  source : Bytes,
  output : Bytes,
  edits? : @edit.Edits,
  sampling? : @edit.Sampling,
  remove_edits~ : Bool = false,
  header_size? : Int32,
  lossy_jxl? : Double,
  kept_original~ : Bool = false,
) -> Unit raise {
  let start = match header_size {
    Some(n) => n
    None => @dng.decode_header(output).blocks()[0].offset.to_int()
  }
  let check = Verifier::new(
    source,
    output[:start].to_owned(),
    output.length(),
    edits?,
    sampling?,
    remove_edits~,
    lossy_jxl?,
    kept_original~,
  )
  let mut previous = start
  while check.next_range() is Some((pos, n)) {
    if n > 0 {
      assert_true(pos >= previous && pos - previous <= 1)
      previous = pos + n
    }
    check.push(output[pos:pos + n].to_owned())
  }
  assert_true(previous == output.length() || previous + 1 == output.length())
  check.finish()
}

///|
test "read back ordered blocks across digest bands and reject incomplete input" {
  let (width, height) = (311, 773)
  let camera = test_camera(Bayer(RGGB))
  let data = small(width * height, i => (i * 3319) & 4095)
  let source = encode(
    data,
    width~,
    height~,
    bits=12,
    camera~,
    compression=Uncompressed,
  )
  let edits = parse_edits(b"{\"exposure\":0.5}")
  let jpeg = convert(source, edits~)
  verify_prefix(source, jpeg, edits~)
  verify_prefix(jpeg, source)
  let xl = convert(source, compression=LosslessJPEGXL, edits~)
  verify_prefix(source, xl, edits~)
  verify(source, xl, edits~)
  check_dng(data, xl)
  let blocks = @dng.decode_header(xl).blocks()
  assert_true(blocks.length() > 2)
  let start = blocks[0].offset.to_int()
  let corrupt = xl.to_array()
  corrupt[blocks[1].offset.to_int()] = 0
  let damaged = Ok(
    verify_prefix(source, Bytes::from_array(corrupt), header_size=start),
  ) catch {
    e => Err(e)
  }
  assert_true(damaged is Err(@dng.Invalid(_)))
  let floats = encode(
    F32(FixedArray::makei(17 * height, i => Float::from_int(i) / 32.0)),
    width=17,
    height~,
    camera~,
    bits=32,
  )
  verify_prefix(floats, floats)
  let first = @dng.decode_header(jpeg).blocks()[0].offset.to_int()
  let header = jpeg[:first].to_owned()
  let size = jpeg.length()
  let early = Verifier::new(source, header, size)
  let unfinished = Ok(early.finish()) catch { e => Err(e) }
  assert_true(unfinished is Err(@dng.InvalidOption(_)))
  let short = Ok(Verifier::new(source, header, size - 2)) catch { e => Err(e) }
  assert_true(short is Err(@dng.Invalid(_)))
  let bad = Ok(early.push(b"")) catch { e => Err(e) }
  assert_true(bad is Err(@dng.Invalid(_)))
  for pos in [first, size - 3] {
    let bytes = jpeg.to_array()
    bytes[pos] = bytes[pos] ^ 255
    let result = Ok(
      verify_prefix(source, Bytes::from_array(bytes), header_size=first),
    ) catch {
      e => Err(e)
    }
    assert_true(result is Err(_))
  }
}

///|
test "JPEG XL preserves sensor codes and binary16 with a compressed digest" {
  for sensor in [Monochrome, Bayer(BGGR), xtrans(), LinearRGB] {
    let camera = test_camera(sensor)
    let (planes, _) = sensor.shape()
    let n = 13 * 7 * planes
    for bits in 8..<=16 {
      let data = small(n, i => (i * 40503 + 255) & ((1 << bits) - 1))
      let src = encode(data, width=13, height=7, bits~, camera~)
      let xl = convert(src, compression=LosslessJPEGXL)
      let m = @dng.inspect_dng(xl)
      assert_eq(m.version, "1.7.0.0")
      assert_eq(m.compatibility.backward_version, "1.7.0.0")
      assert_eq(m.bits, if bits == 8 { 16 } else { bits })
      assert_eq(m.white_levels, @dng.inspect_dng(src).white_levels)
      assert_eq(m.compression, 52546)
      assert_eq(m.jxl_distance, Some(0.0))
      assert_eq(m.jxl_bits, Some(16))
      check_dng(data, xl)
      verify_prefix(src, xl)
      let kept = convert_verified(xl)
      verify_prefix(xl, kept, kept_original=true)
      assert_eq(@dng.inspect_dng(kept).jxl_distance, Some(0.0))
      let back = convert(xl, compression=LosslessJPEG)
      verify(xl, back)
      assert_eq(@dng.inspect_dng(back).jxl_distance, None)
      if bits > 8 {
        assert_eq(
          @dng.tag_bytes(back, "ifd0", 51111),
          @dng.tag_bytes(src, "ifd0", 51111),
        )
      }
      assert_true(
        @dng.tag_bytes(xl, "ifd0", 51111) != @dng.tag_bytes(src, "ifd0", 51111),
      )
    }
    let set : Array[Float] = [
      0.0,
      -0.0,
      -0.5,
      65504.0,
      Float::reinterpret_from_int(0x33800000),
    ]
    let half = @dng.SampleData::F32(
      FixedArray::makei(n, i => set[i % set.length()]),
    )
    let xl = encode(
      half,
      width=13,
      height=7,
      bits=16,
      camera~,
      compression=LosslessJPEGXL,
    )
    check_dng(half, xl)
    verify_prefix(xl, convert(xl, compression=LosslessJPEGXL))
    verify(xl, convert(xl))
  }
  for format in [SampleFormat::Unsigned(32), Floating(24), Floating(32)] {
    let bad = Ok(
      Encoder::new(
        width=1,
        height=1,
        format~,
        camera=test_camera(Monochrome),
        compression=LosslessJPEGXL,
      ),
    ) catch {
      e => Err(e)
    }
    assert_true(bad is Err(@dng.InvalidOption(_)))
  }
}

///|
// Only the last block may contain a code above nominal white. The first
// SOF3 header can even have a different precision from the last.
test "lossless transcode keeps right-aligned highlights and their white point" {
  for
    (codec, sensor, depth, high, blocks) in [
      (LosslessJPEGXL, LinearRGB, 12, 2228, 1),
      (LosslessJPEGXL, LinearRGB, 16, 4095, 2),
      (LosslessJPEGXL, LinearRGB, 16, 65535, 2),
      (LosslessJPEGXL, Bayer(RGGB), 16, 17600, 1),
      (LosslessJPEG, Monochrome, 16, 4095, 2),
      (LosslessJPEG, Monochrome, 16, 4183, 2),
      (LosslessJPEG, LinearRGB, 16, 4183, 1),
    ] {
    let (planes, cfa) = match sensor {
      LinearRGB => (3, 0)
      Bayer(_) => (1, 2)
      _ => (1, 0)
    }
    let width = 16
    let height = 16 * blocks
    let base = layout(width, height, planes, cfa, cfa, Unsigned(12), codec)
    let l = { ..base, th: 16, blocks, }
    let file = test_camera(sensor).container(l)
    file.raw.fields.remove(50717)
    let table = codec is LosslessJPEGXL && sensor is LinearRGB
    if table {
      file.raw.fields[50712] = shorts(true, Array::makei(4096, i => i * 16))
      file.raw.fields[50717] = longs(true, [65520, 65520, 65520])
    }
    let enc = start(file, l, None)
    let n = width * l.th * planes
    let chunks = []
    for j in 0..<blocks {
      let last = j == blocks - 1
      let samples = FixedArray::makei(n, i => {
        (if last && i == n - 1 { high } else { i % 4096 }).to_uint16()
      })
      let tile = if codec is LosslessJPEGXL {
        @jxl_encode.encode(samples, width, l.th, planes, depth, bayer=cfa == 2)
      } else {
        @ljpeg.encode(
          samples,
          width,
          l.th,
          planes,
          if last {
            depth
          } else {
            12
          },
        )
      }
      enc.emit(chunks, tile)
    }
    let src = enc.seal(chunks)
    let orig = @dng.decode(src)
    assert_eq(
      orig.value_at(width - 1, height - 1, plane=planes - 1),
      Some(high.to_double()),
    )
    let kept = convert_verified(src)
    verify_prefix(src, kept, kept_original=true)
    let copied = @dng.decode(kept)
    assert_eq(copied.meta.bits, orig.meta.bits)
    assert_eq(copied.meta.white_levels, orig.meta.white_levels)
    assert_eq(
      copied.to_le_bytes(linearized=true),
      orig.to_le_bytes(linearized=true),
    )
    for compression in [Uncompressed, LosslessJPEG, LosslessJPEGXL] {
      let dst = convert(src, compression~)
      verify(src, dst)
      let raw = @dng.decode(dst)
      assert_eq(raw.meta.bits, if high > 4095 { 16 } else { 12 })
      assert_eq(raw.meta.white_levels, orig.meta.white_levels)
      assert_eq(raw.meta.linearization_entries, orig.meta.linearization_entries)
      assert_eq(
        raw.to_le_bytes(linearized=true),
        orig.to_le_bytes(linearized=true),
      )
    }
  }
}
