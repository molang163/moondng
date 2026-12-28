// SPDX-License-Identifier: Apache-2.0

///|
fn look_renderer(scene : Scene, photo : Photo) -> Renderer {
  Renderer::new(
    photo,
    Analysis::deferred(scene, photo),
    scene,
    scene.width,
    scene.height,
  )
}

///|
fn look_difference(a : Bytes, b : Bytes) -> Double {
  let mut total = 0.0
  for i, value in a {
    total += (value.to_int() - b[i].to_int()).abs().to_double()
  }
  total / a.length().to_double()
}

///|
test "camera look shares only the unchanged part of the display transform" {
  let scene = landscape(96, 72)
  let mut rows = 0
  fn camera(gain : Float) -> Photo {
    Photo::new(96, 72, to_display=(row, n, _, _, _, _) => {
      rows += 1
      for i in 0..<n {
        row[3 * i] *= gain
      }
    })
  }
  let photo = camera(0.8F)
  let renderer = Renderer::new(
    photo,
    scene.analysis(photo, haze=false),
    scene,
    96,
    72,
  )
  let trial = renderer.look_trial()
  let base = Edits::new()
  let plain = trial(base).bytes()
  let changed = { ..base, contrast: 22.0, blacks: 9.0, saturation: 18.0, }
  let color = trial(changed).bytes()
  assert_eq(rows, 72)
  assert_true(plain != color)
  assert_true(color == renderer.render(changed).bytes())
  let regional = { ..changed, exposure: 0.3, shadows: 32.0, highlights: -18.0, }
  let proof = look_renderer(scene, photo)
  assert_true(trial(regional).bytes() == proof.render(regional).bytes())
  let next = camera(1.4F)
  renderer.update(next, renderer.analysis)
  assert_true(
    trial(regional).bytes() ==
    look_renderer(scene, next).render(regional).bytes(),
  )
  renderer.update(next, Analysis::deferred(scene, next))
  let prior = rows
  ignore(trial(regional))
  assert_eq(rows, prior + 72)
}

///|
test "camera look returns a preset and preserves the current viewport" {
  let scene = landscape(144, 96)
  let photo = Photo::new(144, 96)
  let renderer = look_renderer(scene, photo)
  let base = Edits::new()
  let source = renderer.render(base).bytes()
  let target = renderer.render({
    ..base,
    exposure: -0.65,
    contrast: 20.0,
    saturation: 25.0,
  })
  let reference = target.bytes()
  let view = Renderer::new(
    photo,
    renderer.analysis,
    scene,
    32,
    24,
    x=11.0,
    y=56.0,
  )
  let open = view.render({ ..base, exposure: 1.0, sharpen: 25.0, })
  let previous = open.bytes()
  let fitted = view.camera_look(Some(target)).unwrap()
  assert_eq(open.bytes(), previous)
  assert_eq(target.bytes(), reference)
  assert_eq(Edits::parse(fitted.to_json()), fitted)
  assert_eq(fitted.geometry, base.geometry)
  assert_true(fitted.locals.is_empty())
  let result = renderer.render(fitted).bytes()
  assert_true(
    look_difference(reference, result) <
    0.4 * look_difference(reference, source),
  )
}

///|
test "camera look recognizes a turned and reflected preview" {
  let scene = landscape(96, 72)
  let photo = Photo::new(96, 72)
  let renderer = look_renderer(scene, photo)
  let base = Edits::new()
  let target = { ..base, brightness: 32.0, saturation: 23.0, }
  let turned = { ..base.geometry.rotate(1), mirror: true, }
  let small = Renderer::new(photo, renderer.analysis, scene, 54, 72, scale=0.75)
  let camera = small.render({ ..target, geometry: turned, })
  let fitted = renderer.camera_look(Some(camera)).unwrap()
  let reference = renderer.render(target).bytes()
  let source = renderer.render(base).bytes()
  let result = renderer.render(fitted).bytes()
  assert_true(
    look_difference(reference, result) <
    0.5 * look_difference(reference, source),
  )
}

///|
test "camera look ignores missing, monochrome and cropped previews" {
  let scene = landscape(96, 72)
  let photo = Photo::new(96, 72)
  let renderer = look_renderer(scene, photo)
  let base = Edits::new()
  assert_true(renderer.camera_look(None) is None)
  let gray = renderer.render({ ..base, monochrome: true, exposure: -0.5, })
  assert_true(renderer.camera_look(Some(gray)) is None)
  let crop = Renderer::new(
    photo,
    renderer.analysis,
    scene,
    48,
    36,
    x=30.0,
    y=34.0,
  )
  let different = crop.render({ ..base, exposure: -0.6, })
  assert_true(renderer.camera_look(Some(different)) is None)
  let narrow = Renderer::new(photo, renderer.analysis, scene, 48, 72)
  assert_true(renderer.camera_look(Some(narrow.render(base))) is None)
}

///|
test "camera look measures the caller's white balance transform" {
  let scene = landscape(96, 72)
  fn adjusted(k : Double, tint : Double) -> Photo {
    Photo::new(96, 72, to_linear=(row, n, _, _, _, _) => {
      let t = Float::from_double(k / 5000.0)
      for i in 0..<n {
        row[3 * i] *= t
        row[3 * i + 1] *= Float::from_double(1.0 - tint * 0.005)
        row[3 * i + 2] /= t
      }
    })
  }
  let renderer = look_renderer(scene, adjusted(5000.0, 0.0))
  let base = Edits::new()
  let target = look_renderer(scene, adjusted(5550.0, 6.0)).render(base)
  let fitted = renderer
    .camera_look(Some(target), as_shot=(5000.0, 0.0), balance=(k, t) => {
      Some(adjusted(k, t))
    })
    .unwrap()
  let kelvin = fitted.temperature.unwrap()
  assert_true(kelvin > 5200.0 && kelvin < 5800.0)
  let result = look_renderer(scene, adjusted(kelvin, fitted.tint)).render(
    fitted,
  )
  assert_true(look_difference(target.bytes(), result.bytes()) < 1.5)
}

///|
test "camera look leaves a local relighting alone" {
  let scene = landscape(96, 72)
  let renderer = look_renderer(scene, Photo::new(96, 72))
  let base = Edits::new()
  // No global edit can follow the light. The default is already the best
  // answer for the faint ones, but not a match for the strong one.
  for
    (gain, expected) in [(0.0F, Some(base)), (0.15F, Some(base)), (0.4F, None)] {
    let camera = renderer.render(base)
    for y in 49..<70 {
      for x in 8..<41 {
        let p = camera.index(x, y)
        for c in 0..<3 {
          camera.data[p + c] += gain
        }
      }
    }
    assert_eq(renderer.camera_look(Some(camera)), expected)
  }
}

///|
test "camera look tolerates small framing differences without changing geometry" {
  let scene = landscape(96, 72)
  let photo = Photo::new(96, 72)
  let renderer = look_renderer(scene, photo)
  let plain = Edits::new()
  let style = { ..plain, contrast: 28.0, exposure: 0.45, saturation: 20.0, }
  let crop = Renderer::new(
    photo,
    renderer.analysis,
    scene,
    92,
    68,
    x=2.0,
    y=2.0,
  )
  let camera = crop.render(style)
  let fitted = renderer.camera_look(Some(camera)).unwrap()
  assert_eq(fitted.geometry, plain.geometry)
  let reference = renderer.render(style).bytes()
  let source = renderer.render(plain).bytes()
  let result = renderer.render(fitted).bytes()
  assert_true(
    look_difference(reference, result) <
    0.5 * look_difference(reference, source),
  )
}

///|
/// Repeat each hue at several light levels so a color cast and an edit
/// to one band can be told apart.
fn look_chart() -> Renderer {
  let hues = [
    [1.0F, 0.12F, 0.12F],
    [1.0F, 0.4F, 0.1F],
    [1.0F, 0.9F, 0.14F],
    [0.15F, 1.0F, 0.15F],
    [0.15F, 1.0F, 1.0F],
    [0.12F, 0.15F, 1.0F],
    [0.5F, 0.13F, 1.0F],
    [1.0F, 0.15F, 0.7F],
  ]
  let data = FixedArray::makei(96 * 72 * 3, i => {
    let x = i / 3 % 96 / 12
    let y = i / 3 / 96 / 6
    let light = Float::from_double((y + 1).to_double() / 13.0)
    hues[x][i % 3] * light * light
  })
  look_renderer(Scene::new(96, 72, data), Photo::new(96, 72))
}

///|
test "camera look corrects a cast that varies with brightness" {
  let renderer = look_chart()
  let plain = Edits::new()
  let source = renderer.render(plain).bytes()
  let camera = renderer.render({
    ..plain,
    red_curve: [
      { x: 0.0, y: 0.0, },
      { x: 0.2, y: 0.255, },
      { x: 0.55, y: 0.49, },
      { x: 1.0, y: 1.0, },
    ],
    blue_curve: [
      { x: 0.0, y: 0.0, },
      { x: 0.2, y: 0.145, },
      { x: 0.55, y: 0.61, },
      { x: 1.0, y: 1.0, },
    ],
  })
  let reference = camera.bytes()
  let fit = renderer.camera_look(Some(camera)).unwrap()
  assert_true(!fit.red_curve.is_empty() && !fit.blue_curve.is_empty())
  assert_eq(fit.mixer, plain.mixer)
  assert_eq(Edits::parse(fit.to_json()), fit)
  let result = renderer.render(fit).bytes()
  assert_true(
    look_difference(reference, result) <
    0.6 * look_difference(reference, source),
  )
}

///|
test "camera look selects the mixer for changes to specific hues" {
  let renderer = look_chart()
  let plain = Edits::new()
  let source = renderer.render(plain).bytes()
  let style = Edits::new()
  style.mixer[0] = { hue: -40.0, saturation: -15.0, luminance: 24.0, }
  style.mixer[2] = { hue: 40.0, saturation: -20.0, luminance: -25.0, }
  style.mixer[3] = { hue: 37.0, saturation: -30.0, luminance: -15.0, }
  style.mixer[5] = { hue: -38.0, saturation: 15.0, luminance: 24.0, }
  let camera = renderer.render(style)
  let reference = camera.bytes()
  let fit = renderer.camera_look(Some(camera)).unwrap()
  assert_true(fit.mixer[3].hue > 0.0 && fit.mixer[5].hue < 0.0)
  assert_true(fit.red_curve.is_empty() && fit.blue_curve.is_empty())
  assert_eq(Edits::parse(fit.to_json()), fit)
  let result = renderer.render(fit).bytes()
  assert_true(
    look_difference(reference, result) <
    0.6 * look_difference(reference, source),
  )
}

///|
/// Sharma, Wu and Dalal's reference pairs, including achromatic and
/// nearly opposite hues on either side of the angle wrap.
test "camera look checks CIEDE2000 against published color pairs" {
  fn pair(a : LookLab, b : LookLab, expected : Double) -> Unit raise {
    assert_true((a.difference(b) - expected).abs() < 0.0001)
    assert_true((b.difference(a) - expected).abs() < 0.0001)
  }
  pair(
    { l: 50.0, a: 2.6772, b: -79.7751, },
    { l: 50.0, a: 0.0, b: -82.7485, },
    2.0425,
  )
  pair({ l: 50.0, a: 0.0, b: 0.0, }, { l: 50.0, a: -1.0, b: 2.0, }, 2.3669)
  pair(
    { l: 50.0, a: 2.49, b: -0.001, },
    { l: 50.0, a: -2.49, b: 0.0009, },
    7.1792,
  )
  pair(
    { l: 50.0, a: 2.49, b: -0.001, },
    { l: 50.0, a: -2.49, b: 0.0011, },
    7.2195,
  )
  pair(LookLab::linear(1.0, 1.0, 1.0), LookLab::linear(0.0, 0.0, 0.0), 100.0)
}

///|
test "camera look protects a small red subject even when blue dominates" {
  fn photo(n : Int32, red : Int32, blue : Int32) -> Raster {
    Raster::from_rgb8(
      100,
      100,
      Bytes::makei(30000, i => {
        if i / 3 < n {
          if i % 3 == 0 {
            red.to_byte()
          } else {
            b'\x20'
          }
        } else if i % 3 == 2 {
          blue.to_byte()
        } else {
          b'\x20'
        }
      }),
    )
  }
  let base = photo(30, 202, 240)
  let camera = photo(30, 224, 162)
  let bad = photo(30, 36, 162)
  let hues = LookHues::new(camera, 0, base)
  assert_eq(hues.counts[0], 30)
  assert_eq(hues.counts[5], 9970)
  let before = hues.errors(base)
  assert_true(hues.score(before, bad) is Rejected)
  assert_true(hues.score(before, camera) is Improved(_))
  assert_eq(LookHues::new(photo(29, 224, 162), 0, base).counts[0], 0)
  // Swap the roles. A blue patch can be retried only below one percent.
  for n in [99, 100] {
    let base = photo(10000 - n, 202, 240)
    let hues = LookHues::new(photo(10000 - n, 224, 162), 0, base)
    let score = hues.score(hues.errors(base), photo(10000 - n, 224, 240))
    if n == 99 {
      assert_true(score is SmallBand(5))
    } else {
      assert_true(score is Rejected)
    }
  }
}

///|
/// A red gradient and a 4 × 4 magenta patch. The wall drives the neighbouring
/// magenta slider too far. Only the target color of the patch varies.
test "camera look retries only the small band and keeps the first safe setting" {
  fn corner(i : Int32) -> Bool {
    i / 3 % 48 < 4 && i / 3 / 48 < 4
  }
  let data = FixedArray::makei(48 * 48 * 3, i => {
    let light = Float::from_int(i / 3 / 48 + 10) / 60.0F
    let rgb = if corner(i) {
      [0.68F, 0.07F, 0.45F]
    } else {
      [0.86F, 0.07F, if i / 3 % 48 < 24 { 0.3F } else { 0.035F }]
    }
    light * rgb[i % 3]
  })
  let renderer = look_renderer(Scene::new(48, 48, data), Photo::new(48, 48))
  let plain = Edits::new()
  let base = renderer.render_once(plain)
  let style = Edits::new()
  style.mixer[0] = { hue: 40.0, saturation: -15.0, luminance: 10.0, }
  style.mixer[7] = style.mixer[0]
  let wall = renderer.render(style).bytes()
  for (hue, expected) in [(20.0, Some(16.0)), (10.0, Some(8.0)), (0.0, None)] {
    let patch = Edits::new()
    patch.mixer[7] = { hue, saturation: 0.0, luminance: 0.0, }
    let pixels = renderer.render(patch).bytes()
    let camera = Raster::from_rgb8(
      48,
      48,
      Bytes::makei(wall.length(), i => {
        if corner(i) {
          pixels[i]
        } else {
          wall[i]
        }
      }),
    )
    let hues = LookHues::new(camera, 0, base)
    let before = hues.errors(base)
    let mixed = hues.mix(base, plain)
    assert_eq(hues.counts[7], 16)
    assert_eq(mixed.mixer[7].hue, 32.0)
    assert_true(hues.score(before, renderer.render(mixed)) is SmallBand(7))
    let fit = renderer.camera_look(Some(camera))
    assert_eq(fit.map(e => e.mixer[7].hue), expected)
    if fit is Some(edits) {
      assert_true(hues.score(before, renderer.render(edits)) is Improved(_))
      edits.mixer[7] = mixed.mixer[7]
      assert_eq(edits, mixed)
    }
  }
}

///|
test "camera look uses regional sliders only for a large tonal residual" {
  let scene = landscape(144, 96)
  let photo = Photo::new(144, 96)
  let renderer = look_renderer(scene, photo)
  let base = Edits::new()
  let source = renderer.render(base).bytes()
  let simple = renderer.render({ ..base, exposure: -0.4, })
  let fitted = renderer.camera_look(Some(simple)).unwrap()
  assert_eq(fitted.highlights, 0.0)
  assert_eq(fitted.shadows, 0.0)
  let target = renderer.render({ ..base, highlights: -80.0, shadows: 80.0, })
  let reference = target.bytes()
  let fit = renderer.camera_look(Some(target)).unwrap()
  assert_true(fit.highlights < 0.0 && fit.shadows > 0.0)
  let result = renderer.render(fit).bytes()
  assert_true(
    look_difference(reference, result) <
    0.4 * look_difference(reference, source),
  )
  assert_eq(Edits::parse(fit.to_json()), fit)
}
