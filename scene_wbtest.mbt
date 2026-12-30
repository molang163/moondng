// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn check_scene(
  raw : RawImage,
  algorithm~ : Demosaicer = Bilinear,
  lens~ : Bool = true,
  highlights~ : Bool = false,
  temperature? : Double,
  tint~ : Double = 0.0,
) -> Unit raise {
  let exposure = if highlights { -1.0 } else { 0.0 }
  let image = raw.develop(
    algorithm~,
    temperature?,
    tint~,
    lens~,
    highlights~,
    exposure~,
  )
  let scene = raw.scene(algorithm~, lens~, highlights~)
  let color = raw.scene_color(temperature?, tint~, lens~)
  let (w, h) = raw.scene_size(lens~)
  assert_eq((w, h), (image.width, image.height))
  assert_eq((scene.width, scene.height), (w, h))
  let row = FixedArray::make(3 * w + 1, -10.0F)
  for y in 0..<h {
    scene.data.blit_to(row, src_offset=y * 3 * w, dst_offset=0, len=3 * w)
    color.to_linear(
      row,
      w,
      0.5,
      y.to_double() + 0.5,
      1.0,
      0.0,
      recovery=scene.recovery_row(y),
    )
    if highlights {
      for c in 0..<(3 * w) {
        row[c] *= 0.5F
      }
    }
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
        lens~,
        highlights~,
      )
      assert_eq((tile.x, tile.y, tile.step), (x, y, 1))
      for j in 0..<tile.height {
        let recovery = scene.recovery_row(y + j)
        if !recovery.is_empty() {
          assert_eq(tile.recovery_row(j), recovery[x:x + tile.width])
        } else {
          assert_true(tile.recovery_row(j).is_empty())
        }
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
test "optional trims use the same lens mode for scene bounds and spatial color" {
  let trim = one_opcode(6, opcode_words([1, 1, 4, 5]), optional=true)
  for tag in [51009, 51022] {
    let extra = {
      52525: gain_curves(),
      50714: (3, [0, 0]),
      50717: (3, [10000]),
      50719: (3, [0, 0]),
      50720: (3, [5, 4]),
    }
    extra[tag] = (7, trim)
    let src = decode(container_fixture(extra~))
    src.samples.fill(1200)
    for orientation in 1..<=8 {
      let raw = {
        ..src,
        meta: { ..src.meta, orientation, camera: color_fixture(), },
      }
      check_scene(raw, lens=false)
      check_scene(raw)
    }
  }
}

///|
test "scene hue calibration keeps green recovery visible under negative exposure" {
  let src = decode(
    container_fixture(extra={ 50714: (3, [0, 0]), 50717: (3, [100]) }, root_extra={
      50937: (4, [1, 2, 2]),
      50938: hue_sat_field([
        0.0, 1.0, 1.0, -20.0, 1.0, 0.4, 0.0, 1.0, 1.0, 20.0, 1.0, 1.2,
      ]),
    }),
  )
  let camera = { ..color_fixture(), neutral: [0.5, 1.0, 0.5], }
  src.samples.fill(60)
  src.samples[14] = 100
  for orientation in [1, 6] {
    let raw = { ..src, meta: { ..src.meta, orientation, camera, }, }
    let scene = raw.scene(highlights=true)
    assert_true(raw.scene_color().out.hue_sat is Some(_))
    assert_true(scene.data.any(v => v > 1.15F))
    check_scene(raw, highlights=true)
    assert_true(raw.scene().recovery_row(0).is_empty())
    let small = raw.scene(highlights=true, step=2)
    for y in 0..<small.height {
      for x in 0..<small.width {
        let mut total = 0.0F
        let mut n = 0
        for v in (2 * y)..<(2 * y + 2).min(scene.height) {
          for u in (2 * x)..<(2 * x + 2).min(scene.width) {
            total += scene.recovery_row(v)[u]
            n += 1
          }
        }
        assert_true(
          (small.recovery_row(y)[x] - total / Float::from_int(n)).abs() <
          1.0e-6F,
        )
      }
    }
  }
  // Only the four neighbors of the clipped green are bright. After
  // mixing with the darker sites the largest channel no longer tells
  // us how much extra range the value-dependent table needs.
  src.samples.fill(10)
  for i in [8, 13, 15, 20] {
    src.samples[i] = 90
  }
  src.samples[14] = 100
  for scale in [1.0 / 3.0, 2.0 / 3.0, 1.5] {
    let raw = {
      ..src,
      meta: {
        ..src.meta,
        orientation: 1,
        camera,
        default_scale: [scale, scale],
      },
    }
    check_scene(raw, highlights=true)
    if scale < 0.5 {
      let tile = raw.scene(highlights=true)
      assert_eq((tile.width, tile.height), (1, 1))
      assert_true(tile.data.all(v => v < 1.0F))
      assert_true(tile.recovery_row(0)[0] > 0.0F)
    }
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
test "balanced matrix rows match explicit recovery before and above white" {
  let src = decode(linear_fixture())
  let camera = { ..color_fixture(), baseline_ev: -1.0, }
  let raw = { ..src, meta: { ..src.meta, camera, }, }
  let color = raw.scene_color(temperature=4200.0, tint=8.0)
  assert_eq(color.balance.length(), 3)
  assert_true(color.out.matrix is Some(_) && color.out.profile_gain is None)
  let row : FixedArray[Float] = [
    0.11, 0.31, 0.5, 1.0, 0.94, 0.92, 0.2, 1.25, 0.92, 1.75, 0.3, 1.1,
  ]
  let expected = row.copy()
  color.to_linear(expected, 4, 0.5, 0.5, 1.0, 0.0, recovery=[
    0.0, 0.0, 0.25, 0.75,
  ])
  color.to_linear(row, 4, 0.5, 0.5, 1.0, 0.0)
  assert_eq(row, expected)
}

///|
test "linear tiles preserve over-white samples before averaging and apply negative EV once" {
  let src = decode(linear_fixture())
  let camera = { ..color_fixture(), baseline_ev: -1.0, }
  let raw = { ..src, meta: { ..src.meta, camera, }, }
  raw.samples.fill(500)
  let ordinary = raw.scene()
  assert_true(ordinary.data.all(v => v <= 1.0F))
  let expected = raw.develop_float(exposure=1.0)
  let pixels = Tiff::{ data: expected.pixels, le: true, }
  let color = raw.scene_linear_color()
  for step in [1, 2] {
    let scene = raw.scene(linear=true, step~)
    assert_true(scene.data.any(v => v > 1.1F))
    let row = scene.data
    color.to_linear(row, scene.width, 0.5, 0.5, step.to_double(), 0.0)
    for i in 0..<(scene.width * 3) {
      row[i] *= 2.0F
    }
    color.to_display(row, scene.width, 0.5, 0.5, step.to_double(), 0.0)
    for i in 0..<(scene.width * 3) {
      let target = Float::reinterpret_from_int(pixels.word(i * 4))
      assert_true((row[i] - target).abs() < 0.00001F)
    }
  }
  assert_eq(raw.scene().data, ordinary.data)
}

///|
test "full resolution tiles reuse only matching scratch space, never RAW samples" {
  let src = decode(
    linear_fixture(extra={ 50719: (3, [0, 0]), 50720: (3, [3, 2]) }),
  )
  let raw = { ..src, meta: { ..src.meta, camera: color_fixture(), }, }
  let expected = raw.scene()
  let n = expected.data.length()
  let buffer = FixedArray::make(n, -1.0F)
  let tile = raw.scene(reuse=buffer)
  assert_true(physical_equal(tile.data, buffer))
  assert_eq(tile.data, expected.data)
  let small = raw.scene(step=2)
  let other = FixedArray::make(small.data.length(), -1.0F)
  assert_eq(raw.scene(reuse=other).data, expected.data)
  assert_eq(raw.scene(step=2, reuse=other).data, small.data)
  assert_eq(other, FixedArray::make(other.length(), -1.0F))
  let input = FixedArray::makei(n, i => Float::from_int(raw.samples[i].to_int()))
  let original = input.copy()
  let floats = { ..raw, data: F32(input), }
  let result = floats.scene(reuse=input)
  assert_false(physical_equal(result.data, input))
  assert_eq(input, original)
  assert_eq(result.data, floats.scene().data)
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
  let op = Warp::{
    kind: 1,
    reciprocal: false,
    streaming: true,
    center: { cx: 16.0, cy: 14.0, scale: 1.0 / 452.0, },
    curves: [0.95, 1.0, 1.06].map(k => {
      FixedArray::from_array([k, 0.28, -0.19, 0.0])
    }),
    low: 0.95,
    high: 1.2,
  }
  let plan = { ..plan, rgb: [Deform(op, active)], }
  let warped = {
    ..raw,
    meta: { ..meta, orientation: 7, },
    lens: { ..lens, full: plan, required: plan, },
  }
  let g = warped.meta.render_geometry(false).unwrap()
  for algorithm in [Demosaicer::Bilinear, Malvar, AHD] {
    check_scene(raw, algorithm~)
    guard g.mosaic_region(
        { x: 8, y: 10, width: 3, height: 2, },
        warped.meta,
        plan,
        algorithm,
        false,
      )
      is Some(region) else {
      fail("a small warped tile must not need the full mosaic")
    }
    assert_true(region.width < active.width && region.height < active.height)
    check_scene(warped, algorithm~)
  }
}

///|
test "cell normalization matches per-site black correction and channel gains" {
  let gains = [0.75, 1.25, 2.0]
  for pattern in [[0, 1, 1, 2], [1, 0, 2, 1], [1, 2, 0, 1], [2, 1, 1, 0]] {
    let raw = decode(
      container_fixture(extra={
        33422: (1, pattern),
        50713: (3, [2, 2]),
        50714: (5, [1, 2, 3, 2, 5, 2, 7, 2]),
        50717: (3, [1000]),
      }),
    )
    for i in 0..<raw.samples.length() {
      raw.samples[i] = (i * 347 % 1228).to_uint16()
    }
    // An explicit zero delta exercises the general path, including an odd
    // stride and a cropped active area that starts away from the RAW origin.
    let reference = {
      ..raw,
      meta: {
        ..raw.meta,
        black_delta_v: Array::make(raw.meta.active.height, 0.0),
      },
    }
    assert_true(raw.cell_levels())
    assert_false(reference.cell_levels())
    assert_eq(raw.linearize(gains~).values, reference.linearize(gains~).values)
    // A preview stripe can begin on the second site of either axis.
    // Its calibration stays in absolute active-area coordinates.
    for left in [0, 1] {
      for top in [0, 1] {
        let region : Rect = { x: left, y: top, width: 3, height: 3, }
        assert_eq(
          raw.normalized(raw.lens.full, 0, region~),
          reference.normalized(reference.lens.full, 0, region~),
        )
      }
    }
  }
  let raw = decode(linear_fixture())
  let n = raw.samples.length()
  for
    data in [
      raw.data,
      U32(FixedArray::makei(n, i => raw.samples[i].to_uint())),
      F32(FixedArray::makei(n, i => Float::from_int(raw.samples[i].to_int()))),
    ] {
    let a = LinearSource::new({ ..raw, data, }, gains, true)
    let b = LinearSource::new(
      { ..raw, data, meta: { ..raw.meta, black_delta_h: [0.0, 0.0, 0.0], }, },
      gains,
      true,
    )
    for y in 0..<2 {
      for x in 0..<3 {
        assert_eq(a.pixel(x, y).tuple(), b.pixel(x, y).tuple())
      }
    }
  }
}

///|
test "preview averages only measured sites after phase-specific black levels in display order" {
  for pattern in [[0, 1, 1, 2], [1, 0, 2, 1], [1, 2, 0, 1], [2, 1, 1, 0]] {
    let src = decode(
      container_fixture(extra={
        33422: (1, pattern),
        50719: (3, [0, 0]),
        50720: (3, [5, 4]),
        50713: (3, [2, 2]),
        50714: (5, [1, 2, 3, 2, 5, 2, 7, 2]),
        50717: (3, [1032]),
      }),
    )
    for i in 0..<src.samples.length() {
      src.samples[i] = (i * 79 % 1250).to_uint16()
    }
    for orientation in 1..<=8 {
      let raw = {
        ..src,
        meta: { ..src.meta, orientation, camera: color_fixture(), },
      }
      // Use the scalar path as a reference for adjacent, differently
      // calibrated sites and the odd last column of a mirrored crop.
      let scalar = {
        ..raw,
        meta: {
          ..raw.meta,
          black_delta_v: Array::make(raw.meta.active.height, 0.0),
        },
      }
      assert_true(raw.cell_levels() && !scalar.cell_levels())
      let photo = raw.scene()
      let output = raw.scene_color().out
      let plane = raw.linearize(gains=output.gains)
      let bounds = Rect::{ x: 0, y: 0, width: 5, height: 4, }
      for step in [2, 3, 0x7fffffff] {
        let tile = raw.scene(step~, algorithm=AHD)
        assert_eq(tile.data, scalar.scene(step~, algorithm=AHD).data)
        for j in 0..<tile.height {
          for i in 0..<tile.width {
            let sums = FixedArray::make(3, 0.0)
            let n = FixedArray::make(3, 0)
            let x0 = i * step
            let y0 = j * step
            for y in y0..<(y0 + step.min(photo.height - y0)) {
              for x in x0..<(x0 + step.min(photo.width - x0)) {
                let (u, v) = bounds.sensor_position(x, y, orientation).unwrap()
                let c = raw.meta.color_at(u, v).unwrap()
                n[c] += 1
                sums[c] += plane.values[v * 5 + u]
              }
            }
            for c in 0..<3 {
              let out = tile.data[(j * tile.width + i) * 3 + c].to_double()
              if n[c] > 0 {
                let mean = sums[c] / n[c].to_double()
                let value = if output.clip_camera {
                  mean.min(1.0)
                } else {
                  mean
                }
                assert_true((out - value).abs() <= 1.0e-6)
              } else {
                assert_true(out.is_finite() && out >= 0.0)
              }
            }
          }
        }
      }
      for y in [0, 1, photo.height - 1] {
        for x in [0, 1, photo.width - 1] {
          let small = raw.scene(x~, y~, width=1, height=1, step=3)
          for c in 0..<3 {
            let expected = photo.data[3 * (y * photo.width + x) + c]
            assert_true((small.data[c] - expected).abs() < 1.0e-6F)
          }
        }
      }
    }
  }
}

///|
test "the header distinguishes lens resampling from a gain or a leading identity warp" {
  let gain = one_opcode(9, gain_grid())
  let identity = one_opcode(1, warp_payload([1.0, 1.0, 1.0]))
  let radial = one_opcode(1, warp_payload([0.94], radial=0.085))
  let before = gain + identity[4:].to_owned()
  let after = identity + gain[4:].to_owned()
  before[3] = 2
  after[3] = 2
  for
    (ops, expected) in [
      (gain, false),
      (identity, false),
      (radial, true),
      (before, true),
      (after, false),
    ] {
    let header = decode_header(container_fixture(extra={ 51022: (7, ops) }))
    assert_eq(header.scene_needs_warp(), expected)
  }
}

///|
test "interior identity-warp Bayer rows match the edge-aware full frame" {
  let src = decode(
    container_fixture(extra={
      50719: (3, [0, 0]),
      50720: (3, [5, 4]),
      50717: (3, [1032]),
      51022: (7, one_opcode(1, warp_payload([1.0]))),
    }),
  )
  for i in 0..<src.samples.length() {
    src.samples[i] = (i * 79 % 1250).to_uint16()
  }
  for orientation in 1..<=8 {
    let raw = {
      ..src,
      meta: { ..src.meta, orientation, camera: color_fixture(), },
    }
    // Rows spanning the sensor border take the scalar path. Interior
    // windows start on different colors and can have a negative stride.
    let full = raw.scene()
    for x in [1, 2] {
      let width = full.width - x - 1
      let tile = raw.scene(x~, y=1, width~, height=full.height - 2)
      for j in 0..<tile.height {
        let start = 3 * ((j + 1) * full.width + x)
        for i in 0..<(3 * width) {
          assert_eq(tile.data[3 * j * width + i], full.data[start + i])
        }
      }
    }
  }
}

///|
test "the editor overview averages corrected pixels after a radial warp" {
  // Shadows and dehaze use this overview even for a full-size export.
  // Filtering a smaller sensor grid changes the analysis at contrast edges.
  let src = decode(
    container_fixture(extra={
      50719: (3, [0, 0]),
      50720: (3, [5, 4]),
      50717: (3, [1032]),
      51022: (7, one_opcode(1, warp_payload([0.94], radial=0.085))),
    }),
  )
  for i in 0..<src.samples.length() {
    src.samples[i] = (i * 79 % 1250).to_uint16()
  }
  let area : Rect = { x: 0, y: 0, width: 5, height: 4, }
  for orientation in 1..<=8 {
    let raw = {
      ..src,
      meta: { ..src.meta, orientation, camera: color_fixture(), },
    }
    let layout = area.layout(orientation).unwrap()
    let full = raw.scene()
    for step in [2, 3, 5] {
      let small = raw.scene(step~)
      let expected = FixedArray::make(small.data.length(), 0.0F)
      let counts = FixedArray::make(small.width * small.height, 0)
      // Add in sensor order, including reversed and transposed crops.
      for y in 0..<area.height {
        for x in 0..<area.width {
          let p = layout.origin + y * layout.step_y + x * layout.step_x
          let i = p % full.width / step
          let j = p / full.width / step
          let block = j * small.width + i
          counts[block] += 1
          for c in 0..<3 {
            expected[3 * block + c] += full.data[3 * p + c]
          }
        }
      }
      for k in 0..<expected.length() {
        expected[k] /= Float::from_int(counts[k / 3])
      }
      assert_eq(small.data, expected)
      let (one, two) = raw.scene_pair(step~, other_step=3)
      assert_eq(one.data, expected)
      assert_eq(two.data, raw.scene(step=3).data)
      let (top, bottom) = raw.scene_pair(step~, other_step=2, y=1, height=3)
      assert_eq(top.data, raw.scene(step~, y=1, height=3).data)
      assert_eq(bottom.data, raw.scene(step=2, y=1, height=3).data)
    }
  }
}

///|
test "negative EV rows preserve the scalar display transform at neutral and clipped endpoints" {
  let raw = decode(container_fixture())
  let camera = { ..color_fixture(), baseline_ev: -0.5, }
  let color = { ..raw, meta: { ..raw.meta, camera, }, }.scene_color()
  let out = color.out
  assert_true(out.look is Some({ shadow_gain, .. }) && shadow_gain < 1.0)
  let n = 1001
  let data = FixedArray::makei(n * 3 + 1, i => {
    if i < 15 {
      [-0.5, 0.0, 0.25, 1.0, 1.5][i / 3]
    } else {
      (i * 1597 % 1801).to_double() / 1024.0 - 0.375
    }
  })
  let row = data.copy()
  out.display_row(row, n, color.geometry, { x: 0.5, y: 0.5, dx: 1.0, dy: 0.0, })
  for i in 0..<n {
    let k = i * 3
    let rgb = out.display_rgb(0.0, 0.0, data[k], data[k + 1], data[k + 2])
    assert_eq((row[k], row[k + 1], row[k + 2]), rgb.tuple())
  }
  assert_eq(row[3 * n], data[3 * n])
}

///|
test "reusable Bayer bands agree with a full plane across seams, gain grid and sensor edges" {
  let src = decode(
    container_fixture(extra={
      50713: (3, [2, 2]),
      50714: (3, [11, 20, 38, 52]),
      50717: (3, [4095]),
      51009: (7, one_opcode(9, gain_grid(pitch=3))),
    }),
  )
  guard src.lens.full.linear is [Multiply(map)] else {
    fail("expected sensor grid")
  }
  for height in [198, 199] {
    let active : Rect = { x: 1, y: 1, width: 13, height, }
    let m = {
      ..src.meta,
      width: 15,
      orientation: 6,
      height: height + 2,
      active,
      camera: color_fixture(),
      default_crop_origin: [0.0, 0.0],
      default_crop_size: [13.0, height.to_double()],
    }
    let samples = make_samples(m.width * m.height)
    for i in 0..<samples.length() {
      samples[i] = (i * (i + 47) % 4103).to_uint16()
    }
    let plan = OpcodePlan::new(active.raster())
    plan.raw = { x: 0, y: 0, width: m.width, height: m.height, }
    let shaded = {
      ..plan,
      linear: [
        Multiply({
          ..map,
          area: { ..map.area, bottom: height - 2, right: 10, },
        }),
      ],
    }
    let raw = {
      ..src,
      meta: m,
      samples,
      data: U16(samples),
      lens: { ..src.lens, full: shaded, required: plan, },
    }
    // Explicit zero deltas force the general, full-plane normalization.
    let reference = {
      ..raw,
      meta: { ..m, black_delta_v: Array::make(height, 0.0), },
    }
    for lens in [true, false] {
      for orientation in 1..<=8 {
        let fast = { ..raw, meta: { ..raw.meta, orientation, }, }
        let slow = { ..reference, meta: { ..reference.meta, orientation, }, }
        for step in [2, 3, 5, 7, 64, 65] {
          assert_eq(
            fast.scene(x=1, y=2, step~, lens~).data,
            slow.scene(x=1, y=2, step~, lens~).data,
          )
        }
      }
      let chosen = raw.lens.select(lens)
      let gains = [0.75, 1.0, 1.8]
      guard raw.bilinear_band(chosen, gains, None, None) is Some(rows) else {
        fail("expected a bounded mosaic")
      }
      let whole = raw.linearize(lens~, gains~)
      for y in [0, 1, 64, 65, 66, 127, 128, 129, height - 2, height - 1, 83, 2] {
        rows.prepare(y)
        for x in 0..<active.width {
          assert_eq(rows.pixel(x, y).tuple(), whole.interpolate(x, y).tuple())
        }
      }
      assert_eq(
        raw.develop_float(lens~).pixels,
        reference.develop_float(lens~).pixels,
      )
      assert_eq(
        raw.scene(x=8, y=3, width=138, height=7, lens~).data,
        reference.scene(x=8, y=3, width=138, height=7, lens~).data,
      )
    }
  }
}

///|
test "LinearRaw code tables preserve sensor order and Float rounding" {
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
  let plan = OpcodePlan::new(active.raster())
  plan.raw = { x: 0, y: 0, width: m.width, height: m.height, }
  let lens = { ..src.lens, full: plan, required: plan, }
  let table = make_samples(351)
  for i in 0..<table.length() {
    table[i] = (i * i / 351).to_uint16()
  }
  let tiled = { ..m, black_repeat_dim: [2, 2], }
  assert_true(tiled.uniform_rgb_black())
  let uneven = tiled.black.copy()
  uneven[8] += 1.0
  assert_false({ ..tiled, black: uneven, }.uniform_rgb_black())
  for orientation in 1..<=8 {
    let meta = if orientation % 2 == 0 {
      { ..tiled, orientation, }
    } else {
      { ..m, orientation, }
    }
    let raw = { ..src, meta, samples, data: U16(samples), lens, }
    // Zero deltas force per-pixel evaluation without changing black levels.
    let reference = {
      ..raw,
      meta: { ..meta, black_delta_v: Array::make(active.height, 0.0), },
    }
    let step = if orientation % 2 == 0 { 7 } else { 4 }
    assert_eq(
      raw.scene(x=1, y=2, step~).data,
      reference.scene(x=1, y=2, step~).data,
    )
    let mapped = { ..raw, table, }
    let scalar = { ..reference, table, }
    assert_eq(
      mapped.scene(x=1, y=2, step~, linear=true).data,
      scalar.scene(x=1, y=2, step~, linear=true).data,
    )
  }
  // Curves and lookups may overlap. Clip after each in file order.
  let full = OpArea::{
    top: 0,
    left: 0,
    right: active.width,
    bottom: active.height,
    plane: 0,
    planes: 3,
    row_pitch: 1,
    col_pitch: 1,
  }
  for i, area in [full, { ..full, right: 173, }, { ..full, row_pitch: 2, }] {
    let corrected = {
      ..plan,
      linear: [
        Curve({ area, coeffs: [-0.06, 1.5, -0.3], }),
        Curve({ area: { ..full, planes: 1, }, coeffs: [0.1, 0.8], }),
        Lookup({ ..full, plane: 2, planes: 1, }, [5000, 42000, 62000]),
      ],
    }
    let lens = { ..lens, full: corrected, required: corrected, }
    let raw = { ..src, meta: m, samples, data: U16(samples), lens, table, }
    let direct = {
      ..raw,
      meta: { ..m, black_delta_v: Array::make(active.height, 0.0), },
    }
    assert_eq(
      LinearSource::new(raw, unity_rgb, true).uniform_corrections(),
      i == 0,
    )
    assert_eq(raw.scene(step=5).data, direct.scene(step=5).data)
  }
}

///|
test "large scene bins keep a constant LinearRaw level across a short last row" {
  let src = decode(
    linear_fixture(extra={ 50713: (3, [1, 1]), 50714: (3, [1, 2, 3]) }),
  )
  let active = Rect::{ x: 0, y: 0, width: 257, height: 258, }
  let meta = {
    ..src.meta,
    width: active.width,
    height: active.height,
    active,
    camera: color_fixture(),
    orientation: 1,
    default_crop_origin: [0.0, 0.0],
    default_crop_size: [257.0, 258.0],
  }
  let plan = OpcodePlan::new(active.raster())
  plan.raw = active
  let lens = { ..src.lens, full: plan, required: plan, }
  let samples = make_samples(meta.width * meta.height * 3)
  samples.fill(37)
  let raw = { ..src, meta, samples, data: U16(samples), lens, }
  let scalar = {
    ..raw,
    meta: { ..meta, black_delta_v: Array::make(active.height, 0.0), },
  }
  let pixel = raw.scene(width=1, height=1).data
  for source in [raw, scalar] {
    let image = source.scene(step=257)
    assert_eq(image.width, 1)
    assert_eq(image.height, 2)
    for i, v in image.data {
      assert_eq(v, pixel[i % 3])
    }
  }
}
