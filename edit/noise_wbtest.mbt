// SPDX-License-Identifier: Apache-2.0

///|
/// Add noise with variance unit · x + floor to pixels with three values.
fn with_noise(
  data : FixedArray[Float],
  unit : Double,
  floor : Double,
) -> FixedArray[Float] {
  let pattern = grain_pattern.force()
  FixedArray::makei(data.length(), i => {
    let v = data[i].to_double()
    let n = pattern[(i / 3 + i % 3 * 21845) & 65535].to_double()
    Float::from_double(v + n * (unit * v + floor).sqrt())
  })
}

///|
/// Four fields of different brightness and color, 256 × 256 pixels.
fn fields() -> FixedArray[Float] {
  let colors : FixedArray[Float] = [
    0.05, 0.05, 0.05, 0.3, 0.3, 0.3, 0.25, 0.12, 0.08, 0.06, 0.12, 0.2,
  ]
  FixedArray::makei(256 * 256 * 3, i => {
    let field = i / 3 % 256 / 128 + i / 3 / 256 / 128 * 2
    colors[field * 3 + i % 3]
  })
}

///|
/// The four fields as flat parts.
fn measure_fields(data : FixedArray[Float]) -> NoiseSample {
  let parts = Array::makei(4, t => {
    FixedArray::makei(128 * 128 * 3, i => {
      let y = i / 384 + t / 2 * 128
      data[(y * 256 + t % 2 * 128) * 3 + i % 384]
    })
  })
  NoiseSample::new(
    FixedArray::makei(4 * 49152, i => parts[i / 49152][i % 49152]),
  ).unwrap()
}

///|
/// Mean and standard deviation of one channel in a rectangle of a picture
/// with 256 columns.
fn spread(
  data : FixedArray[Float],
  c : Int32,
  x : Int32,
  y : Int32,
  side : Int32,
) -> (Double, Double) {
  let mut sum = 0.0
  let mut squares = 0.0
  for j in y..<(y + side) {
    for i in x..<(x + side) {
      let v = data[(j * 256 + i) * 3 + c].to_double()
      sum += v
      squares += v * v
    }
  }
  let count = (side * side).to_double()
  let mean = sum / count
  (mean, (squares / count - mean * mean).max(0.0).sqrt())
}

///|
test "the cosine transform can be undone" {
  let pattern = grain_pattern.force()
  let block = FixedArray::makei(64, i => pattern[i])
  for i in 0..<8 {
    transform(block, i * 8, 1)
  }
  for i in 0..<8 {
    transform(block, i, 8)
  }
  for i in 0..<8 {
    restore(block, i, 8)
  }
  for i in 0..<8 {
    restore(block, i * 8, 1)
  }
  for i, v in block {
    assert_true((v / 64.0F - pattern[i]).abs() < 1.0e-5F)
  }
}

///|
test "flat parts are preferred over texture" {
  // The left half carries a pattern, the right half only noise.
  let data = FixedArray::makei(64 * 64 * 3, i => {
    let x = i / 3 % 64
    let y = i / 3 / 64
    if x < 32 && (x / 2 + y / 2) % 2 == 0 {
      0.3F
    } else {
      0.2F
    }
  })
  let overview = Scene::new(64, 64, with_noise(data, 1.0e-5, 0.0), step=16.0)
  let parts = overview.flat_parts(1024, 1024)
  assert_eq(parts.length(), 32)
  assert_true(parts.iter().all(p => p.0 >= 512))
}

///|
test "noise is measured without a profile" {
  for unit in [1.0e-4, 1.0e-3] {
    let sample = measure_fields(with_noise(fields(), unit, 16.0 * unit * unit))
    let found = sample.unit.to_double()
    assert_true((found / unit - 1.0).abs() < 0.12)
    // The steady values have noise of about one at every scale of the light.
    let total = sample.measure(1.0, false).total[0].to_double()
    assert_true((total / (0.7 * 0.7 + 2.0 * 0.15 * 0.15) - 1.0).abs() < 0.2)
  }
}

///|
test "noise goes, light and edges stay" {
  let clean = fields()
  let noisy = with_noise(clean, 5.0e-4, 4.0e-6)
  let sample = measure_fields(noisy)
  let scene = Scene::new(256, 256, noisy)
  let view = scene.view(Geometry::whole().mapping(256, 256), 256, 256)
  let quiet = view.quiet(sample, 50.0, 50.0, 0, 0, 256, 256).data
  for field in 0..<4 {
    let x = field % 2 * 128 + 24
    let y = field / 2 * 128 + 24
    for c in 0..<3 {
      let (_, before) = spread(noisy, c, x, y, 80)
      let (mean, after) = spread(quiet, c, x, y, 80)
      let light = clean[(y * 256 + x) * 3 + c].to_double()
      assert_true(after < before / 5.0)
      assert_true((mean / light - 1.0).abs() < 0.01)
    }
  }
  // The step between the upper fields is as steep as before.
  let mut step = 0.0
  for y in 24..<104 {
    step += (quiet[(y * 256 + 129) * 3 + 1] - quiet[(y * 256 + 126) * 3 + 1]).to_double()
  }
  assert_true((step / 80.0 / 0.25 - 1.0).abs() < 0.05)
  // Half the amount leaves half of the noise.
  let half = view.quiet(sample, 25.0, 25.0, 0, 0, 256, 256).data
  let (_, before) = spread(noisy, 1, 24, 24, 80)
  let (_, after) = spread(half, 1, 24, 24, 80)
  assert_true((after / before - 0.5).abs() < 0.05)
}

///|
test "changing the noise measurement invalidates removed light and color" {
  let data = with_noise(fields(), 5.0e-4, 4.0e-6)
  let scene = Scene::new(256, 256, data)
  let first = Photo::new(
    256,
    256,
    noise=measure_fields(with_noise(fields(), 1.0e-4, 1.0e-6)),
  )
  let next = Photo::new(256, 256, noise=measure_fields(data))
  let edits = { ..Edits::new(), noise: 50.0, color_noise: 50.0, }
  let r = Renderer::new(first, Analysis::new(scene, first), scene, 64, 64)
  let original = r.render(edits).bytes(bits=16)
  let analysis = Analysis::new(scene, next)
  r.update(next, analysis)
  let expected = Renderer::new(next, analysis, scene, 64, 64)
    .render(edits)
    .bytes(bits=16)
  assert_true(expected != original)
  assert_true(r.render(edits).bytes(bits=16) == expected)
}

///|
test "parts cleaned separately fit together" {
  let noisy = with_noise(fields(), 5.0e-4, 4.0e-6)
  let photo = Photo::new(256, 256, noise=measure_fields(noisy))
  let scene = Scene::new(256, 256, noisy)
  let analysis = Analysis::new(scene, photo)
  let edits = { ..Edits::new(), noise: 50.0, color_noise: 50.0, sharpen: 40.0, }
  for scale in [1.0, 0.5] {
    let side = (256.0 * scale).to_int()
    let whole = part(scene, photo, analysis, edits, scale, 0, 0, side, side)
    let renderer = Renderer::new(
      photo,
      analysis,
      scene,
      40,
      30,
      x=61.0 / scale,
      y=43.0 / scale,
      scale~,
    )
    let tile = renderer.render_once(edits).pixels()
    assert_eq(tile, renderer.render(edits).pixels())
    for i in 0..<3600 {
      let a = whole[((43 + i / 120) * side + 61) * 3 + i % 120]
      assert_true((a - tile[i]).abs() < 1.0F / 255.0F)
    }
  }
  // Nothing happens without a measurement or without an amount.
  let plain = part(scene, photo, analysis, Edits::new(), 1.0, 0, 0, 256, 256)
  let photo = Photo::new(256, 256)
  let edits = { ..edits, sharpen: 0.0, }
  assert_eq(plain, part(scene, photo, analysis, edits, 1.0, 0, 0, 256, 256))
}

///|
test "remove isolated light, dark and colored points without erasing thin lines" {
  let noisy = with_noise(fields(), 5.0e-4, 4.0e-6)
  let sample = measure_fields(noisy)
  let bright = 256 * 64 + 42
  let dark = 256 * 64 + 174
  let red = 256 * 86 + 70
  for c in 0..<3 {
    noisy[bright * 3 + c] = 0.9F
    noisy[dark * 3 + c] = 0.0F
    for j in 36..<96 {
      noisy[(256 * j + 20) * 3 + c] = 0.9F
    }
  }
  noisy[red * 3] = 1.0F
  let scene = Scene::new(256, 256, noisy)
  let view = scene.view(Geometry::whole().mapping(256, 256), 256, 256)
  let quiet = view.quiet(sample, 50.0, 50.0, 0, 0, 256, 256).data
  for c in 0..<3 {
    assert_true((quiet[bright * 3 + c] - 0.05F).abs() < 0.025F)
    assert_true((quiet[dark * 3 + c] - 0.30F).abs() < 0.05F)
    assert_true((quiet[red * 3 + c] - 0.05F).abs() < 0.025F)
    assert_true(quiet[(256 * 64 + 20) * 3 + c] > 0.8F)
  }
  let half = view.quiet(sample, 25.0, 25.0, 0, 0, 256, 256).data
  assert_true(quiet[bright * 3] < half[bright * 3] && half[bright * 3] < 0.9F)
  assert_true(quiet[dark * 3] > half[dark * 3] && half[dark * 3] > 0.0F)
  assert_eq(noisy[red * 3], 1.0F)
}

///|
test "reduce color differences across 16 pixel patches" {
  let noisy = with_noise(FixedArray::make(256 * 256 * 3, 0.1F), 5.0e-4, 4.0e-6)
  let pattern = grain_pattern.force()
  for i in 0..<(256 * 256) {
    let block = i / 256 / 16 * 16 + i % 256 / 16
    let stain = pattern[block] * 0.002F
    noisy[i * 3] += stain
    noisy[i * 3 + 2] -= stain
  }
  let sample = measure_fields(noisy)
  let scene = Scene::new(256, 256, noisy)
  let view = scene.view(Geometry::whole().mapping(256, 256), 256, 256)
  let quiet = view.quiet(sample, 0.0, 50.0, 0, 0, 256, 256).data
  fn mottling(pixels : FixedArray[Float]) -> Double {
    let mut err = 0.0
    for y in 1..<15 {
      for x in 1..<15 {
        let (r, _) = spread(pixels, 0, x * 16, y * 16, 16)
        let (b, _) = spread(pixels, 2, x * 16, y * 16, 16)
        err += (r - b) * (r - b)
      }
    }
    (err / 196.0).sqrt()
  }
  assert_true(mottling(quiet) < 0.5 * mottling(noisy))
}
