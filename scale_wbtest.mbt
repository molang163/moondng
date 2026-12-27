// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
test "reduce neutral highlights before averaging without clipping the edit source" {
  let src = decode(
    linear_fixture(extra={
      50714: (3, [0, 0, 0, 0, 0, 0]),
      50717: (3, [100, 100, 100]),
    }),
  )
  let camera = { ..color_fixture(), neutral: [0.5, 1.0, 0.5], }
  for y in 0..<2 {
    for c in 0..<3 {
      src.samples[y * 9 + 3 + c] = 100
      src.samples[y * 9 + 6 + c] = if c == 1 { 20 } else { 10 }
    }
  }
  for scale in [1.0, 0.5] {
    let raw = {
      ..src,
      meta: { ..src.meta, camera, default_scale: [scale, scale], },
    }
    for tone in [Natural, Clip, Linear] {
      let im = raw.develop(tone~, preview_edge=1)
      let preview = im.preview.unwrap()
      // The raw sums must still include the original super-white samples
      // for linear edits and the white-balance picker.
      assert_true(
        (preview.sums[0] / (scale * scale * 4.0) - 1.1).abs() < 1.0e-9,
      )
      let clip = preview.adjust(tone=Clip)
      assert_eq(clip, b"\xcb\xcb\xcb") // sRGB(0.5 * (1 + 0.2))
      let natural = preview.adjust()
      assert_eq(natural[0], natural[1])
      assert_eq(natural[1], natural[2])
      if scale == 0.5 && tone != Linear {
        assert_eq(preview.adjust(tone~), im.pixels)
      }
    }
  }
}

///|
test "linear previews switch to the same display white after dual-light interpolation" {
  let src = decode(
    linear_fixture(extra={
      50714: (3, [0, 0, 0, 0, 0, 0]),
      50717: (3, [100, 100, 100]),
    }),
  )
  let lamp = tungsten_profile()
  let camera = {
    ..color_fixture(),
    profile2: Some({ ..lamp, color: lamp.color.map(v => v * 4.0), }),
  }
  // Mix clipped highlights with shadows before and after resizing.
  for y in 0..<2 {
    for c in 0..<3 {
      src.samples[y * 9 + 3 + c] = 100
      src.samples[y * 9 + 6 + c] = 10
    }
  }
  for scale in [1.0, 0.5] {
    let raw = {
      ..src,
      meta: { ..src.meta, camera, default_scale: [scale, scale], },
    }
    let linear = raw.develop(tone=Linear, temperature=4500.0, preview_edge=1)
    let display = raw.develop(temperature=4500.0, preview_edge=1)
    let adjusted = linear.preview.unwrap().adjust(temperature=4500.0)
    assert_eq(adjusted, display.preview.unwrap().adjust(temperature=4500.0))
    if scale == 0.5 {
      assert_eq(adjusted, display.pixels)
    }
  }
}

///|
test "a linear four-plane preview clips at the projected display white before mixing" {
  let src = decode(
    container_fixture(root_omit=[50723], omit=[33421, 33422, 50829], extra={
      256: (4, [2]),
      257: (4, [2]),
      258: (3, [16, 16, 16, 16]),
      262: (3, [34892]),
      277: (3, [4]),
      278: (4, [1]),
      279: (4, [16, 16]),
      50714: (3, Array::make(8, 0)),
      50717: (3, Array::make(4, 100)),
      50719: (3, [0, 0]),
      50720: (3, [2, 2]),
    }),
  )
  // Redundant sites measure .9 and 1 for the same X. The display white
  // projects both to .95. Mix full white and 20% gray at that white.
  for y in 0..<2 {
    for c, v in [19, 20, 20, 19] {
      src.samples[y * 8 + c] = 100
      src.samples[y * 8 + 4 + c] = v.to_uint16()
    }
  }
  for scale in [1.0, 0.5] {
    let raw = {
      ..src,
      meta: {
        ..src.meta,
        camera: redundant_camera(),
        default_scale: [scale, scale],
      },
    }
    let linear = raw.develop(tone=Linear, preview_edge=1).preview.unwrap()
    let display = raw.develop(preview_edge=1).preview.unwrap()
    assert_eq(linear.adjust(tone=Clip), b"\xcb\xcb\xcb")
    assert_eq(linear.adjust(), display.adjust())
    assert_eq(linear.adjust(tone=Linear), display.adjust(tone=Linear))
  }
}

///|
test "scaled output checks RGB float byte size before reconstruction" {
  let src = decode(linear_fixture())
  let meta = {
    ..src.meta,
    default_scale: [8000.0, 8000.0],
    camera: color_fixture(),
  }
  let raw = { ..src, meta, }
  assert_eq(meta.display_size(), Some((16000, 16000)))
  let large = { ..meta, default_scale: [8000.5, 8000.0], }
  assert_eq(large.display_size(), None)
  let image = Ok(raw.develop_float(stage=Sensor)) catch { e => Err(e) }
  assert_true(image is Err(Unsupported("floating-point RGB output too large")))
  let scene = Ok(raw.scene()) catch { e => Err(e) }
  assert_true(scene is Err(Unsupported("floating-point RGB output too large")))
  // A smaller tile of the same display remains usable.
  assert_eq(raw.scene(width=2, height=1).data.length(), 6)
}

///|
test "square pixels, best-quality dimensions, preview and inverse positions agree" {
  let raw = decode(
    linear_fixture(extra={ 50718: (5, [2, 1, 1, 2]), 50780: (5, [2, 1]) }),
  )
  assert_eq(raw.meta.default_scale, [2.0, 0.5])
  assert_eq(raw.meta.display_size(), Some((1, 4)))
  assert_eq(raw.meta.display_size(best_quality=true), Some((2, 8)))
  assert_eq(raw.meta.display_size(orientation=9), None)
  for quality in [false, true] {
    let (w, h) = if quality { (8, 2) } else { (4, 1) }
    let area = Rect::{ x: 0, y: 0, width: w, height: h, }
    for o in 1..<=8 {
      let image = raw.develop(
        stage=Sensor,
        tone=Clip,
        orientation=o,
        best_quality=quality,
        preview_edge=8,
      )
      assert_eq(image.preview.unwrap().adjust(tone=Clip), image.pixels)
      assert_eq(
        raw.meta.display_size(orientation=o, best_quality=quality),
        Some((image.width, image.height)),
      )
      let layout = area.layout(o).unwrap()
      for y in 0..<h {
        for x in 0..<w {
          let i = layout.origin + x * layout.step_x + y * layout.step_y
          let src = raw.source_position(
            i % layout.width,
            i / layout.width,
            orientation=o,
            best_quality=quality,
          )
          assert_eq(src, Some((1 + 2 * x / w, if quality { y } else { 1 })))
        }
      }
      assert_eq(
        raw.source_position(
          layout.width,
          0,
          orientation=o,
          best_quality=quality,
        ),
        None,
      )
    }
  }
}

///|
test "fractional crop resamples at pixel centers before orientation" {
  let raw = decode(
    linear_fixture(extra={ 50719: (5, [1, 2, 1, 2]), 50720: (5, [2, 1, 1, 1]) }),
  )
  let image = raw.develop(stage=Sensor, orientation=1, bits=16, tone=Linear)
  assert_eq(image.width, 2)
  assert_eq(image.height, 1)
  assert_eq(raw.source_position(0, 0, orientation=1), Some((1, 1)))
  let p = LinearSource::new(raw, [1.0, 1.0, 1.0], true)
  for i in 0..<2 {
    for c in 0..<3 {
      let mut total = 0.0
      for y in 0..<2 {
        for x in i..<(i + 2) {
          total += p.channel(x, y, c)
        }
      }
      let j = 2 * (i * 3 + c)
      let code = image.pixels[j].to_int() * 256 + image.pixels[j + 1].to_int()
      assert_eq(code, (total * 65535.0 / 4.0).round().to_int())
    }
  }
}

///|
test "shrinking can require more input rows than the rolling cache" {
  let raw = decode(
    container_fixture(extra={
      50718: (5, [1, 3, 1, 3]),
      50714: (3, [0, 0]),
      50717: (3, [100]),
    }),
  )
  raw.samples.fill(0)
  for x in 0..<6 {
    raw.samples[3 * 6 + x] = 60
  }
  let image = raw.develop(stage=Sensor, tone=Linear)
  assert_eq(image.pixels, b"\x33\x33\x33")
}

///|
test "relative crop edges stay inside integral boundaries and half-pixels round up" {
  let (start, span, count) = crop_axis(5.0, 14.0, 21.0, 2.0 / 10.0, 7.0 / 10.0)
  assert_true((start - 7.8).abs() < 1.0e-14)
  assert_eq((span, count), (7.0, 11.0))
  assert_eq(
    crop_axis(5.0, 14.0, 7.0, 2.0 / 14.0, 12.0 / 14.0),
    (7.0, 10.0, 5.0),
  )
  let (left, width, n) = crop_axis(5.0, 14.0, 28.0, 1.0 / 14.0, 9.0 / 14.0)
  assert_eq((left, width, n), (6.0, 8.0, 16.0))
  let last = footprint(left, width, n.to_int(), 24, 15)
  assert_eq((last.first, last.end), (13, 14))
  // A real fractional edge, even a narrow one, still includes its last site.
  assert_eq(footprint(6.0, 8.00000001, 16, 24, 15).end, 15)
}

///|
test "half-pixel output sizes do not shrink when a narrow crop is translated" {
  for
    (width, lo, hi, den, expected) in [
      (20, 538, 563, 1000, 1),
      (50, 0, 5, 100, 3),
      (50, 52, 57, 100, 3),
      (6000, 6055, 7252, 12000, 599),
      (50, 52000000, 56999999, 100000000, 2),
    ] {
    let w = width.to_double()
    let (_, _, count) = crop_axis(
      0.0,
      w,
      w,
      lo.to_double() / den.to_double(),
      hi.to_double() / den.to_double(),
    )
    assert_eq(count, expected.to_double())
  }
}
