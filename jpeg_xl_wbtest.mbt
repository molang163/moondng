// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// 6x5 single-channel lossless JPEG XL, value 17 + index * 251.
// Encoded with imagecodecs.jpegxl_encode(..., lossless=True), uint16.
// The samples fit 13 bits and exercise both low bits of a wider stream.
let jxl_mono : Bytes = b"\xff\x0a\x20\x20\xfc\x00\x45\x8b\x08\x00\x01\x00\xcc\x00\x4b\x18\x8b\x15\x01\x12\x5e\x18\x51\xb7\x5f\x40\xe8\x32\x65\x0c\x73\x05\xfb\xbf\x05\x57\x50\x06\x38\x52\x76\xf8\xeb\x9c\x73\xb1\x30\xec\x39\xd4\x39\xec\x43\x85\x3d\x7b\x30\x75\xce\x13\xc4\xc3\xb0\xc7\x01"

///|
test "JPEG XL skips a noncanonical section tail via the general decoder" {
  // The last lossless sample ends halfway through a byte. The final four
  // bits can be nonzero. djxl returns the same
  // 7x8 samples as with the high nibble cleared.
  let input = @hex.decode(
    "ff0a38000ce007285a0408020100680089fc04090c9c2098b21f25005e540038480036e146a4ad0c2817",
  )
  let clean = input[:41].to_owned() + b"\x07"
  let out = make_samples(56)
  assert_false(jxl_modular(input, 7, 8, 1, Integer(out, 16)))
  let a = decode_jxl(input, 7, 8, 16, 1)
  let b = decode_jxl(clean, 7, 8, 16, 1)
  for i in 0..<56 {
    assert_eq(a[i], b[i])
  }
}

///|
test "JPEG XL Modular fills a reused TIFF tile and propagates damaged data" {
  let out = make_samples(30)
  assert_true(jxl_modular(jxl_mono, 6, 5, 1, Integer(out, 13)))
  for i in 0..<30 {
    assert_eq(out[i].to_int(), 17 + i * 251)
  }
  let scratch = JxlScratch::new()
  scratch.pixels = Some(out)
  out[29] = 0
  ignore(decode_jxl(jxl_mono, 6, 5, 13, 1, scratch~))
  assert_eq(out[29].to_int(), 7296)
  assert_true(
    (Ok(jxl_modular(jxl_mono[:40], 6, 5, 1, Integer(out, 13))) catch {
      e => Err(e)
    })
    is Err(Invalid(_)),
  )
  assert_true(
    (Ok(jxl_modular(jxl_mono, 5, 6, 1, Integer(out, 13))) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
}

///|
fn jxl_fixture(
  block : Bytes,
  be~ : Bool = false,
  bits~ : Int32 = 16,
  extra~ : Map[Int32, (Int32, Array[Int32])] = Map([]),
) -> Bytes {
  let tags = {
    258: (3, [bits]),
    259: (3, [52546]),
    273: (4, [700]),
    278: (4, [5]),
    279: (4, [block.length()]),
  }
  for k, v in extra {
    tags[k] = v
  }
  container_fixture(be~, root_extra={ 50706: (1, [1, 7, 1, 0]) }, extra=tags) +
  block
}

///|
// libjxl 0.13, lossless RGB16, effort 5, 256px groups, global YCoCg (RCT 6).
test "JPEG XL independent Modular groups pack partial right and bottom edges" {
  let data = @hex.decode(
    "ff0a100800e20712080201004c010000002990801d38004b28b129a3dc9f83f5e0ea60da1cac0aef7b9f82c4416d9f82c24641414161a3a020a1e088b2b088495140040a0a3c8affc705716370ec420f066b51c63086319836311833715c813a2206ddf10000004c000013801f0020752a149f19bd545904645f8a9d052cb157a8d8e5cbfdfff251e0a7930cebb35a1d19c4139a870540f0af8d39bacaf02d774a91217c40f297708ab118b1860a463da1eff8ffffffffffffffffffffffffffffffffffffffffffffffffffffdf1fc207c2070000000000000000000000000000000000000000000000000040000000c03f18006303df2822b5358f73a7966ace77cf5dfce71f12e2d8a8537302039c650100102f30f1556a5bd584e1efec262eb087ca39b88f06d2a707dd01102e0f782b03a01300e00626a076f3944c340ca4221de9da510bae06823fb96333413d694259e79d71ed5f352366bd664e5cf684bee3ffffffffffffffffffffffffffffffffffffffffffffffffffffffff0f1f081f000000000000000000000000000000000000000000000000000000800080026094ae02da1013a84001001020a83cb90380ac01",
  )
  let input = (b"pad" + data + b"end")[3:3 + data.length()]
  let image = @jxl.JxlImage::builder().read_codestream(input)
  let frame = image.frame_by_keyframe(0).unwrap().frame()
  let sizes = []
  assert_true(
    frame.decode_modular_groups((_, _, grids) => {
      sizes.push((grids[0].width, grids[0].height))
    }),
  )
  assert_eq(sizes, [(256, 256), (1, 256), (256, 3), (1, 3)])
  let pixels = decode_jxl(input, 257, 259, 16, 3)
  for y in 0..<259 {
    for x in 0..<257 {
      let i = (y * 257 + x) * 3
      assert_eq(pixels[i].to_int(), 17 + x + y)
      assert_eq(pixels[i + 1].to_int(), 99 + x + 2 * y)
      assert_eq(pixels[i + 2].to_int(), 303 + 2 * x + y)
    }
  }
}

///|
// libjxl 0.13, lossless gray12, effort 7, 128px groups, palette disabled.
test "JPEG XL group reuse clears a zero group and widens the final column" {
  let data = @hex.decode(
    "ff0a200000c2a0b811080001008400000000051480024b2835c63eac121b0585007303e086cccb189c832f47843146c7e06f31000013005302bde540ee11ecfa1f592382d700196020910283c0c5aa04230d99001000e8ffb4a2",
  )
  // Enough for one 128×5 Int32 group and its trees, below a whole plane.
  let image = @jxl.JxlImage::builder()
    .alloc_tracker(@grid.AllocTracker::with_limit(4096L))
    .read_codestream(data[:])
  let frame = image.frame_by_keyframe(0).unwrap().frame()
  let starts = []
  assert_true(frame.decode_modular_groups((x, _, _) => starts.push(x)))
  assert_eq(starts, [0, 128, 256])
  let pixels = decode_jxl(data[:], 257, 5, 16, 1)
  for y in 0..<5 {
    for x in 0..<257 {
      let code = if x < 128 {
        16 * x + y + 1
      } else if x < 256 {
        0
      } else {
        4095 - y
      }
      assert_eq(pixels[y * 257 + x].to_int(), (code * 65535 + 2047) / 4095)
    }
  }
}

///|
// Same dimensions, but a global two-entry palette spans all three groups.
test "JPEG XL global palette falls back before emitting any groups" {
  let data = @hex.decode(
    "ff0a200000c2a0b811080001009c00000040022440014b2831dd3cabe34e5378680505053340845bc4c5609538dc2106475e000400800226004083f078c300b100802b0d8411c300b100802b0d84110300b33901",
  )
  let image = @jxl.JxlImage::builder().read_codestream(data[:])
  let frame = image.frame_by_keyframe(0).unwrap().frame()
  let mut emitted = 0
  assert_false(frame.decode_modular_groups((_, _, _) => emitted += 1))
  assert_eq(emitted, 0)
  let pixels = decode_jxl(data[:], 257, 5, 12, 1)
  for i in 0..<pixels.length() {
    assert_eq(pixels[i].to_int(), if i % 2 == 0 { 17 } else { 4000 })
  }
}

///|
test "JPEG XL extracts right-aligned codes, preserves empty SHORT LUT and exposes only present encoder hints" {
  for be in [false, true] {
    let raw = decode(
      jxl_fixture(jxl_mono, be~, bits=13, extra={
        50712: (3, []),
        50717: (4, [7800]),
        52553: (11, [0]),
        52554: (4, [9]),
        52555: (4, [4]),
      }),
    )
    let m = raw.meta
    assert_eq(m.bits, 13)
    assert_eq(m.jxl_bits, Some(16))
    assert_eq(m.linearization_entries, 0)
    assert_eq(m.jxl_distance, Some(0.0))
    assert_eq(m.jxl_effort, Some(9))
    assert_eq(m.jxl_decode_speed, Some(4))
    for i in 0..<30 {
      assert_eq(raw.samples[i].to_int(), 17 + i * 251)
    }
  }
  let meta = inspect_dng(jxl_fixture(jxl_mono, bits=13))
  assert_eq(meta.white, 8191.0)
  let expanded = decode(
    jxl_fixture(jxl_mono, bits=13, extra={
      50712: (3, [0, 65528]),
      50717: (4, [65528]),
    }),
  )
  assert_eq(expanded.samples[0], 17)
  assert_eq(expanded.to_le_bytes(linearized=true)[:2].to_owned(), b"\xf8\xff")
  assert_false(ToJson::to_json(meta).stringify().contains("jxl_distance"))
  assert_false(
    ToJson::to_json(inspect_dng(container_fixture()))
    .stringify()
    .contains("jxl_"),
  )
}

///|
test "JPEG XL strips stay distinct through sequential and independent decoding" {
  // 6x5 uint16 samples of 30000, lossless libjxl 0.13.0.
  let second = @hex.decode(
    "ff0a2020fc00458b0800010038004b188b154282027082a901000000",
  )
  let file = jxl_fixture(jxl_mono + second, extra={
    257: (4, [10]),
    273: (4, [700, 700 + jxl_mono.length()]),
    279: (4, [jxl_mono.length(), second.length()]),
  })
  let raw = decode(file)
  let header = decode_header(file)
  let a = header.decode_block(0, jxl_mono)
  let b = header.decode_block(1, second)
  header.put_block(1, b)
  header.put_block(0, a)
  for i in 0..<30 {
    assert_eq(raw.samples[i].to_int(), 17 + i * 251)
    assert_eq(raw.samples[i + 30], 30000)
  }
  assert_eq(header.to_le_bytes(), raw.to_le_bytes())
}

///|
test "JPEG XL clears uncoded VarDCT coefficients and resizes the last strip" {
  // cjxl 0.13.0 -m 0 -e 3 -d 0.5 --gaborish=0 --epf=0, gray16.
  // First a 6x9 ramp, then 6x9 and 6x1 constants. djxl decodes the
  // constants to 11988 and 43015. Neither strip has any AC residual.
  let ramp = @hex.decode(
    "ff0a40000ae027292e0400130800cc0197e9285d9228328e4dd2091c92c4428c7101c60000183073d23d70a0a2420a37b8b18000906ff97fd8eade30f72e0a2565132c731e2bdb2df408b59844783f284883f15028d419ac602216de4409992f929398f7131e1140fe50db17f502c8c8d18b0c88325a0feeec042e069607948f9c8fc4",
  )
  let flat = @hex.decode(
    "ff0a40000ae027292e0400130800680097e9285d9228328e4dd2091c92c4120d208c98b9020e4c2a4900",
  )
  let last = @hex.decode(
    "ff0a00000ae027292e0400130800640097e9285d9228328e4dd2091c92c44a0d204c9ab92083554902",
  )
  let flat_pos = 700 + ramp.length()
  let file = jxl_fixture(ramp + flat + last, extra={
    257: (4, [19]),
    273: (4, [700, flat_pos, flat_pos + flat.length()]),
    278: (4, [9]),
    279: (4, [ramp.length(), flat.length(), last.length()]),
  })
  let raw = decode(file)
  let header = decode_header(file)
  // Start assembly from the short strip, then keep both full strips
  // alive until we can place them in reverse order.
  let tail = header.decode_block(2, last)
  assert_true(header.pending is None)
  header.put_block(2, tail)
  let a = header.decode_block(0, ramp)
  let plane = header.pending.unwrap().jxl.unwrap().planes[0]
  assert_true(plane.length() > 0)
  let b = header.decode_block(1, flat)
  assert_true(
    physical_equal(plane, header.pending.unwrap().jxl.unwrap().planes[0]),
  )
  header.put_block(1, b)
  header.put_block(0, a)
  assert_true(header.pending is None)
  assert_eq(raw.to_le_bytes(), header.to_le_bytes())
  for i in 54..<114 {
    let expected = if i < 108 { 11988 } else { 43015 }
    assert_true((raw.samples[i].to_int() - expected).abs() <= 1)
  }
}

///|
test "JPEG XL precision and optional tag validation" {
  let empty = decode(jxl_fixture(jxl_mono, bits=13, extra={ 50712: (4, []) }))
  assert_eq(empty.samples[0].to_int(), 17)
  assert_true(empty.meta.compatibility.issues.any(i => i.field == "raw.50712"))
  assert_true(
    container_error(
      jxl_fixture(jxl_mono, bits=13, extra={ 50717: (4, [8192]) }),
    )
    is Invalid(_),
  )
  for
    extra in [
      { 52553: (11, [0x7f800000]) },
      { 52553: (11, [0x7fc00000]) },
      { 52553: (11, [Float::from_double(-1.0).reinterpret_as_int()]) },
      { 52553: (4, [0]) },
      { 52554: (4, [0]) },
      { 52554: (4, [10]) },
      { 52555: (4, [5]) },
      { 52555: (3, [1]) },
      { 52555: (4, [1, 2]) },
    ] {
    let raw = decode(jxl_fixture(jxl_mono, bits=13, extra~))
    assert_eq(raw.to_le_bytes(), empty.to_le_bytes())
    let m = raw.meta
    assert_eq(m.jxl_distance, None)
    assert_eq(m.jxl_effort, None)
    assert_eq(m.jxl_decode_speed, None)
    let name = if extra.contains(52553) {
      "JXLDistance"
    } else if extra.contains(52554) {
      "JXLEffort"
    } else {
      "JXLDecodeSpeed"
    }
    assert_true(m.compatibility.issues.any(i => i.field == name))
  }
  assert_true(container_error(jxl_fixture(jxl_mono, bits=8)) is Invalid(_))
  let above = jxl_fixture(jxl_mono, bits=12)
  assert_eq(inspect_dng(above).jxl_bits, Some(16))
  assert_eq(decode(above).to_le_bytes(), empty.to_le_bytes())
}

///|
test "JPEG XL 12-bit codes expand only for 16-bit TIFF output" {
  // libjxl 0.13 lossless, 6x5. The last row includes five ties in
  // binary32. Expected 16-bit values are from Adobe SDK 1.7.1 stage 1.
  let block = @hex.decode(
    "ff0a202018142d0208000100b8004b12a54285249642e61d0000003090de1c89442291c646229148a4b191482412696c24128944fab3c8222b4b8950",
  )
  let wide = decode(jxl_fixture(block))
  let native = decode(jxl_fixture(block, bits=12))
  assert_eq(wide.meta.jxl_bits, Some(12))
  assert_eq(wide.samples[0].to_int(), 0)
  assert_eq(wide.samples[1].to_int(), 2193)
  assert_eq(native.samples[1].to_int(), 137)
  assert_true(container_error(jxl_fixture(block, bits=10)) is Invalid(_))
  let tail = [1774, 2320, 2866, 3411, 3957, 4095]
  let expanded = [28390, 37128, 45866, 54588, 63326, 65535]
  for i in 0..<6 {
    assert_eq(native.samples[i + 24].to_int(), tail[i])
    assert_eq(wide.samples[i + 24].to_int(), expanded[i])
  }
  assert_true(container_error(jxl_fixture(block, bits=8)) is Invalid(_))
}

///|
// 6x5 sRGB ramp (60..149), cjxl -d 1 -e 4. Replace the default opsin
// matrix with binary16 coefficients and add 0.8 to its first entry.
// The last red sample would be 147 with the default matrix.
test "JPEG XL keeps the custom XYB matrix in a TIFF block" {
  let block = @hex.decode(
    "ff0a20000a443de91db9285650788da828366ab82d28f9a778b378b378336e0772477387140600130801009c006713285dc2d86c2f0c1212ce60e36a013707c41920854a12091177bb2340089adfad3b00054000",
  )
  let image = decode(jxl_rgb_fixture(block))
  let tail = [186, 143, 144, 189, 146, 147, 191, 148, 148]
  for i, v in tail {
    assert_eq(image.samples[81 + i].to_int(), v)
  }
}

///|
// The Modular LF input contains NaN. The VarDCT frame that consumes
// it is otherwise complete (gray-lf-nan in tools/verify_jxl_half.py).
test "JPEG XL reports a non-finite low-frequency sample" {
  let block = @hex.decode(
    "ff0a28104640d1220a00000028004b188b1542828003c007e00310020018016713285d9208a590c45102eae02a49a4553d6cbb1d4cb8883cf10f77ef1efd7a344e4fc77abecc75d9a4b4292d57d5dc2264a688ee48f06e22652448071c02a9878403a49110",
  )
  assert_true(
    (Ok(decode_jxl_float(block, 6, 6, 1)) catch { e => Err(e) })
    is Err(Invalid("non-finite JPEG XL sample")),
  )
}

///|
fn jxl_rgb_fixture(block : Bytes, bits~ : Int32 = 8) -> Bytes {
  jxl_fixture(block, extra={
    258: (3, [bits, bits, bits]),
    262: (3, [34892]),
    277: (3, [3]),
    50714: (3, [0, 0, 0, 0, 0, 0]),
  })
}

///|
// libjxl 0.13, 6x5 ramp of RGB samples 45*i, distance 1. The last two
// pixels are from Adobe SDK 1.7.1 stage 1 and djxl's 16-bit PNG.
test "JPEG XL widens 12-bit sRGB VarDCT to the TIFF sample depth" {
  let block = @hex.decode(
    "ff0a202098090013080100c4006713285d9228328e4dd2091c92c432b07169d80000009839230eb05692484eb4f3be900cc030d8f9eb6ef36a106400d005",
  )
  let native = decode(jxl_rgb_fixture(block, bits=12))
  let wide = decode(jxl_rgb_fixture(block, bits=16))
  assert_eq(wide.meta.jxl_bits, Some(12))
  let codes = [3768, 3824, 3854, 3883, 3939, 3969]
  let expanded = [60309, 61201, 61682, 62146, 63042, 63526]
  for i in 0..<6 {
    assert_eq(native.samples[84 + i].to_int(), codes[i])
    assert_eq(wide.samples[84 + i].to_int(), expanded[i])
  }
}

///|
// A synthetic 6x5 RGB Modular stream encoded losslessly at 12 bits.
// The stored samples index a 4096-entry curve. Expanding 256 to 4097
// before lookup would incorrectly select the last entry.
test "JPEG XL uses the original 12-bit code for a full 12-bit linearization table" {
  let block = @hex.decode(
    "ff0a20201850b4080800010070004b188b15c229e26ec525ea022100c432cb3ed3a1fd6d070068050000",
  )
  let curve = Array::makei(4096, i => (i * i * 16 + 2047) / 4095)
  curve[4095] = 65535
  let indexed = decode(
    jxl_fixture(block, extra={
      258: (3, [12, 12, 12]),
      262: (3, [34892]),
      273: (4, [700 + 2 * 4096]),
      277: (3, [3]),
      50714: (3, [0, 0, 0, 0, 0, 0]),
      50717: (4, [65535, 65535, 65535]),
      50712: (3, curve),
    }),
  )
  let wide = decode(jxl_rgb_fixture(block, bits=16))
  assert_eq(indexed.meta.jxl_bits, Some(12))
  assert_eq(indexed.meta.linearization_entries, 4096)
  assert_eq(wide.meta.linearization_entries, 0)
  let expected = @buffer.Buffer()
  for i in 0..<30 {
    let (codes, expanded) = if i == 14 {
      ([1, 137, 4095], [16, 2193, 65535])
    } else {
      ([11, 256, 2228], [176, 4097, 35656])
    }
    for c in 0..<3 {
      assert_eq(indexed.samples[3 * i + c].to_int(), codes[c])
      assert_eq(wide.samples[3 * i + c].to_int(), expanded[c])
      expected.write_uint16_le(curve[codes[c]].to_uint16())
    }
  }
  assert_eq(indexed.to_le_bytes(linearized=true), expected.to_bytes())
}

///|
// libjxl 0.13, 6x5 RGB, 16-bit Modular. Only the red sample at (2, 2)
// exceeds the TIFF depth. Adobe stage 1 keeps it. Stage 2 uses the last
// lookup entry for 1024 or clips at white when there is no table.
test "JPEG XL keeps highlight headroom until linearization" {
  let block = @hex.decode(
    "ff0a2020fc00142d020800010078004b12a5428524d642e6ad0e001c0000a00bc400f0ccbc561e0080f6900000",
  )
  let file = jxl_fixture(block, extra={
    258: (3, [10, 10, 10]),
    262: (3, [34892]),
    277: (3, [3]),
    50714: (3, [0, 0, 0, 0, 0, 0]),
    50717: (4, [65535, 65535, 65535]),
    50712: (3, Array::makei(1024, i => i * 65535 / 1023)),
    273: (4, [700 + 2 * 1024]),
  })
  let raw = decode(file)
  assert_eq(raw.samples[39].to_int(), 1023)
  assert_eq(raw.samples[42].to_int(), 1024)
  assert_eq(raw.to_le_bytes()[84:86], b"\x00\x04"[:])
  assert_eq(raw.to_le_bytes(linearized=true)[84:86], b"\xff\xff"[:])
  let partial = decode_header(file)
  partial.put_block(0, partial.decode_block(0, block))
  assert_eq(partial.to_le_bytes(), raw.to_le_bytes())
  let plain = @hex.decode(
    "ff0a2020fc00142d020800010074004b12a5428524d6463cd87e42d2aa0bc40070bcf9af2fff010068070900",
  )
  let rgb = decode(jxl_rgb_fixture(plain, bits=14))
  assert_eq(rgb.samples[42].to_int(), 16385)
  let source = LinearSource::new(rgb, [1.0, 1.0, 1.0], false)
  assert_eq(source.sample(42, 1, 1, 0), 1.0)
}

///|
// libjxl 0.13, 16-bit Modular RGB. Both highlights exceed even a 14-bit
// white level by more than 1/32. SDK stage 1 keeps every code unchanged.
test "JPEG XL preserves the full 16-bit range above nominal white" {
  let block = @hex.decode(
    "ff0a2020fc00142d020800010090004b12a54285241627aadbde130aa1982bdd056200b89cbe5f92f1ac0904d8d5db63350700",
  )
  for bits in [10, 12, 14] {
    let rgb = decode(jxl_rgb_fixture(block, bits~))
    let light = LinearSource::new(rgb, [1.0, 1.0, 1.0], false)
    for i in 0..<90 {
      let code = match i / 3 {
        0 => [1, 0, 123][i]
        13 => 17600
        14 => 65535
        _ => 12
      }
      assert_eq(rgb.samples[i].to_int(), code)
      if code > 16383 {
        assert_eq(light.sample(i / 3 * 3, i / 3 % 6, i / 18, i % 3), 1.0)
      }
    }
  }
}

///|
// cjxl -d 0.5 -e 4, RGB(16800, 8100, 5228), BT.2100 primaries. Exercise
// both the direct linear XYB path and the separate transfer-function path.
test "JPEG XL checks XYB highlights per channel" {
  let linear = @hex.decode(
    "ff0a2020fc24e4d12200130800680097e9285dc2d86c2f0c1212ce60e3426237477d64ed01a4a82401",
  )
  let srgb = @hex.decode(
    "ff0a2020fc24e4712300130800680097e9285dc2d86c2f0c12128e60e342e19b331c513b8014952400",
  )
  for
    (block, rgb) in [(linear, [16848, 8101, 5225]), (srgb, [16773, 8091, 5101])] {
    let raw = decode(jxl_rgb_fixture(block, bits=14))
    for i in 0..<90 {
      assert_true((raw.samples[i].to_int() - rgb[i % 3]).abs() <= 1)
    }
  }
}

///|
test "JPEG XL auxiliary channels do not add TIFF planes or unpremultiply colors" {
  // libjxl 0.13 lossless, 6x5. The depth plane cycles through 1,2,3.
  // In the second image alpha is 127 and the RGB codes are premultiplied.
  let depth = @hex.decode(
    "ff0a20203001240800100050004b12a54285240a8d882f2003c01843bd5e000000",
  )
  let premul = @hex.decode(
    "ff0a202030004a0800100070004b12a5428524d2a37ae91c0000805f40068035abed3debea00000000",
  )
  let a = decode(jxl_rgb_fixture(depth))
  let b = decode(jxl_rgb_fixture(premul))
  for i in 0..<90 {
    assert_eq(a.samples[i].to_int(), i % 3 + 1)
    assert_eq(b.samples[i].to_int(), ((i + i / 3) % 3 + 1) / 2)
  }
}

///|
// The same half-strength red spot over RGB and XYB. The SDK composites
// the latter in linear light, before the sRGB curve and 8-bit dithering.
test "JPEG XL spot colors follow the source transform and output quantization" {
  let rgb_spot = @hex.decode(
    "ff0a20203002008007000000000047020800100050004b12a54285240a8d882f2003c01843bd5e000000",
  )
  let xyb_spot = @hex.decode(
    "ff0a2020300200800700000000006702004c80100084006713285d92282237cf54750e020f49e20865b71ea4a9b6000000989f067f952400",
  )
  for
    (block, expected) in [
      (
        rgb_spot,
        @hex.decode(
          "010203020203030203010203020203030203020203020203020203020203020203020203010203020203030203010203020203030203010203020203020203010203020203030203010203020203030203020203020203020203",
        ),
      ),
      (
        xyb_spot,
        @hex.decode(
          "0702030e02031202030702040d02031202040702030d02041202040802040d02041202030703040d02041302030702030d03041302040702040e02031202040702030d02041202030702030d02041302040702040d0204120204",
        ),
      ),
    ] {
    let raw = decode(jxl_rgb_fixture(block))
    for i in 0..<90 {
      assert_eq(raw.samples[i].to_int(), expected[i].to_int())
    }
  }
}

///|
test "JPEG XL skips exactly one preview with its own dimensions and TOC" {
  // libjxl Modular. An 8x8 preview (all 22) precedes a 16x16 RGB image.
  let preview = @hex.decode("0800010040004b12a54205522c6bfd0f80aad0aa0901")
  let frame = @hex.decode(
    "080001005c004b124709a5130421050e88716230e6000cc56715300900",
  )
  for head in ["ff0a438438c0013101", "ff0a438438023101", "ff0a43840510404c"] {
    let stream = @hex.decode(head) + preview + frame
    assert_eq(check_jxl(stream, 16, 16, 8, 3), 8)
    let rgb = decode_jxl(stream, 16, 16, 8, 3)
    for i in 0..<(16 * 16 * 3) {
      assert_eq(rgb[i].to_int(), 4 + i % 3)
    }
  }
  // The main image has four groups. The preview still has just one.
  let big = @hex.decode("ff0af81f61412026") +
    preview +
    @hex.decode(
      "0802010038010000400664400664002b59918282c23d3b817395ccbf04459a83d7c8d737b9b177c543fcc7bbfb346b5caf1eedeaef7b3036f757a07ceed93ff57ab697fa7aff25f25084894db27d3b0b2970408c1b83b10700006002000314b008409e277fae7cf948ee53287fae7cd9b1fbe42180020314b008409e277fae7cf948ee53287fae7cd9b1fbe42180020314b008409e277fae7cf948ee53287fae7cd9b1fbe42180020314b008409e277fae7cf948ee53287fae7cd9b1fbe4218002",
    )
  assert_eq(check_jxl(big, 512, 512, 8, 3), 8)
  assert_eq(decode_jxl(big, 512, 512, 8, 3)[512 * 512 * 3 - 1].to_int(), 6)
  let head = @hex.decode("ff0a438438c0013101")
  let good = head + preview + frame
  for
    bad in [
      head + preview,
      head + preview[:21].to_owned(),
      head + b"\x0a" + preview[1:].to_owned() + frame,
      good[:good.length() - 1].to_owned(),
      good + b"\x00",
    ] {
    assert_true(
      (Ok(check_jxl(bad, 16, 16, 8, 3)) catch { e => Err(e) })
      is Err(Invalid(_)),
    )
  }
}

///|
// libjxl 0.13 Modular. Adobe SDK stage 1 returns the final 6x5 canvas.
// The first crop starts at (2, 1). The second starts outside at (-1, -1).
test "JPEG XL clips a frame to its canvas and clears uncovered pixels" {
  let part = decode(
    jxl_rgb_fixture(
      @hex.decode(
        "ff0a2020100908200408308000040034004b12a54285240a89f1000c0200",
      ),
    ),
  )
  let neg = decode(
    jxl_rgb_fixture(
      @hex.decode(
        "ff0a2020100908200104400001040060004b12a54285240e52002f101080ffffff1f000000208c3100",
      ),
    ),
  )
  for y in 0..<5 {
    for x in 0..<6 {
      for c in 0..<3 {
        let i = (y * 6 + x) * 3 + c
        let inside = 2 <= x && x < 5 && 1 <= y && y < 3
        assert_eq(part.samples[i].to_int(), if inside { 1 + c } else { 0 })
        let code = if x < 3 && y < 3 {
          1 + c + 4 * ((y + 1) * 4 + x + 1)
        } else {
          0
        }
        assert_eq(neg.samples[i].to_int(), code)
      }
    }
  }
}

///|
// Replace or add a 3x2 rectangle over the first displayed frame (slot 1).
test "JPEG XL composites the last frame with its references" {
  let replace = @hex.decode(
    "ff0a20204131008809080009000058004b12a54285240a89f1000c00000002000000000000000820040830800015003c004b12a5428524922518f6002c100000",
  )
  let add = @hex.decode(
    "ff0a20204131008809080009000058004b12a54285240a89f1000c00000002000000000000000820040830804015003c004b12a5428524922518f6002c100000",
  )
  for (block, sum) in [(replace, false), (add, true)] {
    let raw = decode(jxl_rgb_fixture(block))
    for i in 0..<90 {
      let x = i / 3 % 6
      let y = i / 18
      let old = 1 + i % 3
      let value = if 2 <= x && x < 5 && 1 <= y && y < 3 {
        24 + i % 3 + (if sum { old } else { 0 })
      } else {
        old
      }
      assert_eq(raw.samples[i].to_int(), value)
    }
  }
  // A half-transparent foreground gives fractional 8-bit values.
  let alpha = @hex.decode(
    "ff0a20204131005813080090000058004b12a542055260036224633093074010dac304fcd40708801020c000022251010048004b12a5428524166860b0c007600201e00000",
  )
  let mixed = decode(jxl_rgb_fixture(alpha))
  let expected = @hex.decode(
    "0102030102030102030102030102030102030102030102030c0e0f0d0e0f0c0d0f0102030102030102030d0e0e0c0d0e0d0e0f010203010203010203010203010203010203010203010203010203010203010203010203010203",
  )
  for i in 0..<90 {
    assert_eq(mixed.samples[i].to_int(), expected[i].to_int())
  }
  let short = replace[:replace.length() - 1].to_owned()
  assert_true(container_error(jxl_rgb_fixture(short)) is Invalid(_))
}

///|
test "JPEG XL checks frame, channels and precision before sample allocation" {
  // libjxl 0.13, animation header and exactly one 6x5 RGB frame.
  let still = @hex.decode(
    "ff0a202041310088090800050058004b12a54285240a89f1000c0000000200000000000000",
  )
  let rgb_still = decode(jxl_rgb_fixture(still))
  for i in 0..<90 {
    assert_eq(rgb_still.samples[i].to_int(), i % 3 + 1)
  }
  let mono8 = b"\xff\x0a\x20\x20\x10\x14\x37\x02\x08\x00\x01\x00\x44\x00\x4b\x18\x8b\x15\x0a\x15\x5b\xa0\x4f\xe0\xce\xe0\x25\x3d\xf0\x92\x00"
  let animated = b"\xff\x0a\x20\x20\x41\x13\x00\x08\x8a\x5b\x02\x08\x00\x01\x00\x44\x00\x4b\x18\x8b\x15\x0a\x15\x5b\xa0\x4f\xe0\xce\xe0\x25\x3d\xf0\x92\x00\x08\x00\x05\x00\x54\x00\x4b\x18\x8b\x15\x0a\x1d\x21\xf3\xb2\x27\x7c\xde\xc1\xba\x2e\x56\x89\xac\x14\x16\x11"
  let floating = b"\xff\x0a\x20\x20\x46\x40\xd1\x22\x08\x00\x01\x00\x38\x00\x4b\x18\x8b\x15\xc2\x79\xc1\x4f\x00\x1c\x00\x00\x00\x00"
  let alpha = b"\xff\x0a\x20\x20\xfc\x08\x7e\x00\x28\x5a\x04\x08\x00\x10\x00\xf8\x00\x4b\x38\x68\x98\xc2\x83\xf7\x25\x14\x02\x24\xbc\x32\xa8\x53\x65\x35\x14\xcc\xae\xe7\xea\x20\x17\x10\x0f\xe0\x8a\x0f\xfb\xcd\xd4\x7e\x35\x85\xae\x7d\xed\x6b\xcf\x52\x6a\xff\x0b\x3b\xa9\x7d\xed\x6b\x8f\x5e\x86\x87\x83\xa4\x11\x42\x8c\xf4\x32\x42\x08"
  assert_true(container_error(jxl_fixture(mono8)) is Invalid(_))
  let last = decode(jxl_fixture(animated, bits=8))
  for i in 0..<30 {
    assert_eq(last.samples[i].to_int(), i + 30)
  }
  // The second frame replaces the first. Its intact samples must not mask
  // a corrupt first group whose header and length are still valid.
  let bad = animated[:17].to_owned() + b"\xff" + animated[18:].to_owned()
  let corrupt = jxl_fixture(bad, bits=8)
  ignore(inspect_dng(corrupt))
  assert_true((Ok(decode(corrupt)) catch { e => Err(e) }) is Err(Invalid(_)))
  assert_true(container_error(jxl_fixture(floating)) is Invalid(_))
  // The RGB planes of RGBA do not fit a single-channel CFA. They do fit
  // LinearRaw. Adobe stage 1 keeps every color sample and skips the alpha.
  let rgb = decode(jxl_rgb_fixture(alpha, bits=16))
  for i in 0..<90 {
    assert_eq(rgb.samples[i].to_int(), 17 + (i + i / 3) * 251)
  }
  assert_true(container_error(jxl_fixture(alpha)) is Invalid(_))
  assert_true(
    container_error(jxl_fixture(jxl_mono, extra={ 256: (4, [7]) }))
    is Invalid(_),
  )
  assert_true(
    (Ok(check_jxl(jxl_mono, 6, 5, 16, 3)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
  assert_eq(decode(jxl_fixture(mono8, bits=8)).samples[29], 29)
  for i in 1..<jxl_mono.length() {
    assert_true(
      container_error(jxl_fixture(jxl_mono[:i].to_owned())) is Invalid(_),
    )
  }
  assert_true(container_error(jxl_fixture(jxl_mono + b"\x00")) is Invalid(_))
}

///|
test "JPEG XL skips a separate preview before the first main frame" {
  // A 4x4 lossless Modular preview with values 0..15. The two headers
  // encode its width explicitly, then implicitly with a 1:1 ratio.
  let preview = b"\x08\x00\x01\x00\x34\x00\x4b\x18\x8b\x15\x0a\x15\x5b\xa0\x4f\x38\xd8\x58\x00"
  for
    head in [
      b"\xff\x0a\x20\x20\x21\x06\x30\xf0\x03\x14\xad\x04", b"\xff\x0a\x20\x20\x21\x86\xf0\x03\x14\xad\x04",
    ] {
    let frames = head + preview
    let raw = decode(jxl_fixture(frames + jxl_mono[8:].to_owned()))
    for i in 0..<30 {
      assert_eq(raw.samples[i].to_int(), 17 + i * 251)
    }
    for n in head.length()..<=frames.length() {
      assert_true(
        container_error(jxl_fixture(frames[:n].to_owned())) is Invalid(_),
      )
    }
  }
}

///|
test "JPEG XL blocks stay in storage order for all eight codestream orientations" {
  let main = jxl_mono[8:].to_owned()
  let reference = decode(jxl_fixture(jxl_mono))
  let displayed = reference.develop(stage=Sensor)
  for i in 0..<8 {
    // Explicit extra fields flag, followed by the three orientation bits.
    let flags = Bytes::from_array([(1 + 2 * i).to_byte()])
    let block = b"\xff\x0a\x20\x20" + flags + b"\x3f\x40\xd1\x4a" + main
    let file = jxl_fixture(block)
    let raw = decode(file)
    assert_eq(raw.meta.orientation, 6)
    assert_eq(raw.to_le_bytes(), reference.to_le_bytes())
    let image = raw.develop(stage=Sensor)
    assert_eq((image.width, image.height), (displayed.width, displayed.height))
    assert_eq(image.pixels, displayed.pixels)
    let header = decode_header(file)
    header.put_block(0, header.decode_block(0, block))
    assert_eq(header.to_le_bytes(), reference.to_le_bytes())
  }
}

///|
test "JPEG XL boxes, fragments, duplicates and incomplete streams" {
  let signature = b"\x00\x00\x00\x0c\x4a\x58\x4c\x20\x0d\x0a\x87\x0a\x00\x00\x00\x14\x66\x74\x79\x70\x6a\x78\x6c\x20\x00\x00\x00\x00\x6a\x78\x6c\x20"
  fn part(index : UInt32, data : BytesView) -> Bytes {
    let out = @buffer.Buffer()
    out.write_int_be(data.length() + 12)
    out.write_bytesview(b"jxlp")
    out.write_uint_be(index)
    out.write_bytesview(data)
    out.to_bytes()
  }
  let first = part(0, jxl_mono[:15])
  let last = part(0x80000001, jxl_mono[15:])
  let complete = b"\x00\x00\x00\x00jxlc" + jxl_mono
  let boxed = b"\x00\x00\x00\x49jxlc" + jxl_mono
  // Only the container reader sees this box (printf '<description/>' | brotli).
  let xml = b"\x00\x00\x00\x1abrobxml \x1f\x0d\x00\xf8\x25\x5f\x78\x7c\x4a\x12\x64\xe2\x86\x63"
  let container = signature + xml + boxed
  let full = @jxl.JxlImage::builder().read(container)
  assert_eq(full.aux_boxes().first_xml().unwrap(), b"<description/>")
  let bare = @jxl.JxlImage::builder().read_codestream(
    jxl_codestream(container[:]),
  )
  assert_true(bare.aux_boxes().first_xml().is_not_found())
  assert_true(bare.aux_boxes().first_exif().is_not_found())
  assert_true(bare.jpeg_reconstruction_status() is Unavailable)
  for
    stream in [
      first + last,
      complete,
      boxed,
      b"\x00\x00\x00\x01jxlc\x00\x00\x00\x00\x00\x00\x00\x51" + jxl_mono,
    ] {
    let dng = decode(jxl_fixture(signature + stream))
    assert_eq(dng.samples[29], 7296)
  }
  let expected = decode(jxl_fixture(jxl_mono)).to_le_bytes()
  for stream in [boxed, first + last] {
    for n in [1, 2, 3, 16] {
      let raw = reassemble(jxl_fixture(signature + stream + Bytes::make(n, 0)))
      assert_eq(raw.to_le_bytes(), expected)
      assert_eq(
        raw.meta.compatibility.issues
        .filter(i => i.field == "StripByteCounts")
        .length(),
        1,
      )
    }
  }
  for
    stream in [
      first,
      first + b"\x00\x00",
      last,
      first + first + last,
      first + last + first,
      first + complete,
      boxed + boxed,
      boxed + last,
      boxed + b"\x00\x00\x01",
      boxed + b"\x00\x00\x00\x08xml",
      boxed[:boxed.length() - 1].to_owned(),
      complete + b"\x00",
      b"\x00\x00\x00\x01jxlc",
      b"\xff\xff\xff\xffjxlc",
      b"\x00\x00\x00\x01jxlc\xff\xff\xff\xff\xff\xff\xff\xff",
    ] {
    assert_true(container_error(jxl_fixture(signature + stream)) is Invalid(_))
  }
}

///|
// 6x5 cjxl -d 1 -e 3, 16-bit PNM. References are unscaled djxl
// outputs in the original Grey HLG, Rec. 2100 HLG and sRGB spaces.
test "JPEG XL original curves handle monochrome HLG, black and saturated sRGB" {
  fn check(
    stream : Bytes,
    planes : Int32,
    expected : Array[Int32],
  ) -> Unit raise {
    assert_eq(check_jxl(stream, 6, 5, 16, planes), 16)
    assert_false(
      jxl_modular(stream, 6, 5, planes, Integer(make_samples(30 * planes), 16)),
    )
    let samples = decode_jxl(stream, 6, 5, 16, planes)
    assert_eq(samples.length(), expected.length())
    for i, value in expected {
      assert_true((samples[i].to_int() - value).abs() <= 1)
    }
  }
  check(
    b"\xff\x0a\x20\x20\x01\x3f\x49\x19\x08\xf4\x18\x00\x00\x00\x00\x02\x00\x13\x08\x01\x00\xdc\x00\x67\x13\x28\x5d\x92\x28\x32\x8e\x4d\xd2\x09\x1c\x92\xc4\x42\x0d\x20\x0a\x9a\xb9\x07\x83\x55\x49\x62\x05\x28\x6f\xf7\x6f\xab\x21\x54\x09\x02\xda\xfd\xf9\xdd\xec\xf2\xed\xb1\x2a\x52\xee\x6d\x2d\xb0\x0c\x10\x39\x6c\x00\x01",
    1,
    [
      0, 4023, 5362, 6684, 8337, 11382, 13214, 15456, 17491, 19610, 21801, 24996,
      26917, 29362, 31461, 33563, 35706, 38492, 39472, 41852, 44066, 46230, 48447,
      50891, 53151, 55200, 57440, 59643, 61759, 63764,
    ],
  )
  check(
    b"\xff\x0a\x20\x20\x01\x3f\x09\x79\x06\x02\x3d\x06\x00\x00\x00\x80\x00\x13\x08\x01\x00\x70\x00\x67\x13\x28\x5d\x92\x28\x32\x8e\x4d\xd2\x09\x1c\x92\x44\x82\x06\x48\xc1\xcc\x61\xb0\x2a\x49\x94\x1a\x5a\x77\x0c",
    3,
    [
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1320, 1320, 1320, 1491,
      1491, 1491, 1491, 1491, 1491, 1491, 1491, 1491, 1491, 1491, 1491, 1491, 1491,
      1491, 3074, 3074, 3074, 3074, 3074, 3074, 3074, 3074, 3074, 3074, 3074, 3074,
      3074, 3074, 3074, 3074, 3074, 3074, 4000, 4000, 4000, 3966, 3966, 3966, 3966,
      3966, 3966, 3966, 3966, 3966, 3966, 3966, 3966, 3966, 3966, 3966, 4313, 4313,
      4313, 4338, 4338, 4338, 4338, 4338, 4338, 4338, 4338, 4338, 4338, 4338, 4338,
      4338, 4338, 4338,
    ],
  )
  check(
    b"\xff\x0a\x20\x20\xfc\x64\x02\x00\x13\x08\x01\x00\x84\x01\x67\x13\x28\x5d\x92\x28\x32\x8e\x4d\xd2\x09\x1c\x92\xc4\x2a\x8c\x71\x61\x6c\x00\x00\x00\x66\xee\x91\xc1\x5a\x21\x05\x12\x01\xd4\x2e\x23\x45\xc6\x18\x23\x25\x95\x31\x46\x4e\xbf\x01\x20\x50\xf8\x3d\xf3\x5f\x8c\xbf\x0e\xe5\xb6\xa4\xfe\x3d\xdd\xab\x1b\x43\xc1\x27\x98\x50\x0e\xcf\x97\x29\xf0\xad\xdc\x8a\xdd\x0c\xed\x5c\xf0\x20\x2c\xed\x5b\x8d\xa0\xb4\x21\x0d\x05\xd8\x52\x21\x8b\x14\xfc\x06",
    3,
    [
      202, 531, 1381, 4736, 5559, 6399, 5875, 9663, 10310, 10971, 13522, 14229, 16431,
      17318, 18130, 19051, 20372, 21176, 26204, 24627, 25618, 25440, 30666, 31334,
      34390, 32266, 33322, 28075, 40146, 40579, 50536, 39154, 40828, 39003, 47044,
      47659, 52949, 48181, 49447, 54069, 55110, 56082, 60505, 55778, 57062, 63012,
      59467, 60696, 60009, 15224, 22015, 10037, 3371, 5042, 7853, 9022, 9799, 10600,
      12857, 13576, 18474, 18196, 19080, 18280, 21707, 22411, 25093, 24873, 25786,
      27538, 30850, 31608, 29575, 34894, 35577, 37962, 37659, 38635, 44240, 40265,
      41460, 49968, 42954, 44342, 42398, 51970, 52539, 53767, 51771, 52892,
    ],
  )
}

///|
// Top-left 16x16 of verify_jxl_depth.pattern(16, True), cjxl 0.13
// -d 0.5 -e 7, default sRGB. Adobe stage 1 and djxl agree here.
test "JPEG XL 16-bit sRGB preserves inverse-transform precision" {
  let stream = b"\xff\x0a\x43\xf0\x93\x50\x5c\x08\x00\x25\x08\x00\x7c\x06\x77\x3f\xc8\x5d\xc2\xd8\x6c\x2f\x0c\x12" +
    b"\x12\x0e\x89\x6e\x5e\xd8\x4b\xad\xf9\x6c\x78\x7c\x10\xb7\xb4\xf0\xae\xb3\xb0\xa0\x3a\xcf\x78\xa4" +
    b"\x43\x4b\x19\xa0\x42\x0a\x64\x01\xb0\xed\xb6\x95\x44\x96\xe4\x0d\x33\x5c\x1e\x11\x60\x28\x6d\xc3" +
    b"\x5a\xfe\x48\xf1\x38\xf4\xef\x4d\x8c\xef\x65\xb4\xa0\x9c\x85\xad\x9c\xbd\xc7\x5e\x20\x78\xa3\xe6" +
    b"\x2f\x94\x89\x8e\x3e\xbf\xe6\x03\xbe\x87\x04\x0f\x41\xb8\x39\xec\x83\x75\x84\x39\x0e\xbe\x6d\x1b" +
    b"\x61\x87\xef\x4a\x73\xd2\x1d\x9a\xd4\xe2\xcc\xe9\x50\x84\xf0\xaa\x14\x63\xe0\x71\xbf\x68\xc7\x0e" +
    b"\x52\xf4\x86\xff\x44\x8d\x5c\x6d\x9e\x02\x0b\xa4\xd8\x05\x36\x5a\x66\xb9\xdf\xa6\x7e\xc6\x24\x53" +
    b"\x98\x12\x0e\x09\x23\xc2\xe7\x47\x48\xfe\x0a\x58\x2f\xe7\x8d\xba\xb4\x72\x73\x4d\xc1\x20\xd4\xd9" +
    b"\x33\xd3\x2f\xc0\xcd\x95\x96\xa3\x59\xcd\xa9\xd3\x31\xf7\x91\x65\xcf\xb6\x90\x9d\x2c\x19\x9a\x87" +
    b"\x5b\xcf\x7a\x1e\x71\xfb\xed\x1a\x2b\x73\x0b\x7d\x42\xe5\x2c\x3d\x58\xc3\x4c\xd3\x18\xba\x40\x6b" +
    b"\x02\x28\xda\xda\xd5\x22\x9a\xe7\x84\x3c\xf1\x6a\x8b\x19\xfe\xd8\x4d\xee\x5d\x57\xec\x36\x0e\x24" +
    b"\xd4\x92\x7a\x3a\x7b\x8c\x9f\x0b\xcd\x73\x3f\xd3\x6b\xeb\x84\x09\xba\x0a\x47\x5c\x0a\x21\x80\x11" +
    b"\x38\xf1\x8c\xfa\x35\x21\x95\x22\x1d\x95\x2c\xe2\xbb\x17\x14\xb4\x1c\x20\xad\xc7\xe0\x8d\x8a\x2d" +
    b"\x19\x10\x24\x73\x3c\xe9\xf4\x83\xc9\x0e\x20\xc3\x2c\x89\x54\x68\x4b\x8e\x7a\x5f\xd6\x4e\x3c\x93" +
    b"\x1f\x88\xf2\xef\x21\x41\x57\x96\x63\x84\xff\x37\x91\xc6\x24\xe5\xe7\x62\xdc\xc0\x1b\x79\xd1\x1e" +
    b"\x1c\xc0\x2f\xd4\x7d\xd4\x7e\xd1\xcb\x2d\xde\xeb\xb4\x5f\x62\x04\x06\x11\x00\x9d\x98\x74\xb7\xde" +
    b"\x00\xd4\x7f\x76\x75\xc9\xc2\xa8\xb1\x4b\x5c\xa9\xa1\x5d\xac\xeb\x2a\xf0\x6e\xbd\xad\xa9\xfa\xd8" +
    b"\x66\x23\xa1\x69\xd2\xbe\x98\x46\x4d\x3b\xaa\xb3\xb5\xd9\x2d\x03\x36\x88\x3d\x84\x2a"
  let samples = decode_jxl(stream, 16, 16, 16, 3)
  assert_true((samples[753].to_int() - 398).abs() <= 1)
}

///|
// Top-left 16x16 of verify_jxl_depth.pattern(16, True), cjxl 0.13
// -d 0.5 -e 7, RGB_D65_202_Rel_HLG at 1000 nits. Adobe stage 1 and djxl agree here.
test "JPEG XL 16-bit HLG preserves inverse-transform precision" {
  let stream = b"\xff\x0a\x43\x04\xfc\x24\xe4\x19\x08\xf4\x18\x00\x00\x00\x00\x02\x00\x2d\x08\x00\xb4\x08\x77\x3f" +
    b"\xc8\x5d\xc2\xd8\x6c\x2f\x0c\x12\x12\x0e\x41\x6f\x73\x1c\xa5\x79\x10\xf9\x1d\xf6\x8d\x2d\x67\x8f" +
    b"\x06\x43\x35\xf4\x79\xf9\x3d\x90\xa0\x24\x84\x14\x80\x0a\x29\x90\x08\xdb\xae\xdd\xe0\x90\xdd\x56" +
    b"\x12\x6f\xd0\x3f\x19\x00\xc0\xdd\xa8\xdd\x49\x0c\x05\x53\xea\x7d\x7f\xfa\x16\x61\x5b\x66\x23\xf7" +
    b"\xeb\x62\xec\xdf\xe1\xa7\xc4\x8f\xc5\x03\x43\xf6\x7b\x9f\xae\x34\xe6\x42\x82\xeb\x6f\x27\xf6\x5e" +
    b"\x22\x3e\xff\x01\xe3\x53\xf2\xa7\xaf\x94\x9a\xcc\xdc\xd9\x12\x85\xc2\x40\xd6\x6d\xf9\xcd\x7a\x49" +
    b"\xf9\x5f\x25\xce\x1d\x2d\x50\x1e\x7b\x4f\x5e\xcf\x2f\xb1\x1c\xd5\x1a\xd0\x65\x01\x55\xd4\x9a\x8a" +
    b"\x17\x88\x21\x79\x49\xea\xa3\xfd\x1e\x49\x3b\x38\x02\x4e\x11\x0a\xe2\x56\x18\xe7\xb2\xa1\x92\x3e" +
    b"\x70\x83\x2f\x74\x78\xf9\x20\x8a\xf5\x41\xbb\x0b\x38\x6d\xa5\x3b\xb6\xc5\x0d\x84\xe5\x57\x0e\x73" +
    b"\xe9\xf3\xfd\x82\xe6\x16\xef\xac\x1c\x66\xf5\x7e\x34\x94\x5f\xc2\x32\xc8\x9e\x20\xe3\x71\xf8\xb3" +
    b"\xcc\xda\xdf\x2a\x11\x80\x13\x17\x2e\xbf\x3e\x1f\x86\x07\xb4\xb4\x38\x9b\x70\xb9\xa8\xd2\x2d\xa6" +
    b"\xff\xa0\x17\x97\x0f\xcc\xa9\xab\x7f\x68\xe1\x6c\x69\x47\xe3\xec\x70\xde\x20\xd8\x2b\xfb\x98\x4b" +
    b"\x58\x2f\x41\xe2\x4b\xf2\xd0\x75\x29\x1f\x33\x19\x0f\x90\xf1\x44\xcb\x30\x45\x6d\x47\x2e\x84\xa1" +
    b"\x02\x80\x0c\x3e\x23\xa6\xd5\x91\x90\x19\x22\x93\x32\x8f\x91\x45\x97\x50\x4a\x79\xa9\x9f\x33\x6f" +
    b"\x15\xc0\x1b\x43\x43\xb8\x0e\x03\xd4\x05\xd1\xe5\xc6\xff\xd4\xbb\x6e\x54\xb2\xe6\x27\xdd\x31\x7b" +
    b"\x36\xc1\xd9\xdc\xeb\x47\x92\xdb\x55\xa9\x94\x18\x3a\x7e\xe3\x78\x82\x9b\x74\x44\x51\x58\x6a\x76" +
    b"\xbd\xa3\x8f\xa1\x90\x75\x86\x27\x95\xfd\x16\x82\x17\x8c\x49\x8e\x8b\x63\x59\x27\x98\xf7\x5d\x62" +
    b"\x18\x8e\xd2\x31\x3e\x91\x01\x48\xb7\x5f\x54\xbd\x53\x48\x60\x05\xbe\x23\xb5\x6d\x69\xe2\xac\xf6" +
    b"\x2d\x6b\xfe\x04\x11\x4a\x56\x1d\x58\xf5\x02\x46\xf6\xf4\x74\xf0\x18\x21\xed\x0a\xa9\x68\xcd\xea" +
    b"\xb6\xea\x5e\x1e\xc5\x0a\xb6\x1f\x79\x51\x28\xf7\x1f\x57\x5c\xbc\x44\x95\x7d\xd0\x00\xd3\xcf\x36" +
    b"\x1e\x7b\x5f\x1e\x20\x82\x88\xe2\x78\x00\xbd\x0b\x74\xae\xa0\x75\x84\xd5\xa0\xa6\xb0\x74\x29\xde" +
    b"\x84\x4b\xd1\xae\xea\x7a\x4d\xdd\xa6\xf6\x6d\x45\xb6\x17\x62\xe5\x50\x74\xab\xe3\x94\xec\x71\x93" +
    b"\xc4\x6f\x4b\x10\x43\x38\x35\x1b\x74\x8d\x5c\x83\xda\x7e\x70\xcf\x46\x01\xc4\x38\xa0\x8b\x72\xb5" +
    b"\x99\xa3\x61\x38\xc1\x03\x53\x40\x1d\x5a\x50\x8a\x2c\x34\x43\x13\x00\x6e\xdd\xe7\xf7\x08\xe1\x0d" +
    b"\x29\x00\x00"
  let samples = decode_jxl(stream, 16, 16, 16, 3)
  assert_true((samples[488].to_int() - 12578).abs() <= 1)
}

///|
// cjxl 0.13.0 -e 8 -d 0 --patches=1. The 7x6 ReferenceOnly frame
// supplies patches for the only visible frame (36x36, Modular).
test "JPEG XL cropped patch reference in a still image" {
  fn check(stream : Bytes, planes : Int32) -> Unit raise {
    assert_eq(check_jxl(stream, 36, 36, 16, planes), 16)
    let decoded = decode_jxl(stream, 36, 36, 16, planes)
    for i in 0..<(36 * 36) {
      let x = i % 12
      let y = i / 36 % 12
      for c in 0..<planes {
        let value = if x >= 2 && x < 8 && y >= 2 && y < 8 {
          1234 + 1289 * ((y - 2) * 6 + x - 2) + 1000 * c
        } else {
          0
        }
        assert_eq(decoded[i * planes + c].to_int(), value)
      }
    }
  }
  check(
    b"\xff\x0a\x18\x11\xfc\x00\xc5\x85\x0c\xc8\x01\x06\x07\x00\x78\x00\x4b\x18\x8b\x0d\x01\x12\x5e\x19\x36\xc6\xa6\x27\x5c\xe3\x17\x34\x21\x4d\x24\x54\x1e\xfb\xb7\x6c\x7c\xb8\x5c\xe3\x4f\x2e\x58\x00\x10\x00\x70\x00\x12\x8a\x70\x9c\x76\x0c\xdb\x76\x90\x44\x28\x42\x85\xff\x44\x28\x42\x85\xff\x44\x28\x42\x2d\x61\x2c\x56\x08\x06",
    1,
  )
  check(
    b"\xff\x0a\x18\x11\xfc\x00\x14\x17\x02\x0c\xc8\x01\x06\x07\x00\xac\x00\x4b\x28\xb0\x6d\xb4\x8f\xc2\xef\x28\x28\x04\x48\x78\x67\xdd\xe1\x96\x58\xb4\xeb\x79\x8a\x74\x81\x20\x01\x4c\x1a\x4b\xe8\x9e\x0d\xfd\x13\x44\x18\x96\x2f\xb9\x94\xe0\x52\x09\x58\x00\x10\x00\x70\x00\x12\x8a\x70\x9c\x76\x0c\xdb\x76\x90\x44\x28\x42\x85\xff\x44\x28\x42\x85\xff\x44\x28\x42\x2d\x61\x2c\x56\x08\x06",
    3,
  )
}

///|
// 6x5 binary16, imagecodecs + libjxl 0.13.0 lossless. Two repeats
// of 15 values cover both signs of zero and both subnormal boundaries.
test "JPEG XL Modular preserves IEEE half values, signs and precision" {
  let half = b"\xff\x0a\x20\x20\x46\x40\xd1\x22\x08\x00\x01\x00\x28\x01\x4b\x18\x8b\x15\x42\x0a\x8a\x9d\x01\x98\xa6\xbf\x19\x00\x00\xf5\xff\xb9\xad\x34\x80\x07\x83\x72\xf3\x6c\x3a\xbc\xaf\x6a\x84\x69\x04\x8f\xd4\xbf\xe0\x9b\xb7\xff\xf7\xd8\xe4\xd7\x00\x00\x40\xff\x8f\xeb\xff\x9b\x68\x91\x6a\xec\x03\x9c\xb6\x3a\x8c\x24\xfe\x5c\x5d\x51\xaf\x07\xd8\x83\xfd\xbf\xaa\x02"
  assert_eq(check_jxl(half, 6, 5, 16, 1, sample_format=3), 16)
  let dng = numeric_fixture(16, 3, half, version=[1, 7, 0, 0], extra={
    259: (3, [52546]),
  })
  let raw = decode(dng)
  assert_eq(raw.meta.jxl_bits, Some(16))
  guard raw.data is F32(samples) else { fail("JPEG XL half precision lost") }
  let expected : Array[UInt32] = [
    0x00000000, 0x80000000, 0x33800000, 0xb3800000, 0x387fc000, 0xb87fc000, 0x38800000,
    0xb8800000, 0x477fe000, 0xc77fe000, 0x3f800000, 0x3fc00000, 0xc0000000, 0xbf000000,
    0x3eaaa000,
  ]
  assert_eq(samples.length(), 30)
  for i, v in samples {
    assert_eq(v.reinterpret_as_uint(), expected[i % 15])
  }
  let float32 = b"\xff\x0a\x20\x20\x72\x40\xd1\x22\x08\x00\x01\x00\x5c\x00\x4b\x18\x8b\x15\x42\xfa\x06\xf6\xfe\x73\x00\x00\x80\x3f\x00\x00\x0a\x03\x40\xd5\x00\x00\x00"
  let nan = b"\xff\x0a\x20\x20\x46\x40\xd1\x22\x08\x00\x01\x00\x38\x00\x4b\x18\x8b\x15\x42\x82\x02\x70\x0a\xf0\x01\x00\x00\x00"
  let infinity = b"\xff\x0a\x20\x20\x46\x40\xd1\x22\x08\x00\x01\x00\x38\x00\x4b\x18\x8b\x15\x42\x82\x02\x70\x02\xe0\x01\x00\x00\x00"
  assert_true(
    (Ok(check_jxl(float32, 6, 5, 16, 1, sample_format=3)) catch { e => Err(e) })
    is Err(Unsupported(_)),
  )
  assert_true(
    (Ok(check_jxl(jxl_mono, 6, 5, 16, 1, sample_format=3)) catch {
      e => Err(e)
    })
    is Err(Invalid(_)),
  )
  for block in [infinity, nan] {
    assert_true(
      (Ok(decode_jxl_float(block, 6, 5, 1)) catch { e => Err(e) })
      is Err(Invalid(_)),
    )
  }
}

///|
// Constant 6x5 RGB16 images in BT.2100 primaries, cjxl -e 4.
// DCI 600 and g0.4545455 300 at distance 0.03 lie below the black
// threshold. PQ 4200 at distance 0.5 and 1000 nits lies near the
// switch between libjxl's two rational polynomials.
test "JPEG XL near-black DCI, gamma and PQ match djxl" {
  fn check(hex : String, expected : Int32) -> Unit raise {
    let block = @hex.decode(hex)
    assert_eq(check_jxl(block, 6, 5, 16, 3), 16)
    let samples = decode_jxl(block, 6, 5, 16, 3)
    for i in 0..<90 {
      assert_true((samples[i].to_int() - expected).abs() <= 1)
    }
  }
  check(
    "ff0a2020fc24e4f123001308005400ffff72e512c6667b619090506c8cde0483fba19204", 0,
  )
  check(
    "ff0a2020fc24e47ddd2a8a001308005400ffff72e512c6667b619090506c8cde0483fba19204",
    0,
  )
  check(
    "ff0a2020013f0979f4408f010000002000130800500097e9285dc2d86c2f0c12124a09b69919c4504902",
    4264,
  )
}

///|
// libjxl 0.13.0 JXL_TYPE_FLOAT in the original profile, without tone mapping.
test "JPEG XL float reconstruction retains highlights and negative residuals" {
  fn check(
    block : Bytes,
    planes : Int32,
    values : Array[(Int32, Float)],
  ) -> Unit raise {
    assert_eq(check_jxl(block, 6, 5, 16, planes, sample_format=3), 16)
    let samples = decode_jxl_float(block, 6, 5, planes)
    for pair in values {
      let (i, v) = pair
      assert_true((samples[i] - v).abs() < 0.00001)
    }
  }
  // XYB, linear BT.2100 primaries.
  check(
    b"\xff\x0a\x20\x20\x46\x09\x79\xb4\x08\x00\x13\x08\x00\x24\x01\x77\x3f\xc8\x5d\xc2\xd8\x6c\x2f\x0c\x12\x12\x0e\x61\xe3\xc2\xcf\xbb\x39\x65\x4b\x39\x1c\x43\x14\x16\xa1\x92\xc4\x02\xd0\xff\xc9\xee\xdd\xf7\x65\x31\x5a\x16\x21\xb4\xf3\x8f\xef\x5c\xed\x7d\xf9\xf9\x7a\x10\x7b\xae\x57\x47\x09\xaa\xe9\x41\x40\x05\x15\x00\xf4\xbc\xeb\xd4\xac\x00\x90\xa4\x2a\x10",
    3,
    [(0, 0.0283608), (1, 0.01338751), (2, 0.06095409), (89, 3.0010343)],
  )
  // XYB, signed sRGB transfer.
  check(
    b"\xff\x0a\x20\x20\x46\x99\x00\x13\x88\x02\x00\xf0\x00\xb5\x9f\xe0\x25\x8c\xcd\xf6\xc2\x20\x21\xe1\xac\x81\x6e\x35\xd3\xd0\xdb\x3d\x80\x10\x15\x52\x20\x0d\xac\xa8\xa8\x18\x1b\x83\x1a\x23\x23\x23\xc9\x0f\xac\xf7\xd3\x88\x7e\x27\x51\x1e\x6c\xf0\x55\x4f\xd0\x01\x32\x48\xe3\xf1\xa5\x95\x3b\x08\x35",
    3,
    [(0, 0.0005910453), (6, 1.0046457), (17, -0.12127952)],
  )
  // Non-XYB grayscale VarDCT, padded internally to 8x8.
  check(
    b"\xff\x0a\x20\x20\x46\x40\xd1\x22\x00\x40\x00\x00\xec\x02\x30\x60\x30\x60\x30\x60\x96\xe9\x28\x5d\xc2\xd8\x6c\x2f\x0c\x12\x12\x8e\x1b\x08\x5d\x33\x65\x99\xb2\x30\x89\x40\x0a\x86\xe7\xa5\xe7\xa5\xe7\x25\xc3\xf3\xd2\xf3\xd2\xf3\x92\xe1\x79\xe9\x79\xe9\x79\xc9\xf0\xbc\xf4\xbc\xf4\xbc\x64\x78\x5e\x7a\x5e\x7a\x5e\x32\x3c\x2f\x3d\x2f\x3d\x2f\x19\x9e\x97\x9e\x97\x9e\x97\x0c\xcf\x4b\xcf\x4b\xcf\x4b\x86\xe7\xa5\xe7\xa5\xe7\x25\xc3\xf3\xd2\xf3\xd2\xf3\x92\xe1\x79\xe9\x79\xe9\x79\xc9\xf0\xbc\xf4\xbc\xf4\xbc\x64\x78\x5e\x7a\x5e\x7a\x5e\x32\x3c\x2f\x3d\x2f\x3d\x2f\x19\x9e\x97\x9e\x97\x9e\x97\x0c\xcf\x4b\xcf\x4b\xcf\x4b\x86\xe7\xa5\xe7\xa5\xe7\x25\x25\x89\x95\x08\xba\xe1\x7d\x45\x42\x28\xa5\x06\x0c\x83\xf5\xbf\xf4\xcd\x6f\xf9\x9a\x3b\x94\x11\x3c\x0d\xb5\x80\x9d\x65\xa0\xb6\xf3\x1e\x66\x01\x90\x41\x02\x91\x00",
    1,
    [(0, -0.03732705), (1, 0.0138905), (29, 1.5032068)],
  )
}

///|
// libjxl 0.13.0, linear grey, Modular distance=0.5. The lower-right
// 4x4 input half bit patterns are 1 + 400 * (row * 6 + col). Toggle
// default Gabor in the frame header and decode to JXL_TYPE_FLOAT.
test "JPEG XL Modular expands zero and subnormals before filtering" {
  fn check(block : Bytes, mid : Float, last : Float) -> Unit raise {
    assert_eq(check_jxl(block, 6, 6, 16, 1, sample_format=3), 16)
    let samples = decode_jxl_float(block, 6, 6, 1)
    assert_eq(samples[0], 0.0)
    assert_true((samples[14] - mid).abs() < 1.0e-9)
    assert_true((samples[35] - last).abs() < 1.0e-8)
  }
  // EPF
  check(
    b"\xff\x0a\x28\x10\x46\x40\xd1\x22\x08\x00\x21\x00\x78\x00\x54\x00\x4b\x38\x49\x90\x44\xc6\x15\x0a\x8d\x89\x07\x00\xc0\x30\x11\x41\x66\x26\xc7\x71\x5d",
    1.87709938e-05, 0.0126037607,
  )
  // Gabor
  check(
    b"\xff\x0a\x28\x10\x46\x40\xd1\x22\x08\x00\x11\x00\x54\x00\x4b\x38\x49\x90\x44\xc6\x15\x0a\x8d\x89\x07\x00\xc0\x30\x11\x41\x66\x26\xc7\x71\x5d",
    1.9770132e-05, 0.0110064931,
  )
  // Gabor followed by EPF
  check(
    b"\xff\x0a\x28\x10\x46\x40\xd1\x22\x08\x00\x51\x00\xf0\x00\x54\x00\x4b\x38\x49\x90\x44\xc6\x15\x0a\x8d\x89\x07\x00\xc0\x30\x11\x41\x66\x26\xc7\x71\x5d",
    4.94193846e-05, 0.0108951945,
  )
}

///|
// Float32 values from djxl 0.13.0. See tools/verify_jxl_half.py for
// whole-image comparisons, including patches, splines and YCbCr.
test "JPEG XL Modular half features use expanded samples and output coordinates" {
  let body = @hex.decode(
    "4b3846dced15848a34288b9b019ce4c0490ebcc911000351ee02006906090028d206fb1f10f95fd5110224c00a",
  )
  let blend = @hex.decode("ff0a28104600458b0c000000b400") +
    body +
    @hex.decode("08400400b400") +
    body
  assert_eq(check_jxl(blend, 6, 6, 16, 3, sample_format=3), 16)
  assert_eq(decode_jxl_float(blend, 6, 6, 3)[107], 0.02520751953125F)
  let noise = @hex.decode(
    "ff0a28104640d122180010007c00082080000208208000024b38499044c6150a8d890700c03011416626c7715d",
  )
  let gray = decode_jxl_float(noise, 6, 6, 1)
  assert_true((gray[0] + 1.03993807e-6F).abs() < 1.0e-8F)
  let up = @hex.decode("ff0a58104600458b18081000dc0008208000020820800002") +
    body
  assert_eq(check_jxl(up, 12, 12, 16, 3, sample_format=3), 16)
  let rgb = decode_jxl_float(up, 12, 12, 3)
  assert_true((rgb[1] + 0.00458041532F).abs() < 1.0e-7F)
  assert_true((rgb[431] - 0.0153909177F).abs() < 1.0e-7F)
}

///|
// A one-channel Modular LF frame supplies the DC coefficient for
// a VarDCT frame whose internal transform expects three channels.
test "JPEG XL VarDCT can use a grayscale Modular half helper" {
  let block = @hex.decode(
    "ff0a28104640d1220a00000024004b188b15c279fc00c0e00310020018016713285d9208a590c45102eae02a49a4553d6cbb1d4cb8883cf10f77ef1efd7a344e4fc77abecc75d9a4b4292d57d5dc2264a688ee48f06e22652448071c02a9878403a49110",
  )
  assert_eq(check_jxl(block, 6, 6, 16, 1, sample_format=3), 16)
  let samples = decode_jxl_float(block, 6, 6, 1)
  assert_true((samples[0] - 0.499019056558609F).abs() < 1.0e-6F)
  assert_true((samples[35] - 0.5007222294807434F).abs() < 1.0e-6F)
}

///|
// Lossless 6x5, palette [1,1], index 1. With two deltas the stored value
// is a residual from West, which uses North on the first column.
test "JPEG XL adds the predictor to in-range palette deltas" {
  let delta = @hex.decode("ff0a2020fc00458b080001002800cb0258c0105e00040a08")
  let plain = @hex.decode("ff0a2020fc00458b080001002400cb0258c0105e000408")
  let image = decode(jxl_fixture(delta))
  let control = decode(jxl_fixture(plain))
  for i in 0..<30 {
    assert_eq(image.samples[i].to_int(), i % 6 + i / 6 + 1)
    assert_eq(control.samples[i].to_int(), 1)
  }
}

///|
// MA property 17 is the previous channel's sample. Four leaves trigger
// table lookup, three use the general tree. Both give RGB(1,2,3) in djxl.
test "JPEG XL MA lookup tables keep previous channels" {
  let table = @hex.decode(
    "ff0a2020fc00141702080001006c00cb0292341044da1b0000000000255f4001051470502c0c81e16038",
  )
  let tree = @hex.decode(
    "ff0a2020fc00141702080001005800cb02923410449a05000000945c4001050cc542180e0e",
  )
  for block in [table, tree] {
    let raw = decode(jxl_rgb_fixture(block, bits=16))
    for i in 0..<90 {
      assert_eq(raw.samples[i].to_int(), i % 3 + 1)
    }
  }
}

///|
// Two 6x5 layers (Replace, Add) with no animation. Encode constants 8192
// and 16384 with libjxl 0.13 at distance 1. The last two codestreams use
// 1000 nits. Adobe Stage 1 and djxl agree on all four output rasters.
test "JPEG XL blended layers are already in the signalled color space" {
  let gray = @hex.decode(
    "ff0a2020fc24c58d00130014005400b59fe0258ccdf6c22021e1a46128372761885125090013220a005800b59fe0258ccdf6c22021e1a861483707c310a34a1200",
  )
  let rgb = @hex.decode(
    "ff0a2020fc640200130014005400b59fe0258ccdf6c22021e1a46128372761885125090013220a005800b59fe0258ccdf6c22021e1a861483707c310a34a1200",
  )
  let linear = @hex.decode(
    "ff0a2020013f09450bf418000000000200130014005800b59fe0258ccdf6c22021e1ac616837e79521469524000013220a005800b59fe0258ccdf6c22021e1b06188372707434c2a4900",
  )
  let hlg = @hex.decode(
    "ff0a2020013f491908f418000000000200130014005400b59fe0258ccdf6c22021e1a0610837a731c4a892040013220a005800b59fe0258ccdf6c22021e1a861483727c010a34a1200",
  )
  for
    (block, planes, expected) in [
      (gray, 1, 24652),
      (rgb, 3, 24652),
      (linear, 3, 24563),
      (hlg, 1, 24591),
    ] {
    assert_eq(check_jxl(block, 6, 5, 16, planes), 16)
    for sample in decode_jxl(block, 6, 5, 16, planes) {
      assert_true((sample.to_int() - expected).abs() <= 1)
    }
  }
}

///|
// libjxl 0.13.0, 16x257 PGM, all uint16 samples 32768.
// cjxl gray.pgm gray.jxl -m 0 -d 1 --photon_noise_iso=100 --num_threads=0
test "JPEG XL noise mirrors the last row when the last group is one row high" {
  let block = @hex.decode(
    "ff0a00081ee027292e0410308128006cc0040c0000000000083000010518704002b59fe0258ccdf6c22021002ee05dbc18740d607900c024102f00fd88097519252580e002294900",
  )
  let raw = decode(
    jxl_fixture(block, extra={
      256: (4, [16]),
      257: (4, [257]),
      278: (4, [257]),
    }),
  )
  // djxl gray.jxl ref.pgm --num_threads=0
  for (i, expected) in [(0, 32780), (4080, 32791), (4096, 32794), (4111, 32778)] {
    assert_true((raw.samples[i].to_int() - expected).abs() <= 1)
  }
}

///|
// Two constant uint16 strips, 6x4 and 6x1. Toggle the second frame's
// Gabor flag without changing its sample payload or the TIFF layout.
test "JPEG XL checks Gabor on the short final strip" {
  let first = b"\xff\x0a\x18\x40\xfc\x00\x45\x8b\x08\x00\x01\x00\x2c\x00\x4b\x18\x8b\x15\x42\xb1\xe0\x29\x00\x00\x00"
  fn strips(flags : Bytes) -> Bytes {
    let last = b"\xff\x0a\x00\x00\x0a\xe0\x07\x28\x5a\x04\x08\x00" +
      flags +
      b"\x00\x28\x00\x4b\x18\x8b\x15\xc2\x41\x01\x4e\x09\x00"
    jxl_fixture(first + last, extra={
      273: (4, [700, 700 + first.length()]),
      278: (4, [4]),
      279: (4, [first.length(), last.length()]),
    })
  }
  for flags in [b"\x01", b"\x11"] {
    let raw = decode(strips(flags))
    assert_eq(raw.samples[23], 17)
    assert_eq(raw.samples[24], 73)
    assert_eq(raw.samples[26], 73)
    assert_eq(raw.samples[29], 73)
  }
}

///|
test "JPEG XL Modular float decoding preserves signed zero, subnormals and specials" {
  let half : @image.BitDepth = FloatSample(bits_per_sample=16, exp_bits=5)
  for code in [0, 1, 0x3ff, 0x400, 0x3c00, 0x7bff] {
    for sign in [0, 0x8000] {
      let bits = code | sign
      assert_eq(
        half.parse_integer_sample(bits).reinterpret_as_int(),
        expand_float(bits, 16).reinterpret_as_int(),
      )
    }
  }
  assert_true(half.parse_integer_sample(0x7c00).is_inf())
  assert_true(half.parse_integer_sample(0xfc00) < -1.0e30F)
  assert_true(half.parse_integer_sample(0x7e00).is_nan())
  let single : @image.BitDepth = FloatSample(bits_per_sample=32, exp_bits=8)
  assert_eq(single.parse_integer_sample(1).reinterpret_as_int(), 1)
}

///|
test "JPEG XL rejects a truncated hybrid integer even if the TOC agrees" {
  // The last sample is 7296. Decoding a missing payload bit as zero gives 7288.
  let short = jxl_mono[:12].to_owned() +
    b"\xc8" +
    jxl_mono[13:jxl_mono.length() - 1].to_owned()
  assert_eq(check_jxl(short, 6, 5, 16, 1), 16)
  assert_true(
    (Ok(decode(jxl_fixture(short))) catch { e => Err(e) }) is Err(Invalid(_)),
  )
  assert_eq(decode(jxl_fixture(jxl_mono)).samples[29], 7296)
}

///|
test "progressive JPEG XL preserves AC coefficients in both pass groups" {
  // cjxl 0.13.0 --qprogressive_ac -m 0 -d 0.8 -e 5 --gaborish=0 --epf=0.
  // Only the first and last eight pixels of this 264x1 gray strip vary.
  let block = @hex.decode(
    "ff0a00000e82a4b810005315080048c00654000334c0011400a5c7e0258ccdf6c22021002e88647931c63b8d61c19401022d929fd04660a299a73c1380bd48ed100181931f0029a44022628c8a246370908a8d51315249a2d4881ad9c080579337ab5a2e309700f8906d1098f21550ed79807a0011000000000000d7c0006800",
  )
  let image = @jxl.JxlImage::builder().read(block)
  let frame = image.frame_by_keyframe(0).unwrap().header()
  assert_eq(frame.num_groups(), 2)
  assert_true(frame.passes.num_passes > 1)
  // Rendered previews keep nearest rounding before color conversion.
  let preview = decode_jxl(block, 264, 1, 8, 1)
  assert_eq(preview[7].to_int(), 64)
  assert_eq(preview[257].to_int(), 49)
  assert_eq(preview[262].to_int(), 127)
  assert_eq(preview[263].to_int(), 193)
  let samples = decode_jxl(block, 264, 1, 8, 1, dither8=true)
  // Adobe SDK 1.7.1 and djxl 0.13 agree after 8-bit dithering.
  let left : FixedArray[UInt16] = [12, 199, 41, 146, 19, 215, 19, 63]
  let right : FixedArray[UInt16] = [220, 50, 2, 36, 221, 251, 128, 192]
  for x in 0..<8 {
    assert_eq(samples[x], left[x])
    assert_eq(samples[256 + x], right[x])
  }
  for x in 8..<256 {
    assert_eq(samples[x], 81)
  }
}

///|
// cjxl --progressive_dc=1 -m 0 -d 1 -e 3, 6x6 RGB16. The second
// frame has a single 70-byte group. djxl rejects the 69-byte version.
test "JPEG XL must not substitute a low-frequency preview for a damaged frame" {
  let prefix = @hex.decode(
    "ff0a2810fc241417020a00000070000030005000504a1207a85e3adcd3408701f092c4520965eac9068501e0c3044200",
  )
  let group = @hex.decode(
    "6713285d9208a590c45102eae02a49a4553d6cbb1d4cb8883cf10f77ef1efd7a344e4fc77abecc75d9a4b4292d57d5dc2264a688ee48f06e22652448071c02a9878403a491",
  )
  let complete = prefix + b"\x18\x01" + group + b"\x10"
  let short = prefix + b"\x14\x01" + group
  assert_eq(check_jxl(short, 6, 6, 16, 3), 16)
  assert_true(
    (Ok(decode_jxl(short, 6, 6, 16, 3)) catch { e => Err(e) })
    is Err(Invalid(_)),
  )
  let samples = decode_jxl(complete, 6, 6, 16, 3)
  assert_true(samples[105] > 60000)
  assert_true(samples[0] < 10000)
}

///|
// cjxl -d 1, 6x5 constant 32768 with the custom gray curve from
// verify_jxl_depth.py. djxl --bits_per_sample=0 gives 10966 throughout.
test "JPEG XL XYB with an ICC profile yields linear gray" {
  let gray = @hex.decode(
    "ff0a2020fca4718920e100f1d8843ccc67af0b34b43a2fc4509e6117c7a28d3a6ca59ad1562d00c47f006dead14b7d96ffcfd047ad14000000000000000000000000682eb9e1060000000000000000000037dcf021628f5541a6bfa1e50d6116dc291f077358fef90300138802005800b59fe0258ccdf6c22021e1ac616837e7812146952400",
  )
  let raw = decode(jxl_fixture(gray))
  for i in 0..<30 {
    assert_eq(raw.samples[i], 10966)
  }
  // Reuse the codestream as a rendered preview. Its original kTRC has
  // already been accounted for by XYB decoding, so only encode sRGB here.
  let data = container_fixture(root_omit=[50723, 50931, 50932], root_extra={
      256: (4, [6]),
      257: (4, [5]),
      258: (3, [16]),
      259: (3, [52546]),
      262: (3, [1]),
      273: (4, [700]),
      277: (3, [1]),
      278: (4, [5]),
      279: (4, [gray.length()]),
      50706: (1, [1, 7, 1, 0]),
    }) +
    gray
  let preview = decode_auxiliary(data)
  assert_eq(preview.data[0], 10966.0)
  let image = preview.develop(orientation=1)
  // round(255 * (1.055 * (10966 / 65535)^(1 / 2.4) - 0.055))
  for i in 0..<90 {
    assert_eq(image.pixels[i].to_int(), 114)
  }
  // Declare RGB while retaining a monochrome ICC.
  let rgb = gray[:6].to_owned() + b"\x70" + gray[7:].to_owned()
  assert_true(
    (Ok(decode_jxl(rgb, 6, 5, 16, 3)) catch { e => Err(e) }) is Err(Invalid(_)),
  )
}

///|
test "JPEG XL plane count applies to the IFD, including separately stored planes" {
  for n in [2, 3, 4] {
    let size = jxl_mono.length()
    let data = jxl_fixture(jxl_mono, extra={
        258: (3, Array::make(n, 16)),
        273: (4, Array::makei(n, i => 700 + i * size)),
        277: (3, [n]),
        279: (4, Array::make(n, size)),
        284: (3, [2]),
        50714: (3, Array::make(n * 2, 0)),
      }) +
      jxl_mono +
      jxl_mono +
      jxl_mono
    if n == 3 {
      assert_eq(decode(data).samples.length(), 90)
    } else {
      assert_true(
        (Ok(decode(data)) catch { e => Err(e) }) is Err(Unsupported(_)),
      )
    }
  }
}

///|
test "linear XYB keeps a 16-bit highlight in the last channel of a 12-bit TIFF" {
  // cjxl 0.13.0, linear RGB16, distance 0.1. Only the last blue sample
  // exceeds 12 bits. djxl decodes it to 58919.
  let block = @hex.decode(
    "ff0a2020fc24142d0200130800fc00ffffaa5ec2d86c2f0c12124e61e3e26d737368629c86fa459851496211a29d07020084f0b35497b98c6f02af010000c803204fedb49328601600004017802e",
  )
  let values = decode_jxl(block, 6, 5, 16, 3)
  for i in 0..<89 {
    assert_true(values[i] < 4096)
  }
  assert_true((values[89].to_int() - 58919).abs() <= 1)
  let narrow = decode(jxl_rgb_fixture(block, bits=12))
  for i in 0..<90 {
    assert_eq(narrow.samples[i], values[i])
  }
}

///|
test "JPEG XL code packing distinguishes nonfinite values from finite clipping" {
  let scale = 65535.0
  for bits in [0x7f800000U, 0xff800000U, 0x7fc12345U, 0xffc12345U] {
    assert_eq(jxl_code(Float::reinterpret_from_uint(bits), scale), -1)
  }
  for v in [-2.0F, -0.0F, 0.0F, 0.5F, 1.0F, 1.5F] {
    let expected = (v.to_double().clamp(min=0.0, max=1.0) * scale + 0.5).to_int()
    assert_eq(jxl_code(v, scale), expected)
  }
}

///|
// cjxl -d 0.5 -e 3, Gra_D65_Rel_Lin with x*277 + y*1611.
// The binary32 product at (4,3) is 5955.5. djxl rounds it up to even.
test "JPEG XL linear gray16 rounds a half code up to even" {
  let g = @hex.decode(
    "ff0a41f093142d0200130800c00097e9285d9228328e4dd2091c92c42a0d204c99b993c1aa24911a6ae79d97046c13c06ebf6e73debe27416b3a0a00a802",
  )
  let p = decode_jxl(g, 8, 8, 16, 1)
  assert_eq(p[28].to_int(), 5956)
}

///|
// Same settings, RGB_D65_SRG_Rel_Lin with 12795 added to every channel.
// Red at (4,5) scales to 21834.5 in binary32. djxl rounds down to even.
test "JPEG XL linear RGB16 rounds a half code down to even" {
  let rgb = @hex.decode(
    "ff0a41f09350b40800130800940097e9285d9228328e4dd2091c92c4420d200c9ab9388355492221326f098103f0fd9f740404",
  )
  let p = decode_jxl(rgb, 8, 8, 16, 3)
  assert_eq(p[132].to_int(), 21834)
}

///|
test "JPEG XL integer rounding on both sides of half codes" {
  for depth in 8..<=16 {
    let n = (1 << depth) - 1
    let scale = n.to_double()
    for i in [0, 1, n / 2 - 1, n / 2, n / 2 + 1, n - 2, n - 1] {
      let halfway = Float::from_double((i.to_double() + 0.5) / scale).reinterpret_as_int()
      for d in -1..<=1 {
        let v = Float::reinterpret_from_int(halfway + d)
        assert_eq(jxl_code(v, scale), (v.to_double() * scale + 0.5).to_int())
      }
    }
  }
}

///|
test "JPEG XL sRGB integer output matches transfer then round at every 16-bit boundary" {
  let table = jxl_srgb_table()
  fn check(v : Float, scale : Double) -> Unit raise {
    let x = v.to_double()
    let reference = if x <= 0.0031308 {
      12.92 * x
    } else {
      1.055 * @math.pow(x, 1.0 / 2.4) - 0.055
    }
    assert_eq(
      jxl_srgb_code(v, scale, table),
      jxl_code(Float::from_double(reference), scale),
    )
  }
  for bits in [0x7f800000U, 0xff800000U, 0x7fc12345U, 0xffc12345U] {
    assert_eq(
      jxl_srgb_code(Float::reinterpret_from_uint(bits), 65535.0, table),
      -1,
    )
  }
  for v in [-2.0F, -0.0F, 0.0F, 0.0031308F, 0.5F, 1.0F, 1.5F] {
    check(v, 65535.0)
  }
  for i in 0..<(table.length() - 1) {
    for offset in [0, 4096, 8191] {
      check(
        Float::reinterpret_from_int(0x3b000000 + (i << 13) + offset),
        65535.0,
      )
    }
  }
  for depth in [8, 12, 16] {
    let n = (1 << depth) - 1
    let scale = n.to_double()
    for i in 0..<n {
      let x = (i.to_double() + 0.5) / scale
      let linear = if x <= 0.04045 {
        x / 12.92
      } else {
        @math.pow((x + 0.055) / 1.055, 2.4)
      }
      let bits = Float::from_double(linear).reinterpret_as_int()
      for k in -1..<=1 {
        check(Float::reinterpret_from_int(bits + k), scale)
      }
    }
  }
}
