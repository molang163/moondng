// SPDX-License-Identifier: Apache-2.0

///|
test "a recipe needs the whole edit and a supported image output" {
  let settings : Settings = {
    version: 1,
    edits: { ..@edit.Edits::new(), exposure: 0.75, }.to_json(),
    format: "jpg",
    quality: 92,
    edge: 1600,
    bits: 8,
    sampling: { width: 1040.0, height: 620.0, touch: false, },
  }
  for
    bad in [
      { ..settings, version: 2, },
      { ..settings, edits: { "exposure": 1 }, },
      { ..settings, format: "raw", },
      { ..settings, quality: 101, },
      { ..settings, bits: 9, },
      { ..settings, edge: -1, },
      { ..settings, sampling: { ..settings.sampling, width: 0.0, }, },
    ] {
    assert_true(Settings::parse(ToJson::to_json(bad).stringify()) is Err(_))
  }
  assert_true(Settings::parse("{}") is Err(_))
  assert_true(
    Settings::parse(ToJson::to_json(settings).stringify()) == Ok(settings),
  )
}

///|
test "the overview adapts to each file and to the original device" {
  let small : @edit.Sampling = { width: 1024.0, height: 720.0, touch: false, }
  let large = { ..small, width: 3840.0, height: 2160.0, }
  let phone = { ..small, touch: true, }
  assert_eq(small.step(1920, 1080), 1)
  assert_eq(small.step(6000, 4000), 4)
  assert_eq(large.step(6000, 4000), 3)
  assert_eq(phone.step(1920, 1080), 2)
  assert_eq(phone.step(6000, 4000), 5)
}

///|
test "color adjustments adapt to the receiving sensor" {
  let mask = @edit.Local::new(Linear({ x: 0.5, y: 0.3, }, { x: 0.5, y: 0.8, }))
  let light = { ..mask, exposure: 0.5, }
  let edits = {
    ..@edit.Edits::new(),
    temperature: Some(6000.0),
    tint: 15.0,
    exposure: 0.8,
    color_noise: 50.0,
    vibrance: 20.0,
    locals: [{ ..light, warmth: 100.0, tint: 5.0, saturation: -20.0, }],
  }
  assert_eq(for_photo(edits, 3), edits)
  assert_eq(for_photo(edits, 4), { ..edits, temperature: None, tint: 0.0, })
  assert_eq(for_photo(edits, 1), {
    ..@edit.Edits::new(),
    exposure: 0.8,
    locals: [light],
  })
}

///|
test "a rotated crop uses the source axes and the last strip can be short" {
  let settings : Settings = {
    version: 1,
    edits: @edit.Edits::new().to_json(),
    format: "jpg",
    quality: 87,
    edge: 0,
    bits: 8,
    sampling: { width: 900.0, height: 600.0, touch: false, },
  }
  assert_true(settings.plan((65500, 100)) is Some(_))
  assert_true(settings.plan((100, 65501)) is None)
  assert_true(settings.plan((65536, 100)) is None)
  let png = { ..settings, format: "png", }
  assert_true(png.plan((65535, 100)) is Some(_))
  let scaled = { ..settings, edge: 1600, }
  assert_eq(scaled.plan((70000, 100)).unwrap().width, 1600)
  let plain = settings.plan((1024, 513)).unwrap()
  assert_eq((plain.strip, plain.count), (256, 3))
  assert_eq(plain.part(2), (512.0, 1, (0, 510, 1024, 3)))
  let edits = {
    ..@edit.Edits::new(),
    geometry: { ..@edit.Geometry::whole(), quarter_turns: 1, width: 0.5, },
  }
  let rotated = {
      ..settings,
      edits: edits.to_json(),
      edge: 1600,
      sampling: { ..settings.sampling, touch: true, },
    }
    .plan((4800, 3000))
    .unwrap()
  assert_eq((rotated.width, rotated.height, rotated.step), (500, 1600, 3))
  assert_eq((rotated.strip, rotated.count), (128, 13))
  assert_eq(rotated.part(0), (0.0, 128, (0, 744, 393, 1515)))
}

///|
test "color denoising samples the same surroundings for each recovery band" {
  let settings : Settings = {
    version: 1,
    format: "jpg",
    quality: 92,
    edge: 0,
    bits: 8,
    edits: { ..@edit.Edits::new(), color_noise: 39.0, }.to_json(),
    sampling: { width: 1242.5, height: 931.875, touch: true, },
  }
  let size = (2048, 1541)
  let normal = settings.plan(size).unwrap()
  let recovery = settings.plan(size, small_bands=true).unwrap()
  assert_eq((normal.strip, recovery.band), (128, 16))
  for i in 0..<recovery.count {
    let (y, rows, bounds) = recovery.part(i)
    assert_eq(y, (i * 16).to_double())
    assert_eq(rows, (1541 - i * 16).min(16))
    assert_eq(bounds, normal.part(i / 8).2)
  }
}

///|
test "rounding a portrait's short side preserves the full length of the crop" {
  // Both 49 and 51 round to 20 at a scale of 0.4.
  for width in [49.0, 51.0] {
    let geometry = @edit.Geometry::whole().with_frame(
      { x: 0.0, y: 0.0, width, height: 4000.0, },
      128,
      4000,
    )
    let settings : Settings = {
      version: 1,
      edits: { ..@edit.Edits::new(), geometry, }.to_json(),
      format: "ppm",
      edge: 1600,
      quality: 92,
      bits: 8,
      sampling: @edit.Sampling::default(),
    }
    let plan = settings.plan((128, 4000)).unwrap()
    assert_eq((plan.width, plan.height), (20, 1600))
    let (top, rows, (_, y, _, h)) = plan.part(plan.count - 1)
    assert_eq(y + h, 4000)
    assert_eq(top + rows.to_double() / plan.scale, 4000.0)
  }
}
