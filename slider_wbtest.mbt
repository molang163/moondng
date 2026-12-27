// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// XYZ (Y = 1) from Krystek's rational functions with complex-step
// derivatives for the isotherms. The identity sensor reads XYZ directly.
test "manual temperature and tint round-trip at the editor limits" {
  let identity = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
  let base = color_fixture()
  let camera = {
    ..base,
    analog: [1.0, 1.0, 1.0],
    profile1: { ..base.profile1, color: identity, calibration: identity, },
  }
  for
    (temperature, tint, x, z, bounded_rgb) in [
      (2000.0, -150.0, 1.49995984769661, 0.96738973595033, None),
      (2000.0, 0.0, 1.27421808182755, 0.14526314626682, None),
      // The short-wave cone ratio to D50 is 0.05973152. The DNG SDK
      // limits it to 0.1, so the measured neutral no longer renders gray.
      // Solve the bounded PCS-to-camera matrix at first saturation, then
      // adapt D50 to D65 and solve for the sRGB primary coefficients.
      (
        4000.0,
        145.0,
        0.79207107604472,
        0.08409669434315,
        Some([1.019313604238151, 1.011439267345468, 0.552186429305872]),
      ),
      (15000.0, -150.0, 1.31316868293965, 2.07586144334761, None),
      (15000.0, 150.0, 0.69558970075257, 1.47318365910153, None),
    ] {
    let neutral = [x, 1.0, z]
    let sum = x + 1.0 + z
    let peak = x.max(1.0).max(z)
    for
      t in [
        color_transform(camera, temperature~, tint~),
        color_transform({ ..camera, neutral, }),
        color_transform({
          ..camera,
          neutral: [],
          white_xy: [x / sum, 1.0 / sum],
        }),
      ] {
      assert_true((t.temperature - temperature).abs() < 1.0e-6)
      assert_true((t.tint - tint).abs() < 1.0e-8)
      check_rgb(t.gains, [peak / x, peak, peak / z])
      check_rgb(
        transformed_rgb(t, neutral),
        bounded_rgb.unwrap_or([peak, peak, peak]),
      )
    }
  }
}

///|
test "resetting both editor white controls restores the camera rendering" {
  let src = decode(container_fixture(extra={ 50714: (3, [0, 0]) }))
  let camera = { ..color_fixture(), profile2: Some(tungsten_profile()), }
  let raw = { ..src, meta: { ..src.meta, camera, }, }
  for i in 0..<raw.samples.length() {
    raw.samples[i] = (500 + 70 * i).to_uint16()
  }
  let shot = raw.scene_color()
  let temp = shot.temperature
  let tint = shot.tint
  let original = raw.develop().pixels
  for (k, value) in [(2000.0, -150.0), (15000.0, 150.0), (temp, tint)] {
    check_scene(raw, temperature=k, tint=value)
  }
  assert_eq(raw.develop(temperature=temp, tint~).pixels, original)
  assert_eq(raw.develop(tint=0.0).pixels, original)
}
