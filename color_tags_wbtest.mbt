// Copyright 2026 moondng contributors
// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "a short CameraCalibration affects only that illuminant" {
  let identity = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
  let matrix = (10, [2, 1, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 1, 1, 1])
  for be in [true, false] {
    let samples = decode(container_fixture(be~)).to_le_bytes()
    for slot in 1..<=3 {
      let fields : Map[Int32, (Int32, Array[Int32])] = {
        50706: (1, [1, 6, 0, 0]),
        50721: matrix,
        50722: matrix,
        52531: matrix,
        50778: (3, [17]),
        50779: (3, [21]),
        52529: (3, [23]),
        50723: matrix,
        50724: matrix,
        52530: matrix,
      }
      fields[[50723, 50724, 52530][slot - 1]] = (10, [3, 2, 1, 1, 2, 3])
      let raw = decode(
        container_fixture(
          be~,
          root_omit=[254, 262, 50730, 50931, 50932],
          root_extra=fields,
        ),
      )
      assert_eq(raw.to_le_bytes(), samples)
      let c = raw.meta.camera
      let groups = [c.profile1, c.profile2.unwrap(), c.profile3.unwrap()]
      assert_eq(groups[slot - 1].calibration, identity)
      assert_eq(groups[slot % 3].calibration[0], 2.0)
      assert_true(
        raw.meta.compatibility.issues.any(i => {
          i.field == "CameraCalibration\{slot}"
        }),
      )
    }
  }
}

///|
test "malformed color tags fall back independently and keep raw samples" {
  let raw = decode(
    container_fixture(root_extra={
      50721: (10, [1, 1, 2, 1, 3, 1]),
      50964: (7, Array::make(9, 1)),
      50727: (5, [2, 1, 3, 1]),
      50728: (5, [1, 1, 2, 1, 3, 1, 4, 1]),
    }),
  )
  let c = raw.meta.camera
  assert_eq(c.profile1.color, [])
  assert_eq(c.profile1.forward, [])
  assert_eq(c.analog, [1.0, 1.0, 1.0])
  assert_eq(c.neutral, [])
  assert_eq(raw.to_le_bytes(), decode(container_fixture()).to_le_bytes())
  for
    name in ["ColorMatrix1", "ForwardMatrix1", "AnalogBalance", "AsShotNeutral"] {
    assert_eq(
      raw.meta.compatibility.issues.filter(i => i.field == name).length(),
      1,
    )
  }
}

///|
test "a numeric color tag uses its TIFF type and an illuminant uses its first value" {
  for be in [true, false] {
    let m = inspect_dng(
      container_fixture(be~, root_extra={
        50721: (9, [2, -1, 0, 0, 1, 0, 0, 0, 1]),
        50723: (5, [3, 2, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 1, 1, 1]),
        50727: (4, [1, 2, 3]),
        50728: hue_sat_field([0.5, 1.0, 0.25]),
        50778: (3, [21, 17]),
      }),
    )
    assert_eq(m.camera.profile1.color[1], -1.0)
    assert_eq(m.camera.profile1.calibration[0], 1.5)
    assert_eq(m.camera.analog, [1.0, 2.0, 3.0])
    assert_eq(m.camera.neutral, [0.5, 1.0, 0.25])
    assert_eq(m.camera.profile1.illuminant, 21)
    for
      name in [
        "ColorMatrix1", "CameraCalibration1", "AnalogBalance", "AsShotNeutral", "CalibrationIlluminant1",
      ] {
      assert_true(m.compatibility.issues.any(i => i.field == name))
    }
  }
}

///|
test "an unreadable third light or color matrix leaves the first pair usable" {
  let matrix = (10, [1, 1, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 1, 1, 1])
  let fields : Map[Int32, (Int32, Array[Int32])] = {
    50706: (1, [1, 6, 0, 0]),
    50721: matrix,
    50722: matrix,
    50778: (3, [17]),
    50779: (3, [21]),
  }
  fn image() -> RawImage raise DngError {
    decode(
      container_fixture(root_extra=fields, root_omit=[254, 262, 50931, 50932]),
    )
  }
  let reference = image()
  for tag in [52531, 52529] {
    fields[52531] = matrix
    fields[52529] = (3, [23])
    fields[tag] = if tag == 52531 { (10, [1, 1, 1, 1]) } else { (7, [23]) }
    let raw = image()
    assert_eq(raw.to_le_bytes(), reference.to_le_bytes())
    assert_eq(raw.develop().pixels, reference.develop().pixels)
    assert_true(raw.meta.camera.profile3 is None)
    let field = if tag == 52531 {
      "ColorMatrix3"
    } else {
      "CalibrationIlluminant3"
    }
    assert_eq(
      raw.meta.compatibility.issues.filter(i => i.field == field).length(),
      1,
    )
  }
  fields[52529] = (3, [23])
  fields[50964] = matrix
  fields[50965] = matrix
  let partial = image()
  assert_eq(partial.to_le_bytes(), reference.to_le_bytes())
  assert_true(
    partial.meta.compatibility.issues.any(i => i.field == "ForwardMatrix"),
  )
  let error = try {
    ignore(partial.develop())
    false
  } catch {
    Invalid("incomplete triple-illuminant calibration") => true
    e => raise e
  }
  assert_true(error)
}

///|
test "bad reduction tag shapes do not create an extra light on RGB cameras" {
  let m = inspect_dng(
    container_fixture(root_extra={
      50725: (10, [1, 1]),
      50726: (4, Array::make(9, 1)),
      52538: (10, [1, 1, 2, 1]),
    }),
  )
  assert_true(m.camera.profile2 is None)
  assert_true(m.camera.profile3 is None)
  for field in ["ReductionMatrix1", "ReductionMatrix2", "ReductionMatrix3"] {
    assert_true(m.compatibility.issues.any(i => i.field == field))
  }
}

///|
test "unusable alternate numeric types cannot prevent raw access" {
  for bad in [hue_sat_field([0.0, -1.0, 1.0]), (10, [1, 0, 1, 1, 1, 1])] {
    let raw = decode(
      container_fixture(root_extra={ 50727: bad, 50723: (3, Array::make(9, 0)) }),
    )
    assert_eq(raw.meta.camera.analog, [1.0, 1.0, 1.0])
    assert_eq(raw.meta.camera.profile1.calibration[0], 1.0)
    assert_true(
      raw.meta.compatibility.issues.any(i => i.field == "AnalogBalance"),
    )
    assert_true(
      raw.meta.compatibility.issues.any(i => i.field == "CameraCalibration1"),
    )
  }
}
