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
  let small : Sampling = { width: 1024.0, height: 720.0, touch: false, }
  let large = { ..small, width: 3840.0, height: 2160.0, }
  let phone = { ..small, touch: true, }
  assert_eq(small.step(1920, 1080), 1)
  assert_eq(small.step(6000, 4000), 4)
  assert_eq(large.step(6000, 4000), 3)
  assert_eq(phone.step(1920, 1080), 2)
  assert_eq(phone.step(6000, 4000), 5)
}
