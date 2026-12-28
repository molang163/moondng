// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "thumbnail fits an oriented crop, keeps partial blocks and controls" {
  let src = decode(
    container_fixture(extra={
      50719: (3, [0, 0]),
      50720: (3, [5, 4]),
      50714: (3, [0, 0]),
      50717: (3, [10000]),
      52525: gain_curves(),
    }),
  )
  for i in 0..<src.samples.length() {
    src.samples[i] = (50 + i * 157 % 2000).to_uint16()
  }
  for orientation in [1, 6, 8] {
    let raw = {
      ..src,
      meta: { ..src.meta, orientation, camera: color_fixture(), },
    }
    let (w, h) = raw.scene_size()
    assert_eq(raw.thumbnail(5, bits=16).pixels, raw.develop(bits=16).pixels)
    let tile = raw.scene(step=2)
    let image = raw.thumbnail(3, temperature=5400.0, tint=4.0, exposure=1.0)
    assert_eq((image.width, image.height), ((w + 1) / 2, (h + 1) / 2))
    let color = raw.scene_color(temperature=5400.0, tint=4.0)
    for j in 0..<tile.height {
      for i in 0..<tile.width {
        let start = (j * tile.width + i) * 3
        let pixel = FixedArray::makei(3, c => tile.data[start + c])
        let x = (i * 2).to_double() + (w - i * 2).min(2).to_double() / 2.0
        let y = (j * 2).to_double() + (h - j * 2).min(2).to_double() / 2.0
        color.to_linear(pixel, 1, x, y, 0.0, 0.0)
        for c in 0..<3 {
          pixel[c] *= 2.0F
        }
        color.to_display(pixel, 1, x, y, 0.0, 0.0)
        for c in 0..<3 {
          assert_eq(
            image.pixels[start + c].to_int(),
            quantize(pixel[c].to_double(), false, 255),
          )
        }
      }
    }
    let gray = raw.thumbnail(1, bits=16, saturation=0.0)
    assert_eq(gray.pixels.length(), 6)
    assert_eq(gray.pixels[:2], gray.pixels[2:4])
    assert_eq(gray.pixels[:2], gray.pixels[4:])
    assert_true(
      (Ok(raw.thumbnail(0)) catch { e => Err(e) }) is Err(InvalidOption(_)),
    )
    assert_true(
      (Ok(raw.thumbnail(1, bits=12)) catch { e => Err(e) })
      is Err(InvalidOption(_)),
    )
    assert_true(
      (Ok(raw.thumbnail(2, exposure=17.0)) catch { e => Err(e) })
      is Err(InvalidOption(_)),
    )
    assert_true(
      (Ok(raw.thumbnail(2, saturation=2.1)) catch { e => Err(e) })
      is Err(InvalidOption(_)),
    )
  }
}

///|
test "warped Bayer drafts align all three channels on a cropped ramp" {
  let src = decode(container_fixture(extra={ 50714: (3, [0, 0]) }))
  let active : Rect = { x: 1, y: 3, width: 64, height: 48, }
  let width = 66
  let height = 52
  let samples = make_samples(width * height)
  for y in 0..<active.height {
    for x in 0..<active.width {
      samples[(y + active.y) * width + x + active.x] = (1000 + 80 * x + 240 * y).to_uint16()
    }
  }
  let warp : Warp = {
    kind: 1,
    reciprocal: false,
    streaming: true,
    center: optical_center(0.0, 0.0, active),
    curves: [1.0, 0.9, 0.8].map(k => FixedArray::from_array([k, 0.0, 0.0, 0.0])),
    low: 0.8,
    high: 1.0,
  }
  let plan = OpcodePlan::new(active.raster())
  plan.rgb.push(Deform(warp, active.raster()))
  let lens = { ..src.lens, full: plan, required: plan, }
  for orientation in 1..<=8 {
    let meta = {
      ..src.meta,
      width,
      height,
      active,
      orientation,
      camera: color_fixture(),
      default_crop_origin: [10.0, 10.0],
      default_crop_size: [37.0, 25.0],
    }
    let raw = { ..src, meta, samples, data: U16(samples), lens, }
    // Linear ramps survive area averaging, even at the single-site ends.
    // The full reconstruction applies the curves before averaging.
    let full = raw.scene(step=4)
    let draft = raw.thumbnail_scene(4)
    assert_eq((draft.width, draft.height), (full.width, full.height))
    for i, expected in full.data {
      assert_true(
        (draft.data[i] - expected).abs() < 0.000001F,
        msg="orientation \{orientation} at \{i}, \{draft.data[i]} vs \{expected}",
      )
    }
    let image = raw.thumbnail(10)
    assert_eq((image.width, image.height), (full.width, full.height))
  }
}
