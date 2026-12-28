///|
test "linear, sRGB and shoulder use a single final quantization" {
  assert_eq(quantize(-0.5, false, 255), 0)
  assert_eq(quantize(1.4, false, 255), 255)
  assert_eq(quantize(0.5, true, 255), 128)
  assert_eq(quantize(0.18, false, 255), 118)
  assert_eq(quantize(0.5, false, 65535), 48192)
  assert_true((srgb_transfer(0.003) - 0.03876).abs() < 1.0e-12)
  assert_true((srgb_transfer(0.5) - 0.7353569830524495).abs() < 1.0e-12)
  // A half-strength green has linear sRGB luminance 0.3576.
  let RGB(_, green, _) = natural(0.0, 0.5, 0.0)
  assert_true((green - 0.6872667910447762).abs() < 1.0e-12)
  let RGB(r, g, b) = natural(2.0, 0.25, 0.1)
  assert_true((r - 1.0).abs() < 1.0e-12 && r > g && g > b && b > 0.0)
  assert_eq(natural(1.5, 1.5, 1.5).tuple(), (1.0, 1.0, 1.0))
}

///|
test "negative exposure maps the endpoints and preserves hue in any channel order" {
  // At half gain the endpoints 1/4 and 1 become 1/8 and 1.
  // A value of 1/2 is a third of the way between them.
  for lo in 0..<3 {
    for mid in 0..<3 {
      if lo == mid {
        continue
      }
      let hi = 3 - lo - mid
      let x = [0.0, 0.0, 0.0]
      x[lo] = 0.25
      x[mid] = 0.5
      x[hi] = 1.5
      let RGB(r, g, b) = tone_channels(false, 0.5, None, x[0], x[1], x[2])
      let y = [r, g, b]
      assert_eq(y[lo], 0.125)
      assert_true((y[mid] - 5.0 / 12.0).abs() < 1.0e-15)
      assert_eq(y[hi], 1.0)
    }
  }
  let black = tone_channels(false, 0.5, None, -0.0, -0.5, 0.0)
  assert_eq(black.tuple(), (0.0, 0.0, 0.0))
  assert_eq(black.0.reinterpret_as_uint64(), 0UL)
  assert_eq(natural(-0.25, 0.0, 0.0).tuple(), (-0.5, 0.0, 0.0))
}

///|
test "linear samples get a display transfer only in the RGB8 preview" {
  // A pixel from the Canon sample. The downloaded PNG is tagged gAMA = 1.
  let image : Image = {
    width: 1,
    height: 1,
    bits: 8,
    stage: SRGB,
    tone: Linear,
    alpha: None,
    preview: None,
    pixels: b"\x1e\x20\x0b",
  }
  let png = image.png()
  assert_eq(image.preview_rgb8(), b"\x60\x63\x3b")
  assert_eq(image.png(), png)
  let deep = { ..image, bits: 16, pixels: b"\x1e\x1e\x20\x20\x0b\x0b", }
  assert_eq(deep.preview_rgb8(), image.preview_rgb8())
  for tone in [Natural, Clip] {
    let encoded = { ..image, tone, }
    assert_eq(encoded.preview_rgb8(), image.pixels)
    let edges = { ..deep, tone, pixels: b"\x00\x80\x00\x81\xff\xff", }
    assert_eq(edges.preview_rgb8(), b"\x00\x01\xff")
  }
}

///|
test "default crop uses active coordinates and orientation after reconstruction" {
  let raw = decode(
    container_fixture(extra={ 50714: (3, [0, 0]), 50717: (3, [100]) }),
  )
  // Active columns 1..5 and rows 1..4. Crop starts at (2,2) and rotates CW.
  for y in 0..<5 {
    for x in 0..<6 {
      raw.samples[y * 6 + x] = (10 * y + x).to_uint16()
    }
  }
  let mono = raw.develop(stage=Sensor, tone=Linear, bits=16)
  assert_eq(mono.width, 3)
  assert_eq(mono.height, 3)
  assert_eq(mono.pixels.length(), 54)
  for i, v in [42, 32, 22, 43, 33, 23, 44, 34, 24] {
    for c in 0..<3 {
      let j = i * 6 + c * 2
      let value = mono.pixels[j].to_int() * 256 + mono.pixels[j + 1].to_int()
      assert_eq(value, (v * 65535 + 50) / 100)
    }
  }
  // An override changes the display only, leaving the stored rotation intact.
  let ccw = raw.develop(stage=Sensor, tone=Linear, orientation=8)
  assert_eq(ccw.pixels[0].to_int(), 61) // 24% of full scale
  assert_eq(ccw.pixels[24].to_int(), 107) // 42%
  assert_eq(raw.meta.orientation, 6)
  assert_true(
    (Ok(raw.develop(stage=Sensor, orientation=9)) catch { e => Err(e) })
    is Err(InvalidOption(_)),
  )
  // A linear ramp reproduces all channels at the top-left crop site
  // because neighbors outside DefaultCrop are still available.
  let camera = raw.develop(stage=Demosaic, tone=Linear, exposure=1.0)
  assert_eq(camera.pixels[6:9].to_owned(), b"ppp")
  assert_true((Ok(raw.develop()) catch { e => Err(e) }) is Err(Unsupported(_)))
  assert_true(
    (Ok(raw.develop(bits=12)) catch { e => Err(e) }) is Err(InvalidOption(_)),
  )
  assert_true(
    (Ok(raw.develop(exposure=17.0)) catch { e => Err(e) })
    is Err(InvalidOption(_)),
  )
}

///|
test "camera neutral is gray after one white balance and one baseline exposure" {
  let sensor = decode(
    container_fixture(extra={ 50714: (3, [0, 0]), 50717: (3, [10000]) }),
  )
  let camera = { ..color_fixture(), baseline_ev: 1.0, }
  let raw = { ..sensor, meta: { ..sensor.meta, camera, }, }
  let values : Array[UInt16] = [1250, 2000, 2175]
  for y in 1..<5 {
    for x in 1..<6 {
      raw.samples[y * 6 + x] = values[raw.meta.bayer.channel(x - 1, y - 1)]
    }
  }
  for v in raw.develop(stage=Balanced, tone=Linear).pixels {
    assert_eq(v.to_int(), 55)
  }
  for v in raw.develop(tone=Linear).pixels {
    assert_eq(v.to_int(), 111)
  }
  for v in raw.develop(tone=Clip, exposure=-1.0).pixels {
    assert_eq(v.to_int(), 128)
  }
}

///|
test "fast RGB8 rounding agrees with the analytic transfer on both sides of every step" {
  for i in 0..<65536 {
    let x = i.to_double() / 65535.0
    assert_eq(
      quantize(x, false, 255),
      (255.0 * srgb_transfer(x) + 0.5).to_int(),
    )
  }
  for i in 0..<255 {
    let boundary = srgb_thresholds[i]
    for x in [boundary - 1.0e-12, boundary + 1.0e-12] {
      assert_eq(
        quantize(x, false, 255),
        (255.0 * srgb_transfer(x) + 0.5).to_int(),
      )
    }
    assert_eq(quantize(boundary, false, 255), i + 1)
  }
}

///|
test "midtone adjustment holds endpoints and zero saturation keeps linear luma" {
  let profile = color_fixture()
  let selected = decode(container_fixture()).chosen()
  let mid = OutputTransform::new(
    profile,
    { ..DevelopSettings::new(), stage: Demosaic, brightness: 0.5, },
    Linear,
    selected~,
  )
  assert_eq(mid.apply(0.5, 0.5, 0.0, 0.0, 0.0).tuple(), (0.0, 0.0, 0.0))
  assert_eq(mid.apply(0.5, 0.5, 1.0, 1.0, 1.0).tuple(), (1.0, 1.0, 1.0))
  let RGB(r, g, b) = mid.apply(0.5, 0.5, 0.5, 0.5, 0.5)
  assert_true((r - 2.0 / 3.0).abs() < 1.0e-12 && r == g && g == b)
  let gray = OutputTransform::new(
    profile,
    { ..DevelopSettings::new(), stage: Demosaic, saturation: 0.0, },
    Linear,
    selected~,
  )
  assert_eq(
    gray.apply(0.5, 0.5, 1.0, 0.0, 0.0).tuple(),
    (0.2126, 0.2126, 0.2126),
  )
}

///|
test "interactive box averages count partial blocks before all eight rotations" {
  let raw = decode(
    container_fixture(extra={ 50714: (3, [0, 0]), 50717: (3, [100]) }),
  )
  for i in 0..<30 {
    raw.samples[i] = (i / 6 * 10 + i % 6).to_uint16()
  }
  let means = [0.275, 0.29, 0.425, 0.44]
  let bounds : Rect = { x: 0, y: 0, width: 2, height: 2, }
  for orientation in 1..<=8 {
    let image = raw.develop(stage=Sensor, orientation~, preview_edge=2)
    assert_eq(image.pixels, raw.develop(stage=Sensor, orientation~).pixels)
    let p = image.preview.unwrap()
    assert_eq((p.width, p.height), (2, 2))
    let preview = p.adjust(tone=Linear, exposure=1.0)
    assert_eq(preview.length(), 12)
    for i in 0..<4 {
      let (x, y) = bounds.sensor_position(i % 2, i / 2, orientation).unwrap()
      for c in 0..<3 {
        assert_eq(
          preview[i * 3 + c].to_int(),
          quantize(means[y * 2 + x] * 2.0, false, 255),
        )
      }
    }
  }
  for edge in [-1, 2049] {
    assert_true(
      (Ok(raw.develop(stage=Sensor, preview_edge=edge)) catch { e => Err(e) })
      is Err(InvalidOption(_)),
    )
  }
}

///|
test "quick edits replace white balance once and leave the final frame intact" {
  let sensor = decode(
    container_fixture(extra={ 50714: (3, [0, 0]), 50717: (3, [10000]) }),
  )
  let raw = { ..sensor, meta: { ..sensor.meta, camera: color_fixture(), }, }
  let values : Array[UInt16] = [1250, 2000, 2175]
  for y in 1..<5 {
    for x in 1..<6 {
      raw.samples[y * 6 + x] = values[raw.meta.bayer.channel(x - 1, y - 1)]
    }
  }
  let frame = raw.develop(temperature=4500.0, preview_edge=100)
  let p = frame.preview.unwrap()
  let bytes = frame.png()
  assert_eq(p.adjust(temperature=4500.0), frame.pixels)
  assert_eq(p.adjust(), raw.develop().pixels)
  let edited = p.adjust(
    temperature=5500.0,
    tint=15.0,
    exposure=0.5,
    brightness=0.25,
    saturation=0.7,
  )
  assert_eq(
    edited,
    raw.develop(
      temperature=5500.0,
      tint=15.0,
      exposure=0.5,
      brightness=0.25,
      saturation=0.7,
    ).pixels,
  )
  assert_eq(frame.png(), bytes)
  assert_true(raw.develop().preview is None)
}

///|
test "pick a neutral patch in linear camera space without reapplying the current gains" {
  let sensor = decode(
    container_fixture(extra={ 50714: (3, [0, 0]), 50717: (3, [10000]) }),
  )
  let raw = { ..sensor, meta: { ..sensor.meta, camera: color_fixture(), }, }
  let values : Array[UInt16] = [1250, 2000, 2175]
  for y in 1..<5 {
    for x in 1..<6 {
      raw.samples[y * 6 + x] = values[raw.meta.bayer.channel(x - 1, y - 1)]
    }
  }
  let expected = color_transform(raw.meta.camera)
  for orientation in 1..<=8 {
    let edited = raw.develop(
      orientation~,
      exposure=5.0,
      saturation=0.0,
      temperature=4500.0,
      preview_edge=2,
    )
    let p = edited.preview.unwrap()
    let white = p.sample_white(edited.width - 1, edited.height - 1)
    check_rgb(white.gains, expected.gains)
    assert_true((white.temperature - expected.temperature).abs() < 1.0e-8)
    assert_true((white.tint - expected.tint).abs() < 1.0e-8)
    assert_true(
      (Ok(p.sample_white(edited.width, 0)) catch { e => Err(e) })
      is Err(InvalidOption(_)),
    )
  }
  for c in [0, 10000] {
    raw.samples.fill(c.to_uint16())
    let p = raw.develop(preview_edge=2).preview.unwrap()
    assert_true(
      (Ok(p.sample_white(0, 0)) catch { e => Err(e) }) is Err(InvalidOption(_)),
    )
  }
}

///|
test "output-referred XYZ bypasses a second scene curve in full and draft rendering" {
  assert_eq(inspect_dng(container_fixture()).colorimetric_reference, 0)
  for reference in [0, 1, 2] {
    let sensor = decode(
      container_fixture(root_extra={ 50879: (3, [reference]) }, extra={
        50714: (3, [0, 0]),
        50717: (3, [10000]),
      }),
    )
    assert_eq(sensor.meta.colorimetric_reference, reference)
    let raw = { ..sensor, meta: { ..sensor.meta, camera: color_fixture(), }, }
    for i in 0..<raw.samples.length() {
      raw.samples[i] = 2000
    }
    let frame = raw.develop(preview_edge=3)
    assert_eq(frame.pixels == raw.develop(tone=Clip).pixels, reference != 0)
    assert_eq(frame.preview.unwrap().adjust(), frame.pixels)
    assert_eq(
      frame.preview.unwrap().adjust(exposure=1.0),
      raw.develop(exposure=1.0).pixels,
    )
    assert_eq(raw.develop(stage=Sensor).tone, Natural)
  }
  for field in [(3, [3]), (4, [1]), (3, [1, 2])] {
    let raw = decode(container_fixture(root_extra={ 50879: field }))
    assert_true(
      raw.meta.compatibility.issues.any(i => i.field == "ColorimetricReference"),
    )
    assert_eq(raw.to_le_bytes(), decode(container_fixture()).to_le_bytes())
    ignore(raw.develop(stage=Sensor))
    assert_true((Ok(raw.develop()) catch { e => Err(e) }) is Err(Invalid(_)))
  }
}

///|
test "SDR whites survive unequal gains and a negative baseline without touching linear values" {
  let sensor = decode(
    container_fixture(extra={ 50714: (3, [0, 0]), 50717: (3, [10000]) }),
  )
  let camera = { ..color_fixture(), baseline_ev: -1.0, }
  let raw = { ..sensor, meta: { ..sensor.meta, camera, }, }
  raw.samples.fill(10000)
  let frame = raw.develop(tone=Clip, preview_edge=3)
  assert_eq(frame.pixels, Bytes::make(27, b'\xff'))
  assert_eq(frame.preview.unwrap().adjust(tone=Clip), frame.pixels)
  assert_true(
    raw.develop(stage=Balanced, exposure=-1.0, tone=Linear).pixels[0] > 128,
  )
  // A neutral 0.87. Values above 1/4 gradually return to white.
  let values : Array[UInt16] = [5000, 8000, 8700]
  for y in 1..<5 {
    for x in 1..<6 {
      raw.samples[y * 6 + x] = values[raw.meta.bayer.channel(x - 1, y - 1)]
    }
  }
  let bright = 0.435 + 0.5 * (0.62 / 0.75) * (0.62 / 0.75)
  for v in raw.develop(tone=Clip).pixels {
    assert_eq(v.to_int(), quantize(bright, false, 255))
  }
  for v in raw.develop(tone=Linear).pixels {
    assert_eq(v.to_int(), quantize(0.435, true, 255))
  }
  let normal = {
    ..raw,
    meta: { ..raw.meta, camera: { ..camera, baseline_ev: 0.0, }, },
  }
  for v in normal.develop(tone=Clip, exposure=-1.0).pixels {
    assert_eq(v.to_int(), quantize(0.435, false, 255))
  }
}

///|
test "an embedded tone curve is the display default and respects explicit opt-out" {
  let sensor = decode(
    container_fixture(
      root_extra={ 50940: hue_sat_field([0.0, 0.0, 0.5, 0.75, 1.0, 1.0]) },
      extra={ 50714: (3, [0, 0]), 50717: (3, [10000]) },
    ),
  )
  let raw = { ..sensor, meta: { ..sensor.meta, camera: color_fixture(), }, }
  raw.samples.fill(2000)
  let displayed = raw.develop(preview_edge=3)
  assert_eq(displayed.pixels, raw.develop(look=true).pixels)
  assert_true(displayed.pixels != raw.develop(look=false).pixels)
  let preview = displayed.preview.unwrap()
  assert_eq(preview.adjust(), displayed.pixels)
  assert_eq(preview.adjust(look=false), raw.develop(look=false).pixels)
  for stage in [Sensor, Balanced, Demosaic, SRGB] {
    assert_eq(
      raw.develop(stage~, tone=Linear).pixels,
      raw.develop(stage~, tone=Linear, look=false).pixels,
    )
  }
}

///|
test "repeated and interleaved development preserves raw samples and pixels" {
  let sensor = decode(container_fixture())
  let raw = { ..sensor, meta: { ..sensor.meta, camera: color_fixture(), }, }
  for i in 0..<raw.samples.length() {
    raw.samples[i] = (1000 + i * 1737).to_uint16()
  }
  let samples = raw.to_le_bytes()
  let original = raw.develop().pixels
  assert_eq(raw.develop().pixels, original)
  let edited = raw.develop(exposure=-1.0, algorithm=AHD).pixels
  assert_true(edited != original)
  assert_eq(raw.develop().pixels, original)
  assert_eq(raw.develop(exposure=-1.0, algorithm=AHD).pixels, edited)
  assert_eq(raw.to_le_bytes(), samples)
}

///|
test "tone curve index preserves the original spline with uniform and clustered knots" {
  for clustered in [false, true] {
    let points = []
    for i in 0..<=256 {
      let x = i.to_double() / 256.0
      points.push(if clustered { x * x * x * x } else { x })
      points.push(x * (2.0 - x))
    }
    let raw = decode(
      container_fixture(root_extra={ 50940: hue_sat_field(points) }),
    )
    let curve = raw.chosen().curve.unwrap()
    assert_true(!curve.bins.is_empty())
    let reference = { ..curve, bins: [], }
    for i in 0..<=1024 {
      let x = i.to_double() / 1024.0
      assert_eq(curve.value(x), reference.value(x))
    }
    for i in 0..<256 {
      let x = curve.x[i]
      let mid = (x + curve.x[i + 1]) / 2.0
      assert_eq(curve.value(x), reference.value(x))
      assert_eq(curve.value(mid), reference.value(mid))
    }
  }
}

///|
test "one settings record matches the keyword API across display and linear output" {
  let sensor = decode(
    container_fixture(
      root_extra={ 50940: hue_sat_field([0.0, 0.0, 0.5, 0.75, 1.0, 1.0]) },
      extra={ 50714: (3, [0, 0]), 50717: (3, [10000]) },
    ),
  )
  let raw = { ..sensor, meta: { ..sensor.meta, camera: color_fixture(), }, }
  for i in 0..<raw.samples.length() {
    raw.samples[i] = (1000 + i * 171).to_uint16()
  }
  let defaults = DevelopSettings::new()
  let display = raw.develop_with(defaults)
  assert_eq(display.pixels, raw.develop(look=true).pixels)
  assert_true(display.pixels != raw.develop(look=false).pixels)
  assert_eq(
    raw.develop_float_with(defaults).pfm(),
    raw.develop_float(look=false).pfm(),
  )
  let settings = {
    ..defaults,
    temperature: Some(4700.0),
    tint: -3.0,
    exposure: -0.75,
    saturation: 0.85,
    orientation: Some(6),
    algorithm: AHD,
    lens: false,
    look: Some(false),
  }
  let image = raw.develop_with(settings, bits=16, tone=Clip, preview_edge=3)
  let legacy = raw.develop(
    temperature=4700.0,
    tint=-3.0,
    exposure=-0.75,
    saturation=0.85,
    orientation=6,
    algorithm=AHD,
    lens=false,
    look=false,
    bits=16,
    tone=Clip,
    preview_edge=3,
  )
  assert_eq(image.ppm(), legacy.ppm())
  assert_eq(image.preview.unwrap().adjust(), legacy.preview.unwrap().adjust())
  assert_eq(
    raw.develop_float_with(settings).pfm(),
    raw
    .develop_float(
      temperature=4700.0,
      tint=-3.0,
      exposure=-0.75,
      saturation=0.85,
      orientation=6,
      algorithm=AHD,
      lens=false,
      look=false,
    )
    .pfm(),
  )
}
