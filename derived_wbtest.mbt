// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "replace a Bayer raster without replaying its lookup table or file layout" {
  let input = decode(container_fixture(extra={ 50712: (3, [1, 10, 20]) }))
  input.samples[7] = 3
  let codes = input.bayer_codes()
  assert_eq(codes[7], 20)
  let output = input.with_mosaic(U16(codes), black=[2.0], white=38.0, noise_profile=[
    0.001, 0.0,
  ])
  assert_eq(output.linearize().values[0], 0.5)
  assert_eq(output.meta.hints.noise_profile[0].scale, 0.001)
  assert_eq(output.meta.linearization_entries, 0)
  assert_eq(output.blocks().length(), 0)
  assert_eq(output.meta.crop, input.meta.crop)
  assert_eq(input.samples[7], 3)
  assert_eq(input.blocks().length(), 2)
  let f = input.with_mosaic(F32(FixedArray::make(30, 0.25F)), white=1.0)
  assert_eq(f.samples.length(), 0)
  assert_eq(f.linearize().values[0], 0.25)
  for n in [[0.0, 0.0], [1.0], [1.0, -1.0]] {
    assert_true(
      (Ok(input.with_mosaic(U16(codes), white=1.0, noise_profile=n)) catch {
        e => Err(e)
      })
      is Err(InvalidOption(_)),
    )
  }
  assert_true(
    (Ok(input.with_mosaic(U16(make_samples(29)), white=1.0)) catch {
      e => Err(e)
    })
    is Err(InvalidOption(_)),
  )
}
