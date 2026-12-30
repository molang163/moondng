// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "nonstandard tone endpoints retain their measured values and clamp outside the SDR domain" {
  for
    (points, which) in [
      ([0.0, 0.0, 0.5, 0.36, 1.0, 0.997156], "point 3"),
      ([0.0, 0.03, 0.5, 0.36, 1.0, 1.0], "point 1"),
      ([0.25, 0.125, 0.5, 0.36, 0.75, 0.875], "point 1"),
    ] {
    let raw = decode(
      container_fixture(root_extra={ 50940: hue_sat_field(points) }),
    )
    let curve = raw.chosen().curve.unwrap()
    let notes = raw.meta.compatibility.issues.filter(i => {
      i.field == "ProfileToneCurve"
    })
    assert_eq(notes.length(), 1)
    assert_true(notes[0].message.contains(which))
    assert_true(notes[0].message.contains("using"))
    assert_eq(curve.value(0.0), Float::from_double(points[1]).to_double())
    assert_eq(curve.value(1.0), Float::from_double(points[5]).to_double())
    if points[0] > 0.0 {
      assert_eq(curve.value(0.125), 0.125)
      assert_eq(curve.value(0.875), 0.875)
    }
  }
}

///|
test "an invalid tone curve leaves the profile usable with the same rendering as an absent curve" {
  let nan = Float::reinterpret_from_int(0x7fc00000).to_double()
  let inf = Float::reinterpret_from_int(0x7f800000).to_double()
  fn display(sensor : RawImage) -> Bytes raise {
    let raw = { ..sensor, meta: { ..sensor.meta, camera: color_fixture(), }, }
    raw.samples.fill(12000)
    raw.develop().pixels
  }
  let base = decode(container_fixture())
  let samples = base.to_le_bytes()
  let expected = display(base)
  for
    (points, why) in [
      ([0.0, 0.0, 0.2, 0.1, 0.0, 0.3, 1.0, 1.0], "point 3"),
      ([0.0, 0.0, 0.2, 0.1, 0.2, 0.3, 1.0, 1.0], "point 3"),
      ([0.0, 0.0], "two"),
      ([0.0, 0.0, 0.5, 0.36, 1.0], "point 3"),
      ([0.0, 0.0, nan, 0.6, 1.0, 1.0], "point 2"),
      ([0.0, 0.0, 0.6, inf, 1.0, 1.0], "point 2"),
      ([-0.1, 0.0, 1.0, 1.0], "point 1"),
      ([0.0, 0.0, 0.5, 1.01, 1.0, 1.0], "point 2"),
    ] {
    let raw = decode(
      container_fixture(root_extra={ 50940: hue_sat_field(points) }),
    )
    let notes = raw.meta.compatibility.issues.filter(i => {
      i.field == "ProfileToneCurve"
    })
    assert_eq(notes.length(), 1)
    assert_true(notes[0].message.contains(why))
    assert_true(notes[0].message.contains("ignored"))
    assert_eq(raw.meta.camera_profiles[0].tone_points, 0)
    assert_eq(raw.to_le_bytes(), samples)
    assert_eq(display(raw), expected)
  }
}

///|
test "wrong-type and empty tone tags each have a single diagnostic" {
  for
    (field, name) in [
      ((4, [0, 0, 1, 1]), "ProfileToneCurve"),
      ((138, [0, 0, 1, 1]), "ProfileToneCurve"),
      ((11, []), "ifd0.50940"),
    ] {
    let raw = decode(container_fixture(root_extra={ 50940: field }))
    let issues = raw.meta.compatibility.issues.filter(i => {
      i.field == "ProfileToneCurve" || i.field == "ifd0.50940"
    })
    assert_eq(issues.map(i => i.field), [name])
    assert_eq(raw.meta.camera_profiles[0].tone_points, 0)
  }
}

///|
test "two-point SDR curves interpolate the stored endpoints" {
  for
    (points, expected) in [
      ([0.0, 0.0, 1.0, 0.5], [0.0, 0.125, 0.25, 0.375, 0.5]),
      ([0.25, 0.125, 0.75, 0.625], [0.125, 0.125, 0.375, 0.625, 0.625]),
      ([0.0, 0.0, 1.0, 1.0], [0.0, 0.25, 0.5, 0.75, 1.0]),
    ] {
    let raw = decode(
      container_fixture(root_extra={ 50940: hue_sat_field(points) }),
    )
    let curve = raw.chosen().curve.unwrap()
    for i, value in expected {
      assert_eq(curve.value(i.to_double() / 4.0), value)
    }
  }
}
