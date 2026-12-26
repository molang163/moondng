// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn check_scene(
  raw : RawImage,
  algorithm~ : Demosaicer = Bilinear,
  temperature? : Double,
  tint~ : Double = 0.0,
) -> Unit raise {
  let image = raw.develop(algorithm~, temperature?, tint~)
  let scene = raw.scene(algorithm~)
  let color = raw.scene_color(temperature?, tint~)
  let (w, h) = raw.scene_size()
  assert_eq((w, h), (image.width, image.height))
  assert_eq((scene.width, scene.height), (w, h))
  let row = FixedArray::make(3 * w + 1, -10.0F)
  for y in 0..<h {
    scene.data.blit_to(row, src_offset=y * 3 * w, dst_offset=0, len=3 * w)
    color.to_linear(row, w, 0.5, y.to_double() + 0.5, 1.0, 0.0)
    color.to_display(row, w, 0.5, y.to_double() + 0.5, 1.0, 0.0)
    assert_eq(row[3 * w], -10.0F)
    for i in 0..<(w * 3) {
      let code = quantize(row[i].to_double(), false, 255)
      assert_true((code - image.pixels[y * 3 * w + i].to_int()).abs() <= 1)
    }
  }
  // Join non-square windows including the last partial strip.
  for y = 0; y < h; y = y + 2 {
    for x = 0; x < w; x = x + 3 {
      let tile = raw.scene(
        x~,
        y~,
        width=(w - x).min(3),
        height=(h - y).min(2),
        algorithm~,
      )
      assert_eq((tile.x, tile.y, tile.step), (x, y, 1))
      for j in 0..<tile.height {
        for i in 0..<(3 * tile.width) {
          assert_eq(
            tile.data[3 * j * tile.width + i],
            scene.data[3 * ((y + j) * w + x) + i],
          )
        }
      }
    }
  }
}

///|
test "scene rows and windows match development across rotations, gain maps and fractional crops" {
  let src = decode(
    container_fixture(extra={
      52525: gain_curves(),
      50714: (3, [0, 0]),
      50717: (3, [10000]),
    }),
  )
  for i in 0..<src.samples.length() {
    src.samples[i] = (50 + i * 157 % 2000).to_uint16()
  }
  for orientation in 1..<=8 {
    let meta = {
      ..src.meta,
      orientation,
      camera: color_fixture(),
      default_crop_origin: [0.0, 0.0],
      default_crop_size: [5.0, 4.0],
    }
    check_scene({ ..src, meta, })
    check_scene({
      ..src,
      meta: {
        ..meta,
        default_crop_origin: [0.3, 0.6],
        default_crop_size: [4.5, 3.1],
        default_scale: [1.6, 1.5],
      },
    })
  }
}

///|
test "scene color applies negative baseline once and maps fractional view steps in sensor space" {
  let src = decode(
    container_fixture(extra={
      52525: gain_curves(),
      50714: (3, [0, 0]),
      50717: (3, [10000]),
    }),
  )
  let camera = { ..color_fixture(), baseline_ev: -1.0, }
  let raw = { ..src, meta: { ..src.meta, camera, }, }
  raw.samples.fill(1800)
  check_scene(raw)
  check_scene(raw, temperature=4200.0, tint=8.0)
  let color = raw.scene_color()
  assert_false(color.plain())
  let v = FixedArray::make(9, 0.1F)
  color.to_linear(v, 3, 1.25, 2.5, 0.5, -0.75)
  for i in 0..<3 {
    let pixel = FixedArray::make(3, 0.1F)
    color.to_linear(
      pixel,
      1,
      1.25 + 0.5 * i.to_double(),
      2.5 - 0.75 * i.to_double(),
      0.0,
      0.0,
    )
    for c in 0..<3 {
      assert_eq(v[i * 3 + c], pixel[c])
    }
  }
  assert_true(v[0] != v[6])
}

///|
test "LinearRaw scene covers partial blocks and rejects invalid requests before allocation" {
  let src = decode(linear_fixture())
  let raw = { ..src, meta: { ..src.meta, camera: color_fixture(), }, }
  check_scene(raw)
  let tile = raw.scene(x=1, step=0x7fffffff)
  assert_eq((tile.width, tile.height), (1, 1))
  let all = raw.scene(x=1)
  for c in 0..<3 {
    assert_eq(tile.data[c], (all.data[c] + all.data[3 + c]) / 2.0F)
  }
  for n in [-1, 0, 0x7fffffff] {
    assert_true(
      (Ok(raw.scene(width=n)) catch { e => Err(e) }) is Err(InvalidOption(_)),
    )
    assert_true(
      (Ok(raw.scene(height=n)) catch { e => Err(e) }) is Err(InvalidOption(_)),
    )
  }
  assert_true(
    (Ok(raw.scene(x=-1)) catch { e => Err(e) }) is Err(InvalidOption(_)),
  )
  assert_true(
    (Ok(raw.scene(y=2)) catch { e => Err(e) }) is Err(InvalidOption(_)),
  )
  assert_true(
    (Ok(raw.scene(step=0)) catch { e => Err(e) }) is Err(InvalidOption(_)),
  )
  assert_true(
    (Ok(raw.scene_color(profile=9)) catch { e => Err(e) })
    is Err(InvalidOption(_)),
  )
}

///|
test "interior tiles keep Bayer phase and the complete AHD neighborhood" {
  let src = decode(container_fixture())
  let active : Rect = { x: 0, y: 0, width: 33, height: 29, }
  let meta = {
    ..src.meta,
    width: active.width,
    height: active.height,
    active,
    camera: color_fixture(),
    default_crop_origin: [0.25, 0.75],
    default_crop_size: [31.25, 27.25],
    default_scale: [1.125, 0.875],
  }
  let samples = make_samples(meta.width * meta.height)
  for i in 0..<samples.length() {
    samples[i] = (i * (i + 135) % 21007).to_uint16()
  }
  let plan = OpcodePlan::new(active)
  let lens = { ..src.lens, full: plan, required: plan, }
  let raw = { ..src, meta, samples, data: U16(samples), lens, }
  for algorithm in [Demosaicer::Bilinear, Malvar, AHD] {
    check_scene(raw, algorithm~)
  }
}
