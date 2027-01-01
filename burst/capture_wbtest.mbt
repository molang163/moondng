// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "the same Model does not override two different UniqueCameraModel tags" {
  let a = @dng.decode(sensor(32, 32, camera=0x314141))
  let b = @dng.decode(sensor(32, 32, camera=0x324141))
  assert_eq(a.meta.model, b.meta.model)
  let result = Ok(prepare([a, b])) catch { e => Err(e) }
  assert_true(result is Err(@dng.InvalidOption(_)))
}

///|
test "ignore a frame far above white even when no signature passes the cutoff" {
  let short = exposure_photo(0, 0, 0, 1)
  let high = exposure_photo(1, 0, 0, 1)
  // Linearized samples can far exceed the declared white level.
  high.samples.fill(30000)
  for images in [[short, high], [high, short]] {
    let plan = prepare(images)
    assert_eq(plan.aligned, 1)
    assert_eq(merge(images).to_le_bytes(), short.to_le_bytes())
  }
  let long = exposure_photo(2, 0, 0, 4)
  let hdr = bracket([long, high, short])
  assert_eq(hdr.reference, 2)
  assert_false(hdr.alignments[1].usable)
}

///|
test "compare exposure within groups with and without FNumber" {
  let a = @dng.decode(sensor(32, 32, aperture=2))
  let b = @dng.decode(sensor(32, 32))
  a.samples.fill(464)
  b.samples.fill(466)
  assert_eq(prepare([a, b], reference=0).aligned, 2)
  assert_true(@shots.levels([a, b]) is None)
  let x = @dng.decode(sensor(32, 32, aperture=2, shutter=2))
  let y = @dng.decode(sensor(32, 32, shutter=2))
  assert_true(@shots.varied([a, b, x]))
  assert_true(@shots.varied([a, b, y]))
}

///|
test "do not merge or denoise the pre-curve samples of a lossy DNG" {
  let camera = @write.Camera::new(
    "Test",
    Bayer(RGGB),
    color_matrix=[1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0],
    neutral=[1.0, 1.0, 1.0],
  )
  let raw = @dng.decode(sensor(32, 32))
  raw.samples.fill(464)
  let source = @write.encode(raw.data, width=32, height=32, bits=12, camera~)
  let lossy = @write.convert(source, compression=LossyJPEGXL(0.2))
  let compressed = @dng.decode(lossy)
  let images = [@dng.decode(source), compressed]
  let stack = Ok(merge(images)) catch { e => Err(e) }
  let hdr = Ok(bracket(images)) catch { e => Err(e) }
  let clean = Ok(denoise(compressed)) catch { e => Err(e) }
  assert_true(stack is Err(@dng.Unsupported(_)))
  assert_true(hdr is Err(@dng.Unsupported(_)))
  assert_true(clean is Err(@dng.Unsupported(_)))
  assert_eq(merge([compressed]).to_le_bytes(), compressed.to_le_bytes())
  assert_eq(denoise_dng(lossy, strength=0.0), lossy)
}
