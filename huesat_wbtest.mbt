// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn hue_sat_field(values : Array[Double]) -> (Int32, Array[Int32]) {
  (11, values.map(v => Float::from_double(v).reinterpret_as_int()))
}

///|
test "ProfileHueSatMap samples saturation first and interpolates through red" {
  let points = Array::makei(36, i => {
    let n = (i / 3).to_double()
    match i % 3 {
      0 => 2.0 * n
      2 if i / 3 % 2 == 0 => 1.0
      _ => 1.0 + n / 8.0
    }
  })
  for be in [false, true] {
    let raw = decode(
      container_fixture(be~, root_extra={
        50937: (4, [3, 2, 2]),
        50938: hue_sat_field(points),
      }),
    )
    assert_eq(raw.meta.hue_sat_maps, 1)
    let map = raw.chosen().hue_sat
      .unwrap()
      .prepare(color_transform(color_fixture()))
    // 330° lies 3/4 of the way from the blue plane to the red plane.
    let HueSatDelta(h, s, v) = map.lookup(5.5, 0.25, 0.25)
    assert_eq((h, s, v), (5.5, 1.34375, 1.109375))
    let HueSatDelta(h, s, v) = map.lookup(6.0, 1.0, 1.0)
    assert_eq((h, s, v), (14.0, 1.875, 1.875))
    let HueSatDelta(h, s, v) = map.lookup(2.0, 0.0, 1.0)
    assert_eq((h, s, v), (16.0, 2.0, 1.0))
    assert_eq(map.map_rgb(0.7, 0.7, 0.7).tuple(), (0.7, 0.7, 0.7))
    assert_eq(map.map_rgb(0.0, 0.0, 0.0).tuple(), (0.0, 0.0, 0.0))
  }
}

///|
test "one table applies at every white, ignores 2D encoding and wraps hue shifts" {
  let profile = color_transform(color_fixture())
  for tag in [50938, 50939] {
    let fields = { 50937: (4, [1, 2, 1]), 51107: (4, [1]) }
    fields[tag] = hue_sat_field([-420.0, 0.5, 1.0, -420.0, 0.5, 0.5])
    let raw = decode(container_fixture(root_extra=fields))
    for weight in [0.0, 0.5, 1.0] {
      let map = raw.chosen().hue_sat
        .unwrap()
        .prepare({ ..profile, profile2_weight: weight, })
      assert_eq(map.map_rgb(0.5, 0.0, 0.0).tuple(), (0.25, 0.125, 0.25))
      assert_eq(map.map_rgb(0.0, 0.5, 0.0).tuple(), (0.25, 0.25, 0.125))
    }
  }
  let raw = decode(
    container_fixture(root_extra={
      50937: (4, [1, 2, 1]),
      50938: hue_sat_field([120.0, 3.0, 1.0, 120.0, 3.0, 3.0]),
    }),
  )
  let map = raw.chosen().hue_sat.unwrap().prepare(profile)
  assert_eq(map.map_rgb(0.5, 0.5, 1.0).tuple(), (1.0, 0.0, 0.0))
}

///|
test "3D sRGB encoding affects both the lookup and the multiplication of V" {
  for encoding in [0, 1] {
    let raw = decode(
      container_fixture(root_extra={
        50937: (4, [1, 2, 2]),
        50938: hue_sat_field([
          0.0, 1.0, 1.0, 0.0, 1.0, 1.0, 0.0, 1.0, 1.0, 0.0, 1.0, 0.5,
        ]),
        51107: (4, [encoding]),
      }),
    )
    let map = raw.chosen().hue_sat
      .unwrap()
      .prepare(color_transform(color_fixture()))
    // At full saturation the value scale is 1 - V/2 in the selected space.
    for (v, encoded) in [(0.25, 0.12791997579259323), (0.001, 0.00099354)] {
      let expected = if encoding == 0 { v * (1.0 - v / 2.0) } else { encoded }
      let RGB(r, g, b) = map.map_rgb(v, 0.0, 0.0)
      check_rgb([r, g, b], [expected, 0.0, 0.0])
    }
  }
}

///|
test "dual maps in D50 ProPhoto precede exposure and are reselected for previews" {
  fn table(shift : Double) -> (Int32, Array[Int32]) {
    hue_sat_field([
      shift, 1.0, 1.0, shift, 1.0, 1.0, shift, 1.0, 1.0, shift, 1.0, 0.5,
    ])
  }
  let raw = decode(
    container_fixture(
      root_extra={
        50937: (4, [1, 2, 2]),
        50938: table(120.0),
        50939: table(-60.0),
      },
      extra={ 50714: (3, [0, 0]), 50717: (3, [10000]) },
    ),
  )
  assert_eq(raw.meta.hue_sat_maps, 2)
  let c = color_fixture()
  let camera = {
    ..c,
    profile1: tungsten_profile(),
    profile2: Some(c.profile1),
    baseline_ev: 0.25,
  }
  let raw = { ..raw, meta: { ..raw.meta, camera, }, }
  let values : Array[UInt16] = [1500, 2000, 1700]
  for y in 1..<5 {
    for x in 1..<6 {
      raw.samples[y * 6 + x] = values[raw.meta.bayer.channel(x - 1, y - 1)]
    }
  }
  // Independently applying the D50 transform and a -24.338283° shift to
  // the dual-illuminant sample in color_wbtest gives (0.807125, 0.225397,
  // 0.320897) with 1 EV total exposure.
  let frame = raw.develop(exposure=0.75, tone=Linear, bits=16)
  assert_eq(frame.pixels[:6].to_owned(), b"\xce\x9f\x39\xb3\x52\x26")
  for stage in [Sensor, Demosaic, Balanced] {
    assert_eq(
      raw.develop(stage~).pixels,
      raw.develop(stage~, hue_sat=false).pixels,
    )
  }
  let plain = raw.develop(hue_sat=false, preview_edge=3)
  let preview = plain.preview.unwrap()
  assert_eq(
    plain.pixels,
    { ..raw, profiles: [{ ..raw.chosen(), hue_sat: None, }], }.develop().pixels,
  )
  assert_true(plain.pixels != raw.develop().pixels)
  for temperature in [2856.0, 4100.0, 6500.0] {
    let image = raw.develop(temperature~)
    assert_eq(preview.adjust(temperature~), image.pixels)
  }
  assert_eq(preview.adjust(single=true), raw.develop(single=true).pixels)
  assert_eq(preview.adjust(hue_sat=false), plain.pixels)
  assert_eq(preview.adjust(), raw.develop().pixels)
}

///|
test "Sigma sd Quattro #6757 repairs only the neutral value scales once per profile table" {
  for be in [true, false] {
    let grid = hue_sat_field([
      0.0, 1.0, 0.5, 0.0, 1.0, 1.0, 1.0, 0.75, 0.9, -2.0, 1.0, 0.5,
    ])
    let source = container_fixture(be~, root_extra={
      50937: (4, [2, 2, 1]),
      50938: grid,
      50981: (4, [2, 2, 1]),
      50982: grid,
    })
    let raw = decode(source)
    let profile = raw.chosen()
    for map in [profile.hue_sat.unwrap(), profile.look.unwrap()] {
      assert_eq(map.tables[0], [
        0.0, 1.0, 1.0, 0.0, 1.0, 1.0, 1.0, 0.75, 1.0, -2.0, 1.0, 0.5,
      ])
    }
    for name in ["ProfileHueSatMapData1", "ProfileLookTableData"] {
      assert_eq(
        raw.meta.compatibility.issues.filter(i => i.field == name).length(),
        1,
      )
    }
    assert_eq(
      tag_bytes(source, "ifd0", 50982)[8:12].to_owned(),
      if be {
        b"\x3f\x00\x00\x00"
      } else {
        b"\x00\x00\x00\x3f"
      },
    )
  }
}

///|
test "optional profile tables without dimensions are reported and left unapplied" {
  let table = hue_sat_field([0.0, 1.0, 1.0, 90.0, 1.0, 1.0])
  let reference = decode(container_fixture())
  for be in [true, false] {
    let source = container_fixture(be~, root_extra={
      50938: table,
      50939: table,
      50982: table,
    })
    let raw = decode(source)
    assert_eq(raw.to_le_bytes(), reference.to_le_bytes())
    assert_true(raw.chosen().hue_sat is None && raw.chosen().look is None)
    for name in ["ProfileHueSatMapDims", "ProfileLookTableDims"] {
      assert_eq(
        raw.meta.compatibility.issues.filter(i => i.field == name).length(),
        1,
      )
    }
    assert_eq(tag_bytes(source, "ifd0", 50938).length(), 24)
    assert_eq(tag_bytes(source, "ifd0", 50982).length(), 24)
  }
}

///|
test "optional profile dimensions alone do not activate a table" {
  let dims = (4, [1, 2, 1])
  for root_extra in [{ 50937: dims }, { 50981: dims }] {
    let raw = decode(container_fixture(root_extra~))
    assert_true(raw.chosen().hue_sat is None && raw.chosen().look is None)
  }
}

///|
test "invalid map dimensions, types, scales and non-finite values only discard the map" {
  let dims = (4, [1, 2, 1])
  let table = hue_sat_field([0.0, 1.0, 1.0, 0.0, 1.0, 1.0])
  assert_eq(inspect_dng(container_fixture()).hue_sat_maps, 0)
  for
    root_extra in [
      { 50937: dims, 52537: table },
      { 50937: (4, [0, 2, 1]), 50938: table },
      { 50937: (4, [1, 1, 1]), 50938: table },
      { 50937: (4, [1, 2, 0]), 50938: table },
      { 50937: (4, [1, 2, 3]), 50938: table },
      { 50937: dims, 50938: (4, table.1) },
      { 50937: dims, 50938: (11, [0x7fc00000, 0, 0x3f800000, 0, 0, 0]) },
      { 50937: dims, 50938: hue_sat_field([0.0, 1.0, -0.5, 0.0, 1.0, 1.0]) },
      { 50937: dims, 50938: hue_sat_field([0.0, 1.0, 1.0, 0.0, -1.0, 1.0]) },
    ] {
    let image = decode(container_fixture(root_extra~))
    assert_true(image.chosen().hue_sat is None)
    assert_eq(
      image.meta.compatibility.issues
      .filter(i => i.field.has_prefix("ProfileHueSatMap"))
      .length(),
      1,
    )
  }
  let huge = container_fixture(root_extra={
    50937: (4, [0x7fffffff, 65536, 65536]),
    50938: table,
  })
  assert_eq(inspect_dng(huge).hue_sat_maps, 0)
}

///|
test "an unknown encoding falls back to linear and reports the affected table" {
  let t = hue_sat_field([0.0, 1.0, 1.0, 0.0, 1.0, 1.0])
  for
    root_extra in [
      { 50937: (4, [1, 2, 2]), 50938: (11, t.1 + t.1), 51107: (4, [2]) },
    ] {
    let sensor = decode(container_fixture(root_extra~))
    let raw = { ..sensor, meta: { ..sensor.meta, camera: color_fixture(), }, }
    assert_eq(raw.chosen().hue_sat.unwrap().encoding, 0)
    assert_true(
      raw.meta.compatibility.issues.any(i => {
        i.field == "ProfileHueSatMapEncoding"
      }),
    )
    assert_eq(raw.develop().pixels.length(), 27)
    assert_eq(raw.develop(stage=Balanced).pixels.length(), 27)
    assert_eq(raw.develop(hue_sat=false).pixels.length(), 27)
  }
}

///|
test "profile hints never change the declared dynamic range" {
  for range in [0, 1] {
    let invalid = (7, [1, 0, range, 0, 0, 0, 0x80, 0x7f])
    let data = container_fixture(root_extra={
      52551: invalid,
      50941: (4, [8]),
      51110: (4, [7]),
    })
    let meta = decode(data).meta
    let p = meta.camera_profiles[0]
    assert_eq(p.hdr, range == 1)
    assert_eq(p.max_output_hint, None)
    assert_eq(p.embed_policy, 8)
    assert_eq(p.default_black_render, 7)
    for
      field in [
        "ProfileDynamicRange", "ProfileEmbedPolicy", "DefaultBlackRender",
      ] {
      assert_true(meta.compatibility.issues.any(i => i.field == field))
    }
  }
  let sdr = (7, [1, 0, 0, 0, 0, 0, 0, 0x40])
  let m = inspect_dng(container_fixture(root_extra={ 52551: sdr }))
  assert_eq(m.camera_profiles[0].max_output_hint, None)
  assert_true(m.compatibility.issues.any(i => i.field == "ProfileDynamicRange"))
  let unknown = (7, [1, 0, 2, 0, 0, 0, 0, 0])
  let raw = decode(container_fixture(root_extra={ 52551: unknown }))
  assert_eq(raw.to_le_bytes(), decode(container_fixture()).to_le_bytes())
  assert_true(
    raw.meta.compatibility.issues.any(i => {
      i.message.contains("ProfileDynamicRange")
    }),
  )
  assert_true(
    (Ok(raw.develop()) catch { e => Err(e) })
    is Err(Unsupported("unknown ProfileDynamicRange")),
  )
}

///|
test "HDR profile maps keep overrange values and discard a stray third calibration map" {
  let d = (4, [1, 2, 1])
  let t = hue_sat_field([0.0, 1.0, 1.0, 0.0, 1.0, 1.0])
  let pair = inspect_dng(
    container_fixture(root_extra={ 50937: d, 50938: t, 50939: t, 52537: t }),
  )
  assert_eq(pair.hue_sat_maps, 2)
  assert_true(
    pair.compatibility.issues.any(i => i.field == "ProfileHueSatMapData3"),
  )
  let hdr = (7, [1, 0, 1, 0, 0, 0, 0, 0])
  let p = color_transform(color_fixture())
  for
    root_extra in [
      { 50937: d, 50938: t, 52551: hdr },
      { 50937: (4, [1, 2, 2]), 50938: (11, t.1 + t.1), 52551: hdr },
    ] {
    let raw = decode(container_fixture(root_extra~))
    let map = raw.chosen().hue_sat.unwrap().prepare(p)
    let RGB(r, g, b) = map.map_rimm(20.0, 4.0, 0.1)
    check_rgb([r, g, b], [20.0, 4.0, 0.1])
  }
  for x in [0.0, 1.0e-12, 1.0, 16.0, 35.0, -0.2] {
    assert_true((hdr_decode(hdr_encode(x)) - x).abs() <= x.abs() * 1.0e-13)
  }
}

///|
test "SDR look clips the adjusted value and keeps highlight hue and saturation" {
  let raw = decode(
    container_fixture(root_extra={
      50981: (4, [1, 2, 1]),
      50982: hue_sat_field([0.0, 1.0, 1.0, 0.0, 1.0, 1.0]),
    }),
  )
  let look = raw.chosen().prepare_look([]).unwrap().table.unwrap()
  let RGB(r, g, b) = look.map_rimm(1.5, 0.5, 0.5)
  assert_eq(r, 1.0)
  assert_true((g - 1.0 / 3.0).abs() < 1.0e-12 && g == b)
  assert_eq(look.map_rimm(1.5, 1.5, 1.5).tuple(), (1.0, 1.0, 1.0))
  // On display the table must see white, even when three different
  // channels crossed 1.0 under a positive exposure.
  let profile = raw.chosen()
  assert_true(profile.default_look(SRGB, Natural))
  assert_false(profile.default_look(SRGB, Linear))
  let hdr = { ..profile, info: { ..profile.info, hdr: true, }, }
  assert_false(hdr.default_look(SRGB, Natural))
  let display = profile.prepare_look([], display=true).unwrap()
  let RGB(r, g, b) = display.apply(0.5, 0.5, 3.0, 2.0, 1.5)
  for v in [r, g, b] {
    assert_true((v - 1.0).abs() < 0.0005)
  }
}

///|
test "a negative baseline bends only above quarter gray and preserves the middle channel's hue" {
  let profile = decode(container_fixture()).chosen()
  let look = profile
    .prepare_look([], enabled=false, display=true, shadow_gain=0.5)
    .unwrap()
  assert_eq(look.map_tone(0.0, 0.125, 0.25).tuple(), (0.0, 0.0625, 0.125))
  assert_eq(look.map_tone(1.0, 1.0, 1.0).tuple(), (1.0, 1.0, 1.0))
  let RGB(r, g, b) = look.map_tone(0.9, 0.6, 0.3)
  assert_true((r - 0.8255555555555556).abs() < 1.0e-12)
  assert_true((b - 0.1522222222222222).abs() < 1.0e-12)
  assert_true((g - (r + b) / 2.0).abs() < 1.0e-12)
}

///|
test "sRGB look preserves byte and scene rounding after the profile curve" {
  let unit = [0.0, 1.0, 1.0, 0.0, 1.0, 1.0]
  fn profile(high : Array[Double]) -> CameraProfile raise DngError {
    decode(
      container_fixture(root_extra={
        50981: (4, [1, 2, 2]),
        50982: hue_sat_field(unit + high),
        51108: (4, [1]),
        50940: hue_sat_field([0.0, 0.0, 0.25, 0.375, 0.75, 0.875, 1.0, 1.0]),
      }),
    ).chosen()
  }
  let camera = profile([0.0, 1.0, 1.0, -175.0, 1.2, 0.7])
  assert_false(camera.prepare_look([]).unwrap().quick_srgb)
  let look = camera.prepare_look([], display=true, shadow_gain=0.8).unwrap()
  let changed = [false, false]
  for i in 0..<4096 {
    let r = i.to_double() / 4096.0
    let g = 0.9 - r
    let b = 1.03 * r
    let exact = look.apply(0.0, 0.0, r, g, b)
    for j, rounding in [ProfileRounding::SrgbByte, SceneFloat] {
      let fast = look.apply(0.0, 0.0, r, g, b, rounding~)
      changed[j] = changed[j] || fast.tuple() != exact.tuple()
      for (a, b) in [(fast.0, exact.0), (fast.1, exact.1), (fast.2, exact.2)] {
        if rounding is SrgbByte {
          assert_eq(srgb8(a), srgb8(b))
        } else {
          assert_eq(Float::from_double(a), Float::from_double(b))
        }
      }
    }
  }
  assert_true(changed[0] && changed[1])
  // An identity look places the red channel right on rounding boundaries.
  let identity = RgbMatrix::new([1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0])
  let look = profile(unit).prepare_look([], display=true).unwrap()
  let flat = { ..look, to_rimm: identity, to_srgb: identity, curve: None, }
  for i in 0..<255 {
    for
      (r, mode) in [
        (srgb_thresholds[i], ProfileRounding::SrgbByte),
        (0.5 + (2 * i + 1).to_double() / 33554432.0, SceneFloat),
      ] {
      let exact = flat.apply(0.0, 0.0, r, r / 2.0, 0.0)
      let fast = flat.apply(0.0, 0.0, r, r / 2.0, 0.0, rounding=mode)
      assert_eq(fast.tuple(), exact.tuple())
    }
  }
}

///|
test "unbounded sRGB looks and linear output keep the original powers" {
  for
    (scale, curve) in [
      (1.0, [0.0, 0.0, 0.001, 0.8, 1.0, 1.0]),
      (1.0, [0.01, 0.1, 1.0, 1.0]),
      (1000.0, [0.0, 0.0, 1.0, 1.0]),
    ] {
    let raw = decode(
      container_fixture(root_extra={
        50981: (4, [1, 2, 2]),
        50982: hue_sat_field([
          0.0, 1.0, 1.0, 0.0, scale, 1.0, 0.0, 1.0, 1.0, 150.0, 0.5, 0.9,
        ]),
        51108: (4, [1]),
        50940: hue_sat_field(curve),
      }),
    )
    let profile = raw.chosen()
    assert_false(profile.prepare_look([], display=true).unwrap().quick_srgb)
    assert_false(profile.prepare_look([]).unwrap().quick_srgb)
  }
}
