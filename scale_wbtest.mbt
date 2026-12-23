// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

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
