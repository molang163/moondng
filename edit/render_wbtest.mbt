// SPDX-License-Identifier: Apache-2.0

///|
/// A landscape with a bright sky, a dark foreground, texture and colors.
fn landscape(width : Int32, height : Int32) -> Scene {
  let data = FixedArray::makei(width * height * 3, i => {
    let c = i % 3
    let x = (i / 3 % width).to_double() / width.to_double()
    let y = (i / 3 / width).to_double() / height.to_double()
    let hill = 0.45 + 0.1 * @math.sin(7.0 * x)
    let texture = 1.0 + 0.25 * @math.sin(90.0 * x) * @math.cos(80.0 * y)
    let v = if y < hill {
      [0.55, 0.75, 1.1][c] * (0.6 + 0.6 * x)
    } else {
      [0.035, 0.04, 0.018][c] * texture * (0.4 + 2.0 * y)
    }
    Float::from_double(v)
  })
  Scene::new(width, height, data)
}

///|
fn edits_for(change : String) -> Edits raise {
  Edits::parse(@json.parse(change))
}

///|
/// Render a rectangle of the finished picture.
fn part(
  scene : Scene,
  photo : Photo,
  analysis : Analysis,
  edits : Edits,
  scale : Double,
  x : Int32,
  y : Int32,
  width : Int32,
  height : Int32,
) -> FixedArray[Float] {
  Renderer::new(
    photo,
    analysis,
    scene,
    width,
    height,
    x=x.to_double() / scale,
    y=y.to_double() / scale,
    scale~,
  )
  .render(edits)
  .pixels()
}

///|
/// The values without the margins.
fn Raster::pixels(self : Raster) -> FixedArray[Float] {
  let line = self.width * 3
  FixedArray::makei(line * self.height, i => {
    self.data[self.index(0, i / line) + i % line]
  })
}

///|
fn difference(a : FixedArray[Float], b : FixedArray[Float]) -> Float {
  let mut most = 0.0F
  for i, v in a {
    most = most.max((v - b[i]).abs())
  }
  most
}

///|
let strong_edits : String =
  #|{"exposure": 0.4, "contrast": 25, "highlights": -80, "shadows": 60,
  #| "whites": 20, "blacks": -15, "clarity": 40, "dehaze": 30, "vibrance": 40,
  #| "saturation": 10, "curve": [[0, 0.02], [0.5, 0.55], [1, 1]],
  #| "red_curve": [[0, 0], [0.5, 0.52], [1, 1]],
  #| "mixer": [{}, {}, {"hue": 20}, {}, {}, {"saturation": 30, "luminance": -20}],
  #| "highlight_tint": {"hue": 60, "strength": 20}, "vignette": -30,
  #| "sharpen": 60, "grain": 20,
  #| "locals": [
  #|  {"shape": {"kind": "linear", "from": [0.5, 0], "to": [0.5, 0.6]}, "exposure": -0.7, "warmth": 20},
  #|  {"shape": {"kind": "radial", "center": [0.3, 0.7], "width": 0.2, "height": 0.2},
  #|   "shadows": 50, "clarity": 30, "saturation": 40},
  #|  {"shape": {"kind": "brush", "strokes": [{"points": [[0.2, 0.2], [0.8, 0.4]], "radius": 0.05}]},
  #|   "tint": 20, "highlights": -30}]}

///|
test "a one-shot strip may consume the linear cache but never the scene" {
  let scene = landscape(88, 64)
  let original = scene.levels[0].data.copy()
  let camera = Photo::new(88, 64, to_linear=(row, count, _, _, _, _) => {
    for i in 0..<count {
      row[3 * i] *= 1.3F
    }
  })
  let strong = edits_for(strong_edits)
  for photo in [Photo::new(88, 64), camera] {
    let analysis = Analysis::new(scene, photo)
    let renderer = Renderer::new(photo, analysis, scene, 88, 19, y=16.0)
    for edits in [Edits::new(), strong] {
      let expected = renderer.render(edits).data.copy()
      let linear = renderer.linear_view(edits)
      let saved = renderer.render_once(edits)
      assert_true(physical_equal(saved.data, linear.data))
      assert_eq(saved.data, expected)
      assert_eq(renderer.render(edits).data, expected)
      ignore(renderer.render(Edits::new()))
      assert_eq(saved.data, expected)
      assert_eq(scene.levels[0].data, original)
    }
  }
}

///|
test "a plain preview skips region maps and the first regional edit measures them once" {
  let scene = landscape(80, 53)
  let photo = Photo::new(80, 53)
  let eager = Analysis::new(scene, photo)
  let pending = Analysis::deferred(scene, photo)
  let preview = Renderer::new(photo, pending, scene, 80, 53)
  assert_true(eager.regions.peek() is Some(_))
  for edits in [Edits::new(), { ..Edits::new(), exposure: 0.5, }] {
    ignore(preview.render(edits))
    assert_true(pending.regions.peek() is None)
  }
  let edits = edits_for(strong_edits)
  let brightness = { ..edits, dehaze: 0.0, }
  assert_eq(
    preview.render(brightness).pixels(),
    part(scene, photo, eager, brightness, 1.0, 0, 0, 80, 53),
  )
  assert_true(pending.regions.peek() is None)
  assert_true(pending.brightness is Some(light) && light.peek() is Some(_))
  let expected = part(scene, photo, eager, edits, 1.0, 0, 0, 80, 53)
  assert_eq(preview.render(edits).pixels(), expected)
  guard pending.regions.peek() is Some(first) else {
    fail("missing region maps")
  }
  ignore(preview.render({ ..edits, dehaze: 66.0, }))
  assert_true(physical_equal(first, pending.regions.force()))
  assert_true(pending.brightness is None)
  assert_eq(
    preview.render(brightness).pixels(),
    part(scene, photo, eager, brightness, 1.0, 0, 0, 80, 53),
  )
}

///|
test "without edits the engine reproduces the default rendering" {
  let scene = landscape(60, 40)
  let photo = Photo::new(60, 40)
  let analysis = Analysis::new(scene, photo)
  let out = part(scene, photo, analysis, Edits::new(), 1.0, 0, 0, 60, 40)
  let source = scene.levels[0].data
  for p in 0..<2400 {
    let r = source[p * 3].to_double()
    let g = source[p * 3 + 1].to_double()
    let b = source[p * 3 + 2].to_double()
    // The Double formula of the development package.
    let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
    let scale = (2.0 + y) / (1.0 + 2.0 * y)
    let peak = r.max(g).max(b)
    let luma = y * scale
    let chroma = (1.0 - luma) / (peak - y)
    for c in 0..<3 {
      let v = source[p * 3 + c].to_double()
      let v = if y >= 1.0 {
        1.0
      } else if peak * scale <= 1.0 {
        v * scale
      } else {
        luma + chroma * (v - y)
      }
      assert_true(
        (out[p * 3 + c].to_double() - srgb_encode(v.clamp(min=0.0, max=1.0))).abs() <
        1.0e-5,
      )
    }
  }
}

///|
test "recoloring a full-size crop always starts from the scene" {
  let data = numbered(10, 8)
  let scene = Scene::new(10, 8, data, x=4.0, y=7.0)
  fn camera(gain : Float) {
    Photo::new(24, 24, to_linear=(row, n, _, _, _, _) => {
      for i in 0..<(n * 3) {
        row[i] *= gain
      }
    })
  }
  let photo = camera(1.0F)
  let renderer = Renderer::new(
    photo,
    Analysis::new(scene, photo),
    scene,
    5,
    3,
    x=6.0,
    y=10.0,
  )
  for gain in [2.0F, 0.5F, 1.0F] {
    let photo = camera(gain)
    renderer.update(photo, Analysis::new(scene, photo))
    let result = renderer.linear_view(Edits::new()).data
    for i in 0..<result.length() {
      let p = ((i / 15 + 3) * 10 + 2) * 3 + i % 15
      assert_eq(result[i], Float::from_int(p) * gain)
    }
  }
  assert_eq(data, numbered(10, 8))
}

///|
test "brightness moves midtones but keeps black and white" {
  let scene = Scene::new(3, 1, [
    0.0F, 0.0F, 0.0F, 0.5F, 0.5F, 0.5F, 1.0F, 1.0F, 1.0F,
  ])
  let photo = Photo::new(3, 1)
  let analysis = Analysis::new(scene, photo)
  for (amount, middle) in [(-50, 1.0 / 3.0), (0, 0.5), (50, 2.0 / 3.0)] {
    let edits = edits_for("{\"brightness\":\{amount}}")
    let rgb = part(scene, photo, analysis, edits, 1.0, 0, 0, 3, 1)
    let display = middle * (2.0 + middle) / (1.0 + 2.0 * middle)
    for c in 0..<3 {
      assert_eq(rgb[c], 0.0F)
      assert_true(
        (rgb[3 + c].to_double() - srgb_encode(display)).abs() < 1.0e-5,
      )
      assert_eq(rgb[6 + c], 1.0F)
    }
  }
}

///|
test "separately rendered parts fit together without a seam" {
  let scene = landscape(160, 120)
  let photo = Photo::new(160, 120)
  let analysis = Analysis::new(scene, photo)
  for
    geometry in [
      "{}", "{\"angle\": 4, \"width\": 0.7, \"height\": 0.7, \"quarter_turns\": 1}",
    ] {
    let edits = {
      ..edits_for(strong_edits),
      geometry: Geometry::parse(@json.parse(geometry)),
    }
    let (w, h) = edits.geometry.output_size(160, 120)
    let whole = part(scene, photo, analysis, edits, 1.0, 0, 0, w, h)
    let tile = part(scene, photo, analysis, edits, 1.0, 17, 31, 40, 30)
    for y in 0..<30 {
      for i in 0..<120 {
        let a = whole[((31 + y) * w + 17) * 3 + i]
        assert_true((a - tile[y * 120 + i]).abs() < 2.0e-3F)
      }
    }
  }
}

///|
test "a reduced preview shows the same picture as the export" {
  let scene = landscape(320, 240)
  let photo = Photo::new(320, 240)
  let analysis = Analysis::new(scene, photo)
  let edits = { ..edits_for(strong_edits), grain: 0.0, sharpen: 0.0, }
  let full = part(scene, photo, analysis, edits, 1.0, 0, 0, 320, 240)
  let small = part(scene, photo, analysis, edits, 0.25, 0, 0, 80, 60)
  let mut sum = 0.0
  for y in 0..<60 {
    for x in 0..<80 {
      for c in 0..<3 {
        let mut mean = 0.0F
        for k in 0..<16 {
          mean += full[((y * 4 + k / 4) * 320 + x * 4 + k % 4) * 3 + c]
        }
        sum += (mean / 16.0F - small[(y * 80 + x) * 3 + c]).abs().to_double()
      }
    }
  }
  assert_true(sum / 14400.0 < 0.006)
}

///|
test "highlights come down and shadows come up without reversing tones" {
  // A slow brightness ramp over nine stops ending one stop above white.
  let scene = Scene::new(
    900,
    20,
    FixedArray::makei(900 * 20 * 3, i => {
      Float::from_double(
        @math.pow(2.0, (i / 3 % 900).to_double() / 100.0 - 8.0),
      )
    }),
  )
  let photo = Photo::new(900, 20)
  let analysis = Analysis::new(scene, photo)
  fn line(text : String) -> Array[Float] raise {
    let out = part(scene, photo, analysis, edits_for(text), 1.0, 0, 0, 900, 20)
    Array::makei(900, x => out[(10 * 900 + x) * 3])
  }

  let plain = line("{}")
  assert_eq(plain[810], 1.0F)
  let recovered = line("{\"highlights\": -100}")
  // One and a half stops above the display white is still short of white.
  assert_true(recovered[880] < 0.97F)
  assert_true((recovered[300] - plain[300]).abs() < 0.01F)
  let opened = line("{\"shadows\": 100}")
  assert_true(opened[300] > plain[300] + 0.1F)
  assert_true((opened[800] - plain[800]).abs() < 0.01F)
  for
    text in [
      "{\"highlights\": -100}", "{\"highlights\": 100}", "{\"shadows\": 100}", "{\"shadows\": -100}",
      "{\"whites\": -100}", "{\"whites\": 100}", "{\"highlights\": -100, \"shadows\": 100, \"whites\": -100}",
      "{\"contrast\": 100, \"blacks\": 100}", "{\"contrast\": -100, \"blacks\": -100}",
    ] {
    let values = line(text)
    for x in 1..<900 {
      assert_true(values[x] >= values[x - 1] - 1.0e-5F)
    }
  }
  // A vertical feather gives each row a different, constant mask weight.
  // Check full coverage, overlapping masks and the fade back to zero.
  let mask = Local::new(Linear({ x: 0.5, y: 0.5, }, { x: 0.5, y: 0.8, }))
  let darken = { ..mask, highlights: -100.0, }
  let lift = { ..mask, shadows: 100.0, }
  let base = { ..Edits::new(), whites: -100.0, }
  fn raster(edits : Edits) -> FixedArray[Float] {
    part(scene, photo, analysis, edits, 1.0, 0, 0, 900, 20)
  }

  let global = raster({ ..base, highlights: -100.0, })
  let white = raster(base)
  for locals in [[darken], [lift], [darken, lift], [darken, lift, darken]] {
    let pixels = raster({ ..base, locals, })
    for y in 0..<20 {
      for x in 1..<900 {
        let i = (y * 900 + x) * 3
        assert_true(pixels[i] >= pixels[i - 3] - 1.0e-5F)
      }
    }
    for x in 0..<900 {
      if locals.length() == 1 && locals[0].highlights < 0.0 {
        let i = (5 * 900 + x) * 3
        assert_eq(pixels[i], global[i])
      }
      let i = (19 * 900 + x) * 3
      assert_eq(pixels[i], white[i])
    }
  }
}

///|
test "grays stay gray and color edits leave them alone" {
  let scene = Scene::new(
    64,
    4,
    FixedArray::makei(64 * 4 * 3, i => Float::from_int(i / 3 % 64 + 1) / 64.0F),
  )
  let photo = Photo::new(64, 4)
  let analysis = Analysis::new(scene, photo)
  let plain = part(scene, photo, analysis, Edits::new(), 1.0, 0, 0, 64, 4)
  let edits = edits_for(
    (
      #|{"vibrance": 80, "saturation": 60, "mixer": [
      #| {"hue": 90, "saturation": 80, "luminance": 90}, {"luminance": 50},
      #| {"luminance": -50}, {"luminance": 70}, {"hue": -90}, {}, {}, {}]}
    ),
  )
  let out = part(scene, photo, analysis, edits, 1.0, 0, 0, 64, 4)
  assert_true(difference(out, plain) < 1.0e-3F)
  let toned = part(
    scene,
    photo,
    analysis,
    edits_for(
      "{\"contrast\": 60, \"clarity\": 50, \"blacks\": -40, \"dehaze\": 40}",
    ),
    1.0,
    0,
    0,
    64,
    4,
  )
  for p in 0..<256 {
    let i = p * 3
    assert_true((toned[i] - toned[i + 1]).abs() < 1.0e-4F)
    assert_true((toned[i] - toned[i + 2]).abs() < 1.0e-4F)
  }
}

///|
test "saturation and vibrance skip unused mixer and grading tables" {
  let plan = { ..Edits::new(), saturation: 15.0, vibrance: 20.0, }
    .color_plan()
    .unwrap()
  assert_eq(plan.hues.length(), 0)
  assert_eq(plan.grading.length(), 0)
  let row : FixedArray[Float] = [0.4, 0.2, 0.15]
  plan.apply(row, 1, [1.0], false)
  assert_true(row[0] - row[2] > 0.25F)
}

///|
test "the mixer changes only the chosen color" {
  // Display-linear patches: red, orange, green and blue.
  let patches : FixedArray[Float] = [
    0.6, 0.1, 0.08, 0.7, 0.3, 0.05, 0.1, 0.4, 0.12, 0.05, 0.12, 0.5,
  ]
  let plan = edits_for(
      (
        #|{"mixer": [{}, {}, {}, {}, {}, {"saturation": -100, "luminance": -60}, {}, {}]}
      ),
    )
    .color_plan()
    .unwrap()
  let row = patches.copy()
  plan.apply(row, 4, [1.0, 1.0, 1.0, 1.0], false)
  for i in 0..<9 {
    assert_true((row[i] - patches[i]).abs() < 2.0e-3F)
  }
  // The blue patch lost most of its color and got darker.
  assert_true(row[11] - row[9] < 0.1F)
  assert_true(luminance(row, 9) < luminance(patches, 9))
  let mono = { ..Edits::new(), monochrome: true, }.color_plan().unwrap()
  mono.apply(row, 4, [1.0, 1.0, 1.0, 1.0], false)
  for p in 0..<4 {
    assert_true((row[p * 3] - row[p * 3 + 1]).abs() < 1.0e-3F)
    assert_true((row[p * 3] - row[p * 3 + 2]).abs() < 1.0e-3F)
  }
}

///|
test "splines pass through their points and never overshoot" {
  let points = [
    { x: 0.0, y: 0.0, },
    { x: 0.2, y: 0.05, },
    { x: 0.25, y: 0.6, },
    { x: 0.7, y: 0.62, },
    { x: 1.0, y: 1.0, },
  ]
  let spline = Spline::new(points)
  for p in points {
    assert_true((spline.at(p.x) - p.y).abs() < 1.0e-12)
  }
  let mut last = -1.0
  for i in 0..<=1000 {
    let v = spline.at(i.to_double() / 1000.0)
    assert_true(v >= last && v <= 1.0)
    last = v
  }
  assert_eq(Spline::new([]).at(0.3), 0.3)
}

///|
test "masks cover the described areas" {
  let edits = edits_for(
    (
      #|{"locals": [
      #| {"shape": {"kind": "linear", "from": [0.25, 0], "to": [0.75, 0]}, "exposure": 1},
      #| {"shape": {"kind": "radial", "center": [0.5, 0.5], "width": 0.25, "height": 0.5, "feather": 0}, "exposure": 1},
      #| {"shape": {"kind": "radial", "center": [0.5, 0.5], "width": 0.25, "height": 0.5, "feather": 0}, "invert": true, "exposure": 1},
      #| {"shape": {"kind": "brush", "strokes": [
      #|   {"points": [[0.1, 0.5], [0.9, 0.5]], "radius": 0.05, "softness": 0},
      #|   {"points": [[0.5, 0.5]], "radius": 0.05, "softness": 0, "erase": true}]}, "exposure": 1},
      #| {"shape": {"kind": "stored", "name": "missing"}, "exposure": 1},
      #| {"shape": {"kind": "stored", "name": "sky"}, "exposure": 1}]}
    ),
  )
  let sky = Bitmap::new(2, 1, [0.0, 1.0])
  let plans = edits.mask_plans(Photo::new(200, 100, masks={ "sky": sky }))
  assert_eq(plans.length(), 5)
  let row = FixedArray::make(200, 0.0F)
  fn at(plan : Int32, x : Int32) -> Float {
    plans[plan].weights(row, 200, 0.5, 50.0, 1.0, 0.0)
    row[x]
  }

  assert_eq(at(0, 20), 1.0F)
  assert_true((at(0, 100) - 0.5F).abs() < 0.02F)
  assert_eq(at(0, 180), 0.0F)
  assert_eq(at(1, 100), 1.0F)
  assert_eq(at(1, 20), 0.0F)
  assert_eq(at(2, 100), 0.0F)
  assert_eq(at(2, 20), 1.0F)
  assert_eq(at(3, 40), 1.0F)
  assert_eq(at(3, 100), 0.0F)
  assert_eq(at(3, 5), 0.0F)
  assert_eq(at(4, 0), 0.0F)
  assert_eq(at(4, 199), 1.0F)
}

///|
test "asking for a suggestion keeps the last render's mask coordinates" {
  let scene = landscape(24, 16)
  let photo = Photo::new(24, 16)
  let r = Renderer::new(photo, Analysis::new(scene, photo), scene, 24, 16)
  let gradient = Local::new(Linear({ x: 0.25, y: 0.5, }, { x: 0.75, y: 0.5, }))
  let edits = { ..Edits::new(), sharpen: 40.0, locals: [gradient], }
  let first = r.render(edits)
  let plain = first.bytes()
  r.show_mask(edits, 0)
  let marked = first.bytes()
  assert_true(marked != plain)
  let second = r.render(edits)
  let _ = r.suggest(edits)
  r.show_mask(edits, 0)
  assert_true(second.bytes() == marked)
}

///|
test "local saturation leaves missing masks and unselected pixels untouched" {
  let scene = landscape(60, 40)
  let photo = Photo::new(60, 40)
  let r = Renderer::new(photo, Analysis::new(scene, photo), scene, 60, 40)
  let plain = r.render(Edits::new()).bytes(bits=16)
  let absent = { ..Local::new(Stored("sky")), saturation: 50.0, }
  let edits = { ..Edits::new(), locals: [absent], }
  assert_true(r.render(edits).bytes(bits=16) == plain)
  let left = Linear({ x: 0.25, y: 0.5, }, { x: 0.5, y: 0.5, })
  let changed = r
    .render({ ..edits, locals: [{ ..absent, shape: left, }], })
    .bytes(bits=16)
  assert_true(changed != plain)
  for y in 0..<40 {
    for i in ((y * 60 + 30) * 6)..<((y + 1) * 60 * 6) {
      assert_eq(changed[i], plain[i])
    }
  }
}

///|
test "sharpening keeps flat areas, grain averages out" {
  let scene = Scene::new(
    128,
    64,
    FixedArray::makei(128 * 64 * 3, i => {
      if i / 3 % 128 < 64 {
        0.1F
      } else {
        0.3F
      }
    }),
  )
  let photo = Photo::new(128, 64)
  let analysis = Analysis::new(scene, photo)
  let plain = part(scene, photo, analysis, Edits::new(), 1.0, 0, 0, 128, 64)
  let sharp = part(
    scene,
    photo,
    analysis,
    edits_for("{\"sharpen\": 100, \"sharpen_radius\": 1.5}"),
    1.0,
    0,
    0,
    128,
    64,
  )
  let row = 30 * 128
  assert_true((sharp[(row + 20) * 3] - plain[(row + 20) * 3]).abs() < 1.0e-5F)
  assert_true(sharp[(row + 63) * 3] < plain[(row + 63) * 3] - 0.01F)
  assert_true(sharp[(row + 64) * 3] > plain[(row + 64) * 3] + 0.01F)
  let grainy = part(
    scene,
    photo,
    analysis,
    edits_for("{\"grain\": 100}"),
    1.0,
    0,
    0,
    128,
    64,
  )
  let mean = grainy.fold(init=0.0, (s, v) => s + v.to_double()) -
    plain.fold(init=0.0, (s, v) => s + v.to_double())
  assert_true((mean / 24576.0).abs() < 2.0e-3)
  assert_true(difference(grainy, plain) > 0.05F)
}

///|
test "automatic adjustment opens a dark picture and keeps a good one" {
  let dark = Scene::new(
    300,
    200,
    landscape(300, 200).levels[0].data.map(v => v * 0.1F),
  )
  let photo = Photo::new(300, 200)
  let analysis = Analysis::new(dark, photo)
  let edits = Renderer::new(photo, analysis, dark, 300, 200).suggest(
    Edits::new(),
  )
  assert_true(edits.exposure > 0.8)
  let normal = Scene::new(300, 200, FixedArray::make(180000, 0.15F))
  let analysis = Analysis::new(normal, photo)
  let edits = Renderer::new(photo, analysis, normal, 300, 200).suggest(
    Edits::new(),
  )
  assert_true(edits.exposure.abs() < 0.2)
  assert_eq(edits.highlights.abs(), 0.0)
  assert_eq(edits.shadows, 0.0)
}

///|
test "a stroke painted step by step equals the finished one" {
  fn stroke(count : Int32, erase : Bool) -> Stroke {
    {
      points: Array::makei(count, i => {
        x: 0.1 + 0.02 * i.to_double(),
        y: 0.5 + 0.01 * (i % 7).to_double(),
      }),
      radius: 0.08,
      softness: 0.6,
      erase,
    }
  }

  let painter = Painter::new()
  let first = stroke(30, false)
  let mut map = painter.paint([], 300, 200)
  for count in 1..<=20 {
    map = painter.paint([first, stroke(count, true)], 300, 200)
  }
  let whole = Bitmap::paint([first, stroke(20, true)], 300, 200)
  assert_eq(map.data, whole.data)
  // Undo.
  assert_eq(
    painter.paint([first], 300, 200).data,
    Bitmap::paint([first], 300, 200).data,
  )
}

///|
test "a small local mask leaves the rest of the global tone adjustment alone" {
  let scene = landscape(160, 100)
  let photo = Photo::new(160, 100)
  let analysis = Analysis::new(scene, photo)
  let renderer = Renderer::new(photo, analysis, scene, 160, 100)
  let local_edit = edits_for(
    (
      #|{"locals":[{"shape":{"kind":"radial","center":[0.75,0.7],"width":0.12,"height":0.2},"exposure":0.9}]}
    ),
  )
  for
    edits in [
      { ..Edits::new(), clarity: -85.0, },
      { ..Edits::new(), highlights: -100.0, shadows: 100.0, whites: -100.0, },
    ] {
    let plain = renderer.render(edits).bytes()
    let applied = renderer
      .render({ ..edits, locals: local_edit.locals, })
      .bytes()
    assert_not_eq(plain, applied)
    let mut delta = 0
    for y in 0..<100 {
      for x in 0..<80 {
        for c in 0..<3 {
          let i = (y * 160 + x) * 3 + c
          delta = delta.max((plain[i].to_int() - applied[i].to_int()).abs())
        }
      }
    }
    assert_eq(delta, 0)
  }
}

///|
test "in-place brush points change both the current and earlier strokes" {
  let painter = Painter::new()
  let first : Stroke = {
    points: [{ x: 0.1, y: 0.2, }],
    radius: 0.08,
    softness: 0.6,
    erase: false,
  }
  let strokes = [first]
  let _ = painter.paint(strokes, 80, 60)
  first.points.push({ x: 0.8, y: 0.2, })
  assert_true(
    painter.paint(strokes, 80, 60).data == Bitmap::paint(strokes, 80, 60).data,
  )
  strokes.push({ ..first, points: [{ x: 0.8, y: 0.9, }], })
  let _ = painter.paint(strokes, 80, 60)
  first.points[1] = { x: 0.4, y: 0.5, }
  assert_true(
    painter.paint(strokes, 80, 60).data == Bitmap::paint(strokes, 80, 60).data,
  )
}

///|
test "a spline keeps the points used to compute its slopes" {
  let points : Array[Point] = [{ x: 0.0, y: 0.0, }, { x: 1.0, y: 1.0, }]
  let spline = Spline::new(points)
  points[1] = { x: 1.0, y: 0.0, }
  assert_eq(spline.at(0.5), 0.5)
}

///|
test "histogram separates green codes from rounded sRGB luma" {
  let raster = Raster::{ width: 1, height: 1, margin: 0, data: [0, 0.8, 0], }
  let bins = raster.histogram()
  assert_eq(bins[256 + 204], 1)
  assert_eq(bins[768 + 146], 1)
}

///|
test "clipping begins where the brightest channel rounds to 255" {
  let raster = Raster::{
    width: 2,
    height: 1,
    margin: 0,
    data: [0, 254.49F / 255.0F, 0, 0, 254.5F / 255.0F, 0],
  }
  assert_eq(raster.bytes(), b"\x00\xfe\x00\x00\xff\x00")
  raster.show_clipping()
  assert_eq(raster.bytes(), b"\x00\xfe\x00\xf2\x29\x1f")
}
