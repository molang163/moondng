// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "DNG sensor hints use the image's noise model and preserve unknowns" {
  for be in [false, true] {
    let doubles = if be { [0x3fe00000, 0, 0, 0] } else { [0, 0x3fe00000, 0, 0] }
    let data = container_fixture(
      be~,
      root_extra={
        50731: (5, [3, 2]),
        50732: (5, [1, 2]),
        50734: (5, [3, 4]),
        50935: (5, [1, 4]),
        51041: (12, doubles),
      },
      extra={
        50733: (4, [-1]),
        50737: (5, [2, 1]),
        50738: (5, [0, 1]),
        50935: (5, [0, 0]),
        50830: (3, [0, 0, 1, 6, 1, 0, 5, 1]),
      },
    )
    let m = inspect_dng(data)
    let h = m.hints
    assert_eq(h.baseline_noise, 1.5)
    assert_eq(h.baseline_sharpness, 0.5)
    assert_eq(h.linear_response_limit, 0.75)
    assert_eq(h.shadow_scale, 1.0)
    assert_eq(h.bayer_green_split, 0xffff_ffffU)
    assert_eq(h.chroma_blur_radius, Some(2.0))
    assert_eq(h.anti_alias_strength, 0.0)
    assert_eq(h.noise_reduction_applied, None)
    assert_eq(h.noise_profile.length(), 1)
    assert_eq(h.noise_profile[0].scale, 0.5)
    assert_eq(h.noise_profile[0].offset, 0.0)
    assert_eq(m.masked_areas, [
      { x: 0, y: 0, width: 6, height: 1, },
      { x: 0, y: 1, width: 1, height: 4, },
    ])
  }
}

///|
test "rational NoiseProfile uses scale-offset pairs and reports a nonstandard type" {
  for kind in [5, 10] {
    let m = inspect_dng(
      container_fixture(extra={
        51041: (kind, [1105341, 2147483647, 0, 1, 1, 4, 0, 1, 1, 2, 0, 1]),
        50738: (5, [0, 0]),
      }),
    )
    let models = m.hints.noise_profile
    assert_eq(models.length(), 3)
    assert_eq(models[0].scale, 1105341.0 / 2147483647.0)
    assert_eq(models[1].scale, 0.25)
    assert_eq(models[2].offset, 0.0)
    assert_eq(m.hints.anti_alias_strength, 1.0)
    for field in ["NoiseProfile", "AntiAliasStrength"] {
      assert_true(m.compatibility.issues.any(i => i.field == field))
    }
  }
  for bad in [[-1, 1, 0, 1], [1, 1, -1, 1], [1, 0, 0, 1]] {
    let m = inspect_dng(container_fixture(extra={ 51041: (10, bad) }))
    assert_true(m.hints.noise_profile.is_empty())
    assert_eq(
      m.compatibility.issues.filter(i => i.field == "NoiseProfile").length(),
      1,
    )
  }
}

///|
test "invalid MaskedAreas are discarded together without changing stored samples" {
  let reference = decode(container_fixture())
  for
    data in [
      container_fixture(omit=[50829], extra={ 50830: (3, [0, 0, 1, 6]) }),
      container_fixture(extra={ 50830: (3, [0, 0, 1, 1, 0, 0, 1, 2]) }),
      container_fixture(extra={ 50830: (3, [0, 0, 2, 2]) }),
      container_fixture(extra={ 50830: (4, [0, 0, 1, 7]) }),
      container_fixture(extra={ 50830: (3, [0, 1, 2]) }),
      container_fixture(extra={ 50830: (1, [0, 0, 1, 6]) }),
    ] {
    let image = decode(data)
    assert_eq(image.to_le_bytes(), reference.to_le_bytes())
    assert_eq(image.meta.black, reference.meta.black)
    assert_true(image.meta.masked_areas.is_empty())
    assert_eq(
      image.meta.compatibility.issues
      .filter(i => i.field == "MaskedAreas")
      .length(),
      1,
    )
  }
}

///|
test "the MaskedAreas count limit still applies without ActiveArea" {
  let data = container_fixture(omit=[50829], extra={ 50830: (3, [0, 0, 1, 6]) })
  let (_, raw, _) = raw_ifds(data)
  let fields = data.to_array()
  let at = raw.entries[50830]
  store_tiff_uint(fields, at + 4, 4 * 1025, 4, true)
  store_tiff_uint(fields, at + 8, data.length(), 4, true)
  assert_true(
    container_error(Bytes::from_array(fields) + Bytes::make(8 * 1025, 0))
    is Unsupported("too many MaskedAreas rectangles"),
  )
}

///|
test "malformed sensor advice is reported separately from crop errors" {
  for
    extra in [
      { 51041: (12, [0, 0, 0, 0]) },
      { 51041: (12, [0, 0x3ff00000, 0, 0x7ff00000]) },
      { 51041: (12, [0, 0x3ff00000]) },
      { 50738: (5, [2, 1]) },
      { 50935: (5, [1, 0]) },
      { 50935: (5, [2, 1]) },
    ] {
    let m = decode(container_fixture(extra~)).meta
    assert_eq(m.hints.noise_profile.length(), 0)
    assert_eq(m.hints.anti_alias_strength, 1.0)
    assert_eq(m.hints.noise_reduction_applied, None)
    let field = if extra.contains(51041) {
      "NoiseProfile"
    } else if extra.contains(50738) {
      "AntiAliasStrength"
    } else {
      "NoiseReductionApplied"
    }
    assert_true(m.compatibility.issues.any(i => i.field == field))
  }
  let m = decode(
      container_fixture(root_extra={ 50734: (5, [5, 4]), 50732: (5, [3, 2]) }, extra={
        50733: (3, [1]),
        50737: (5, [1, 0]),
        50935: (5, [0, 0]),
      }),
    ).meta
  assert_eq(m.hints.baseline_sharpness, 1.5)
  assert_eq(m.hints.linear_response_limit, 1.0)
  assert_eq(m.hints.bayer_green_split, 0U)
  assert_eq(m.hints.chroma_blur_radius, None)
  for field in ["LinearResponseLimit", "BayerGreenSplit", "ChromaBlurRadius"] {
    assert_true(m.compatibility.issues.any(i => i.field == field))
  }
  assert_false(
    m.compatibility.issues.any(i => i.field == "NoiseReductionApplied"),
  )
  for
    extra in [
      { 51125: (5, [0, 1, 1, 2, 1, 1, 1, 2]) },
      { 51125: (5, [0, 1, 0, 1, 3, 2, 1, 1]) },
    ] {
    assert_true(container_error(container_fixture(extra~)) is Invalid(_))
  }
}

///|
test "DefaultUserCrop selects the right column of a shifted crop before rotation" {
  let full = decode(linear_fixture())
  let raw = decode(
    linear_fixture(extra={ 51125: (5, [0, 1, 1, 2, 1, 1, 1, 1]) }),
  )
  assert_eq(raw.to_le_bytes(), full.to_le_bytes())
  let image = raw.develop(stage=Sensor, tone=Linear, bits=16)
  assert_eq(raw.meta.display_size(), Some((2, 1)))
  assert_eq(raw.source_position(0, 0), Some((2, 1)))
  assert_eq(raw.source_position(1, 0), Some((2, 0)))
  assert_eq(image.pixels, b"\xff\xff\x80\x00\x00\x00\xff\xff\x00\x00\x80\x00")
}
