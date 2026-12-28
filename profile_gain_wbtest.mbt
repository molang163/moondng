// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn gain_curves(be~ : Bool = false) -> (Int32, Array[Int32]) {
  let b = @buffer.Buffer()
  for _ in 0..<2 {
    if be {
      b.write_int_be(2)
    } else {
      b.write_int_le(2)
    }
  }
  for v in [0.5, 0.5, 0.25, 0.25] {
    if be {
      b.write_double_be(v)
    } else {
      b.write_double_le(v)
    }
  }
  if be {
    b.write_int_be(2)
  } else {
    b.write_int_le(2)
  }
  for
    v in [
      0.125F, 0.25F, 0.125F, 0.25F, 0.25F, 1.0F, 3.0F, 2.0F, 4.0F, 3.0F, 5.0F, 4.0F,
      6.0F,
    ] {
    if be {
      b.write_float_be(v)
    } else {
      b.write_float_le(v)
    }
  }
  (7, b.to_bytes().iter().map(v => v.to_int()).collect())
}

///|
test "ProfileGainTableMap interpolates location, min/max and N-scaled curves in either byte order" {
  for be in [false, true] {
    let curves = gain_curves(be~)
    let raw = decode(container_fixture(be~, extra={ 52525: curves }))
    assert_eq(raw.meta.profile_gain_dims, [2, 2, 2])
    let m = raw.chosen().gain.unwrap()
    // Center of ActiveArea. Weighted input .25 gives index .5.
    assert_eq(m.gain(3.5, 3.0, 0.5, 0.25, 0.0), 3.5)
    assert_eq(m.gain(1.5, 1.5, -0.2, -0.1, -0.3), 1.0)
    assert_eq(m.gain(5.5, 4.5, 3.0, 2.0, 1.0), 6.0)
    assert_eq(m.gain(5.5, 1.5, 0.5, 0.5, 0.5), 4.0)
    let root = inspect_dng(container_fixture(be~, root_extra={ 52525: curves }))
    assert_eq(root.profile_gain_dims, [2, 2, 2])
    let fallback = decode(
      container_fixture(be~, root_extra={ 52544: (7, [1]) }, extra={
        52525: curves,
      }),
    )
    assert_eq(fallback.meta.profile_gain_version, 1)
    assert_eq(fallback.chosen().gain.unwrap().gains, m.gains)
    let sub = decode(
      container_fixture(be~, root_extra={ 52525: curves }, extra={
        52525: (7, [1]),
      }),
    )
    assert_eq(sub.chosen().gain.unwrap().gains, m.gains)
    assert_eq(
      sub.meta.compatibility.issues
      .filter(i => i.field == "ProfileGainTableMap")
      .length(),
      1,
    )
  }
}

///|
test "ProfileGainTableMap uses baseline EV before user EV, active centers before crop and rotation" {
  let image = decode(
    container_fixture(extra={
      52525: gain_curves(),
      50714: (3, [0, 0]),
      50717: (3, [13920]),
    }),
  )
  let camera = { ..color_fixture(), baseline_ev: 1.0, }
  let raw = { ..image, meta: { ..image.meta, camera, }, }
  // The strongest channel is 870/13920 = 1/16, i.e. 1/8 at baseline EV.
  // The curve adds 0.5 to the spatial gain. User EV -1 must not change
  // the curve index.
  let samples : Array[UInt16] = [500, 800, 870]
  for y in 1..<5 {
    for x in 1..<6 {
      raw.samples[y * 6 + x] = samples[raw.meta.bayer.channel(x - 1, y - 1)]
    }
  }
  let frame = raw.develop(exposure=-1.0, tone=Linear, bits=16)
  // Sensor (2,2) -> display (2,0). u=.1, v=.25 -> 2.1/16 -> 8601.
  assert_eq(frame.pixels[12:18].to_owned(), b"\x21\x99\x21\x99\x21\x99")
  let original = raw.develop(
    exposure=-1.0,
    tone=Linear,
    bits=16,
    profile_gain=false,
  )
  assert_eq(original.pixels[12:18].to_owned(), b"\x10\x00\x10\x00\x10\x00")
  for stage in [Sensor, Demosaic, Balanced] {
    assert_eq(
      raw.develop(stage~).pixels,
      raw.develop(stage~, profile_gain=false).pixels,
    )
  }
  let displayed = raw.develop(preview_edge=3)
  let preview = displayed.preview.unwrap()
  assert_eq(preview.adjust(), displayed.pixels)
  assert_eq(
    preview.adjust(profile_gain=false),
    raw.develop(profile_gain=false).pixels,
  )
  // Step two. First 2x2 block has center (3,3). The 1x1 bottom right
  // block has center (4.5,4.5). Both are rotated clockwise for display.
  let draft = raw.develop(preview_edge=2).preview
    .unwrap()
    .adjust(exposure=-1.0, tone=Clip)
  assert_eq(draft[3].to_int(), quantize(2.8 / 16.0, false, 255))
  assert_eq(draft[6].to_int(), quantize(4.4 / 16.0, false, 255))
}

///|
test "invalid ProfileGainTableMap geometry, weight, count and gain leave the sensor readable" {
  for
    (at, value) in [
      (0, 0),
      (4, 0x7fffffff),
      (40, 0),
      (12, 0),
      (28, 0x7ff80000),
      (44, 0x7fc00000),
      (64, 0xbf800000),
      (92, 0x7f800000),
    ] {
    let (_, bytes) = gain_curves()
    for i in 0..<4 {
      bytes[at + i] = (value >> (8 * i)) & 255
    }
    let raw = decode(container_fixture(extra={ 52525: (7, bytes) }))
    assert_true(raw.chosen().gain is None)
    assert_true(
      raw.meta.compatibility.issues.any(i => i.field == "ProfileGainTableMap"),
    )
  }
  assert_true(
    decode(container_fixture(extra={ 52525: (7, [1]) })).chosen().gain is None,
  )
  let tail = decode(
    container_fixture(extra={ 52525: (7, gain_curves().1 + [0]) }),
  )
  assert_eq(tail.chosen().gain.unwrap().version, 1)
}

///|
fn gain_map2(
  kind : Int32,
  gamma : Float,
  be~ : Bool = false,
) -> (Int32, Array[Int32]) {
  let (_, header) = gain_curves(be~)
  let data = header[:64].to_owned()
  fn word(v : Int32, n : Int32) -> Unit {
    for i in 0..<n {
      let index = if be { n - i - 1 } else { i }
      data.push((v >> (index * 8)) & 255)
    }
  }
  word(kind, 4)
  for v in [gamma, 1.0F, 3.0F] {
    word(v.reinterpret_as_int(), 4)
  }
  for _ in 0..<4 {
    match kind {
      0 => {
        word(0, 1)
        word(255, 1)
      }
      1 => {
        word(0, 2)
        word(65535, 2)
      }
      2 => {
        word(0x3c00, 2)
        word(0x4200, 2)
      }
      _ => {
        word(0x3f800000, 4)
        word(0x40400000, 4)
      }
    }
  }
  (7, data)
}

///|
test "ProfileGainTableMap2 takes precedence, all encodings use gamma before N-scaled lookup" {
  for be in [true, false] {
    for kind in 0..<4 {
      let raw = decode(
        container_fixture(
          be~,
          root_extra={ 52544: gain_map2(kind, 2.0F, be~) },
          extra={ 52525: (7, [1]) },
        ),
      )
      let map = raw.chosen().gain.unwrap()
      assert_eq(map.version, 2)
      assert_eq(map.gain(3.5, 3.0, 0.5, 0.5, 0.5), 2.0)
      assert_eq(map.gain(1.5, 1.5, -0.5, -0.5, -0.5), 1.0)
      assert_eq(map.gain(5.5, 4.5, 2.0, 2.0, 2.0), 3.0)
    }
  }
  for (kind, gamma) in [(4, 1.0F), (0, 0.24F), (1, 4.01F)] {
    let raw = decode(
      container_fixture(root_extra={ 52544: gain_map2(kind, gamma) }, extra={
        52525: gain_curves(),
      }),
    )
    assert_eq(raw.chosen().gain.unwrap().version, 1)
    assert_true(
      raw.meta.compatibility.issues.any(i => i.field == "ProfileGainTableMap2"),
    )
  }
}

///|
test "TrimBounds retains the ActiveArea origin of spatial profiles in exports and drafts" {
  fn frame(
    extra : Map[Int32, (Int32, Array[Int32])],
  ) -> RawImage raise DngError {
    extra[52525] = gain_curves()
    extra[50714] = (3, [0, 0])
    extra[50717] = (3, [12800])
    let raw = decode(container_fixture(extra~))
    for i in 0..<raw.samples.length() {
      raw.samples[i] = 800
    }
    { ..raw, meta: { ..raw.meta, camera: color_fixture(), }, }
  }
  // Cropping the same 3x3 region with a trim or a crop moves neither
  // the sensor nor the profile's spatial grid.
  let plain = frame({})
  for tag in [51009, 51022] {
    let extra = { 50719: (3, [0, 0]) }
    extra[tag] = (7, one_opcode(6, opcode_words([1, 1, 4, 5])))
    let trimmed = frame(extra)
    for edge in [2, 3] {
      let expected = plain.develop(preview_edge=edge)
      let actual = trimmed.develop(preview_edge=edge)
      assert_eq(actual.pixels, expected.pixels)
      assert_eq(
        actual.preview.unwrap().adjust(),
        expected.preview.unwrap().adjust(),
      )
    }
  }
}
