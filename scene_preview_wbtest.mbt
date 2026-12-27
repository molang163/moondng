// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn preview_fixture() -> RawImage raise {
  let src = decode(
    container_fixture(extra={
      50714: (3, [0, 0]),
      50717: (3, [16383]),
      51009: (7, one_opcode(9, gain_grid())),
    }),
  )
  let active : Rect = { x: 0, y: 0, width: 137, height: 131, }
  let meta = {
    ..src.meta,
    orientation: 1,
    width: active.width,
    height: active.height,
    active,
    camera: color_fixture(),
    default_crop_origin: [1.0, 2.0],
    default_crop_size: [134.0, 128.0],
  }
  let samples = make_samples(meta.width * meta.height)
  for i in 0..<samples.length() {
    samples[i] = (i * 37 % 6001).to_uint16()
  }
  guard src.lens.full.linear is [Multiply(map)] else {
    fail("missing test gain map")
  }
  let map = { ..map, area: { ..map.area, right: 135, bottom: 129, }, }
  let plan = { ..OpcodePlan::new(active), linear: [Multiply(map)], }
  let lens = { ..src.lens, full: plan, required: plan, }
  { ..src, meta, samples, data: U16(samples), lens, }
}

///|
test "preview bands preserve the gain grid across reversed rows and partial blocks" {
  let src = preview_fixture()
  let input = LinearSource::new(src, unity_rgb, true)
  let out = src.scene_color().out
  for orientation in 1..<=8 {
    let raw = { ..src, meta: { ..src.meta, orientation, }, }
    let bounds = raw.meta.render_geometry(false).unwrap().bounds
    let (w, h) = raw.scene_size()
    for step in [2, 3, 7, 65] {
      let tile = raw.scene(x=1, y=1, step~)
      for j in 0..<tile.height {
        for i in 0..<tile.width {
          let sum = FixedArray::make(3, 0.0)
          let n = FixedArray::make(3, 0)
          let x0 = 1 + i * step
          let y0 = 1 + j * step
          for y in y0..<(y0 + step).min(h) {
            for x in x0..<(x0 + step).min(w) {
              let (a, b) = bounds.sensor_position(x, y, orientation).unwrap()
              let c = src.meta.bayer.channel(a + 1, b + 2)
              sum[c] += input.channel(a + 1, b + 2, 0)
              n[c] += 1
            }
          }
          for c in 0..<3 {
            if n[c] > 0 {
              let expected = (sum[c] / n[c].to_double() * out.gains[c]).min(1.0)
              let got = tile.data[(j * tile.width + i) * 3 + c].to_double()
              assert_true((got - expected).abs() < 0.000001)
            }
          }
        }
      }
    }
  }
}

///|
fn preview_warp(raw : RawImage, curves : Array[Double]) -> RawImage {
  let op = Warp::{
    kind: 1,
    reciprocal: false,
    streaming: true,
    center: { cx: 56.0, cy: 61.5, scale: 1.0 / 11500.0, },
    curves: curves.map(k => FixedArray::from_array([k, 0.0, 0.0, 0.0, 0.0, 0.0])),
    low: curves[0],
    high: curves[curves.length() - 1],
  }
  let plan = { ..raw.lens.full, rgb: [Deform(op, raw.meta.active)], }
  { ..raw, lens: { ..raw.lens, full: plan, }, }
}

///|
test "warped previews keep global lens coordinates through tile splits and rotations" {
  let src = preview_fixture()
  // Final sensor bin is shortened to one pixel. The centers are
  // 1.5, 5.5 and 8.0, with constant extrapolation at both boundaries.
  for
    (x, u) in [
      (-1.0, 0.0),
      (1.5, 0.0),
      (3.5, 0.5),
      (5.5, 1.0),
      (6.75, 1.5),
      (8.0, 2.0),
      (10.0, 2.0),
    ] {
    assert_eq(bin_position(x, 4, 9), u)
  }
  for orientation in 1..<=8 {
    let raw = { ..src, meta: { ..src.meta, orientation, }, }
    let identity = preview_warp(raw, [1.0, 1.0, 1.0])
    assert_eq(identity.scene(step=3).data, raw.scene(step=3).data)
    for curves in [[0.93], [0.93, 1.0, 1.08]] {
      let image = preview_warp(raw, curves)
      let (w, h) = image.scene_size()
      for step in [2, 5] {
        let all = image.scene(step~, algorithm=AHD)
        for (x, y) in [(0, 0), (4, 6), (all.width - 2, all.height - 3)] {
          let part = image.scene(
            x=x * step,
            y=y * step,
            width=(w - x * step).min(step * 8),
            height=(h - y * step).min(step * 11),
            step~,
          )
          for j in 0..<part.height {
            for i in 0..<(part.width * 3) {
              let v = part.data[j * part.width * 3 + i]
              assert_true(v.is_finite() && v >= 0.0F && v <= 1.0F)
              assert_eq(v, all.data[((y + j) * all.width + x) * 3 + i])
            }
          }
        }
        assert_not_eq(all.data, raw.scene(step~).data)
      }
    }
  }
}

///|
test "separable preview matches the per-plane filter at reversed and short edges" {
  let src = preview_fixture()
  // Different scales force a full cubic lookup per channel. Compare
  // each plane to the same scale shared by all three colors.
  let scales = [0.998, 1.07, 0.43]
  for orientation in 1..<=8 {
    let raw = { ..src, meta: { ..src.meta, orientation, }, }
    for step in [2, 5, 61, 129] {
      let reference = preview_warp(raw, scales).scene(x=3, y=1, step~)
      for c, k in scales {
        let tile = preview_warp(raw, [k]).scene(x=3, y=1, step~)
        for i in 0..<(reference.width * reference.height) {
          assert_eq(tile.data[3 * i + c], reference.data[3 * i + c])
        }
      }
    }
  }
}

///|
test "warp clipping follows interpolation and precedes RawToPreviewGain" {
  let src = preview_fixture()
  let base = preview_warp(src, [0.998])
  guard base.lens.full.rgb is [Deform(w, bounds)] else {
    fail("missing test warp")
  }
  for i in 0..<src.samples.length() {
    src.samples[i] = if i % 9 == 0 { 100 } else { 16383 }
  }
  let identity = Vignette::{ center: w.center, k: [0.0, 0.0, 0.0, 0.0, 0.0], }
  for
    curve in [
      [0.998, 0.0, 0.0, 0.0, 0.0, 0.0],
      [0.97, 0.07, -0.01, 0.0, 0.0, 0.0],
    ] {
    let warp = Deform({ ..w, curves: [FixedArray::from_array(curve)], }, bounds)
    let plan = { ..src.lens.full, rgb: [warp], }
    let direct = { ..src, lens: { ..src.lens, full: plan, }, }
    let after = { ..plan, rgb: [warp, Radial(identity)], }
    let slow = { ..src, lens: { ..src.lens, full: after, }, }
    let tile = direct.scene(step=3)
    assert_eq(tile.data, slow.scene(step=3).data)
    let twice = {
      ..direct,
      profiles: direct.profiles.map(p => { ..p, preview_gain: 2.0, }),
    }
    let half = twice.scene(step=3)
    let mut clipped = false
    for i, v in half.data {
      if v > 0.5F {
        clipped = true
      }
      assert_eq(tile.data[i], (2.0F * v).min(1.0F))
    }
    assert_true(clipped)
  }
}

///|
test "shared curved previews agree with the general filter inside partial sensor grids" {
  let src = preview_fixture()
  let base = preview_warp(src, [1.0])
  guard base.lens.full.rgb is [Deform(w, bounds)] else {
    fail("missing test warp")
  }
  let curve = FixedArray::from_array([0.94, 0.14, -0.03, 0.01, 0.0, 0.0])
  let warp = Deform({ ..w, curves: [curve], }, bounds)
  let plan = { ..src.lens.full, rgb: [warp], }
  // A final neutral vignette keeps the full opcode pipeline active.
  let identity = Vignette::{ center: w.center, k: [0.0, 0.0, 0.0, 0.0, 0.0], }
  let full = { ..plan, rgb: [warp, Radial(identity)], }
  for orientation in 1..<=8 {
    let meta = { ..src.meta, orientation, }
    let fast = { ..src, meta, lens: { ..src.lens, full: plan, }, }
    let reference = { ..src, meta, lens: { ..src.lens, full, }, }
    for step in [2, 3, 5] {
      let tile = fast.scene(x=17, y=19, step~)
      assert_eq(tile.data, reference.scene(x=17, y=19, step~).data)
    }
  }
}

///|
test "each lens curve maps its own color at the center of the reduced block" {
  let src = preview_fixture()
  let curves = [0.88, 1.0, 1.07]
  let image = preview_warp(src, curves)
  let plan = { ..image.lens.full, linear: [], }
  let raw = { ..image, lens: { ..image.lens, full: plan, }, }
  for i in 0..<raw.samples.length() {
    let col = i % raw.meta.width / 2
    let row = i / raw.meta.width / 2
    raw.samples[i] = (col * 20 + row * 34).to_uint16()
  }
  // An affine ramp is reproduced exactly by cubic interpolation in
  // the interior. Each 2x2 cell stores a single value on all four sites.
  let view = raw.scene(x=22, y=26, width=28, height=24, step=2)
  let gains = raw.scene_color().out.gains
  for y in 0..<view.height {
    for x in 0..<view.width {
      let u = 23.5 + 2.0 * x.to_double()
      let v = 28.5 + 2.0 * y.to_double()
      for c, k in curves {
        let i = (56.0 + (u - 56.0) * k - 0.5) / 2.0
        let j = (61.5 + (v - 61.5) * k - 0.5) / 2.0
        let target = (i * 20.0 + j * 34.0) / 16383.0 * gains[c]
        let actual = view.data[(y * view.width + x) * 3 + c].to_double()
        assert_true((target - actual).abs() < 0.0000001)
      }
    }
  }
}

///|
test "preview repairs read same-phase neighbors across bands and the crop rim" {
  let src = preview_fixture()
  let active = Rect::{ x: 1, y: 1, width: 135, height: 129, }
  let m = { ..src.meta, active, default_crop_size: [132.0, 126.0], }
  let plan = { ..src.lens.full, sensor: active, }
  let clean = {
    ..src,
    meta: m,
    lens: { ..src.lens, full: plan, required: plan, },
  }
  // Constant within each phase, different across phases. A repair must
  // restore the clean value exactly, before applying the varying gain.
  let samples = make_samples(src.samples.length())
  for i in 0..<samples.length() {
    let code = (1000 + 500 * (i % m.width % 2) + 1200 * (i / m.width % 2)).to_uint16()
    clean.samples[i] = code
    samples[i] = code
  }
  let sites : Map[Int32, Unit] = Map([])
  for
    pos in [
      (3, 4),
      (67, 67),
      (67, 69),
      (68, 68),
      (132, 128),
      (133, 128),
      (134, 128),
      (133, 129),
    ] {
    let (x, y) = pos
    let i = y * m.width + x
    sites[i] = ()
    samples[i] = 65535
  }
  for marker in [Some(65535U), None] {
    let bad = BadPixels::{
      marker,
      sites,
      point_count: sites.length(),
      rect_count: 0,
      required: true,
    }
    let fix = { ..plan, stored: [Repair(bad, plan.raw)], }
    let raw = {
      ..clean,
      samples,
      data: U16(samples),
      lens: { ..clean.lens, full: fix, required: fix, },
    }
    for orientation in [1, 6] {
      let meta = { ..m, orientation, }
      for step in [2, 5, 65] {
        let image = { ..raw, meta, }
        let reference = { ..clean, meta, }
        let expected = reference.scene(x=1, y=1, step~)
        let tile = image.scene(x=1, y=1, step~)
        assert_eq(tile.data, expected.data)
      }
    }
  }
}

///|
test "shading uses the input and output block centers on opposite sides of a warp" {
  let src = preview_fixture()
  let base = preview_warp(src, [0.5])
  guard base.lens.full.rgb is [Deform(w, bounds)] else {
    fail("missing test warp")
  }
  let warp = { ..w, center: { ..w.center, cx: 0.5, cy: 0.5, }, }
  let v = Vignette::{
    center: { cx: 0.0, cy: 0.0, scale: 1.0 / 40000.0, },
    k: [1.0, 0.0, 0.0, 0.0, 0.0],
  }
  for i in 0..<src.samples.length() {
    src.samples[i] = 1100
  }
  let gains = src.scene_color().out.gains
  for mode in 0..<3 {
    let ops = match mode {
      0 => [Radial(v)]
      1 => [Radial(v), Deform(warp, bounds), Radial(v)]
      _ =>
        [
          Radial(v),
          Deform(
            {
              ..warp,
              low: 1.0,
              high: 1.0,
              curves: [[1.0, 0.0, 0.0, 0.0, 0.0, 0.0]],
            },
            bounds,
          ),
        ]
    }
    let plan = { ..src.lens.full, linear: [], rgb: ops, }
    let raw = { ..src, lens: { ..src.lens, full: plan, }, }
    // Including the crop offset, (44.5, 40.5) maps to (22.5, 20.5),
    // exactly the center of another complete sensor cell.
    let tile = raw.scene(x=43, y=38, width=2, height=2, step=2)
    let pre = if mode == 1 {
      1.0 + (23.0 * 23.0 + 21.0 * 21.0) / 40000.0
    } else {
      1.0
    }
    let post = 1.0 + (45.0 * 45.0 + 41.0 * 41.0) / 40000.0
    for c in 0..<3 {
      let target = 1100.0 / 16383.0 * gains[c] * pre * post
      assert_true((tile.data[c].to_double() - target).abs() < 0.0000001)
    }
  }
}

///|
test "large linear previews agree with unbinned camera samples and small windows" {
  let src = decode(
    linear_fixture(extra={ 50713: (3, [1, 1]), 50714: (3, [1, 2, 3]) }),
  )
  let active = Rect::{ x: 2, y: 1, width: 271, height: 257, }
  let m = {
    ..src.meta,
    width: 275,
    height: 260,
    active,
    camera: color_fixture(),
    default_crop_origin: [1.0, 2.0],
    default_crop_size: [267.0, 255.0],
  }
  let samples = make_samples(m.width * m.height * 3)
  for i in 0..<samples.length() {
    samples[i] = (if i % 71 == 0 { 65535 } else { (i * 17 + i / 97) % 431 }).to_uint16()
  }
  let plan = OpcodePlan::new(active)
  let lens = { ..src.lens, full: plan, required: plan, }
  for orientation in 1..<=8 {
    let raw = {
      ..src,
      meta: { ..m, orientation, },
      samples,
      data: U16(samples),
      lens,
    }
    let step = if orientation % 2 == 0 { 7 } else { 4 }
    check_linear_blocks(raw, step)
    // Fractional crops go through the full reconstruction path.
    let meta = { ..raw.meta, default_crop_origin: [1.5, 1.75], }
    check_linear_blocks({ ..raw, meta, }, 31)
  }
}

///|
// Compare with the mean of the Float samples that scene(step=1) returns.
// A smaller, aligned rectangle keeps the same partial last column and row.
fn check_linear_blocks(raw : RawImage, step : Int32) -> Unit raise {
  let full = raw.scene()
  let reduced = raw.scene(step~)
  let part = raw.scene(x=step * 4, y=step * 6, step~)
  for j in 0..<reduced.height {
    for i in 0..<reduced.width {
      let x0 = i * step
      let y0 = j * step
      let x1 = (x0 + step).min(full.width)
      let y1 = (y0 + step).min(full.height)
      for c in 0..<3 {
        let mut total = 0.0
        for y in y0..<y1 {
          for x in x0..<x1 {
            total += full.data[(y * full.width + x) * 3 + c].to_double()
          }
        }
        let expected = Float::from_double(
          total / ((x1 - x0) * (y1 - y0)).to_double(),
        )
        assert_eq(reduced.data[(j * reduced.width + i) * 3 + c], expected)
        if i >= 4 && j >= 6 {
          assert_eq(part.data[((j - 6) * part.width + i - 4) * 3 + c], expected)
        }
      }
    }
  }
}
