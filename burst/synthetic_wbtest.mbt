// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// A single-strip RGGB DNG. The exposure fields are TIFF/EP tags in IFD0.
fn sensor(
  w : Int32,
  h : Int32,
  profile~ : Bool = true,
  shutter~ : Int32 = 1,
  inset~ : Int32 = 0,
  row_deltas~ : Bool = false,
  row_step~ : Int32 = 0,
  lut~ : Bool = false,
  camera~ : Int32 = 0,
  aperture~ : Int32 = 0,
  fractional~ : Bool = false,
) -> Bytes {
  let rows = h - 2 * inset
  let table = 384 + (if row_deltas { 8 * rows } else { 0 })
  let strip = table + (if lut { 512 } else { 0 })
  let header = Array::make(strip, b'\x00')
  fn put(p : Int32, v : Int32, n : Int32) -> Unit {
    for i in 0..<n {
      header[p + i] = (v >> (i * 8)).to_byte()
    }
  }
  let tags = [
    (256, 4, 1, w),
    (257, 4, 1, h),
    (258, 3, 1, 16),
    (259, 3, 1, 1),
    (262, 3, 1, 32803),
  ]
  if camera != 0 {
    tags.push((272, 2, 4, 0x434241)) // the same Model, ABC
  }
  tags.append([
    (273, 4, 1, strip),
    (277, 3, 1, 1),
    (278, 4, 1, h),
    (279, 4, 1, w * h * 2),
    (33421, 3, 2, 0x00020002),
    (33422, 1, 4, 0x02010100),
    (33434, 5, 1, 320),
  ])
  if aperture != 0 {
    tags.push((33437, 5, 1, 352))
    put(352, aperture, 4)
    put(356, 1, 4)
  }
  tags.push((34855, 3, 1, 400))
  tags.push((50706, 1, 4, 0x0401))
  if camera != 0 {
    tags.push((50708, 2, 4, camera))
  }
  if lut {
    tags.push((50712, 3, 256, table))
    for i in 0..<256 {
      put(table + 2 * i, 2 * i, 2)
    }
  }
  if fractional {
    tags.push((50713, 3, 2, 0x00010002))
    tags.push((50714, 5, 2, 360))
    for i, v in [129, 2, 130, 2] {
      put(360 + i * 4, v, 4)
    }
  } else {
    tags.push((50714, 3, 1, 64))
  }
  if row_deltas {
    tags.push((50716, 10, rows, 384))
    for i in 0..<rows {
      put(384 + 8 * i, row_step * i, 4)
      put(388 + 8 * i, 1, 4)
    }
  }
  tags.push((50717, 4, 1, 4369))
  if inset != 0 {
    tags.push((50829, 3, 4, 344))
    for i, value in [inset, inset, h - inset, w - inset] {
      put(344 + 2 * i, value, 2)
    }
  }
  if profile {
    tags.push((51041, 5, 2, 328))
  }
  put(0, 0x4949, 2)
  put(2, 42, 2)
  put(4, 8, 4)
  put(8, tags.length(), 2)
  for i, (tag, kind, count, value) in tags {
    let pos = 10 + i * 12
    put(pos, tag, 2)
    put(pos + 2, kind, 2)
    put(pos + 4, count, 4)
    put(pos + 8, value, 4)
  }
  put(320, shutter, 4)
  put(324, 30, 4)
  // Nearly constant variance, 12 codes RMS above a 64-code pedestal.
  put(328, 1, 4)
  put(332, 1000000000, 4)
  put(336, 144, 4)
  put(340, 4305 * 4305, 4)
  Bytes::from_array(header) + Bytes::make(w * h * 2, 0)
}

///|
fn target(x : Int32, y : Int32, phase : Int32, object : Int32) -> Int32 {
  if x >= object && x < object + 24 && y >= 76 && y < 116 {
    return 3600
  }
  let p = (x + 256) % 128 - 64
  let q = (y + 384) % 96 - 48
  let detail = ((x + 3 * y + 2048) % 83 - 41).abs() * 4
  let tone = (p * p + 2 * q * q) / 9 + detail + (x + 2 * y)
  350 + tone + phase * 130
}

///|
fn photo(
  number : Int32,
  dx : Int32,
  dy : Int32,
  moving~ : Bool = false,
  profile~ : Bool = true,
  w~ : Int32 = 256,
  h~ : Int32 = 192,
  shutter~ : Int32 = 1,
) -> @dng.RawImage raise @dng.DngError {
  let raw = @dng.decode(sensor(w, h, profile~, shutter~))
  let mut seed = 0x9e3779b9U * (number + 1).reinterpret_as_uint()
  let left = if moving { 80 + number * 12 } else { -200 }
  for y in 0..<h {
    for x in 0..<w {
      let phase = (y & 1) * 2 + (x & 1)
      let true_code = target(x - dx, y - dy, phase, left)
      let mut offset = -40
      // Independent deterministic uniform deviates, variance 4 * 440 / 12.
      for _ in 0..<4 {
        seed = seed ^ (seed << 13)
        seed = seed ^ (seed >> 17)
        seed = seed ^ (seed << 5)
        offset += (seed % 21U).reinterpret_as_int()
      }
      raw.samples[y * w + x] = (true_code + offset).to_uint16()
    }
  }
  raw
}

///|
test "bright texture cannot turn clean shadows into high shot noise" {
  let raw = photo(0, 0, 0, profile=false)
  // The same ~12 DN noise in seven patches. Only the four brightest ones
  // have detail on the scale of the same-colour diagonal estimator.
  for y in 0..<192 {
    for x in 0..<256 {
      let phase = (y & 1) * 2 + (x & 1)
      let i = y * 256 + x
      let noise = raw.samples[i].to_int() - target(x, y, phase, -200)
      let level = 45 << (x * 7 / 256)
      let texture = if level < 360 {
        0
      } else if ((x ^ y) & 2) == 0 {
        level / 16
      } else {
        -level / 16
      }
      raw.samples[i] = (64 + level + noise + texture).to_uint16()
    }
  }
  let model = Frame::new(raw).noise[0]
  let sigma = model.variance(90.0 / 4305.0).sqrt() * 4305.0
  println("shadow noise with bright texture: \{sigma} DN")
  assert_true(sigma > 7.0 && sigma < 20.0)
}

///|
test "alignment accepts half of a patch at every image edge" {
  let image = Gray::{ w: 8, h: 7, pixels: FixedArray::makei(56, i => i), }
  for step in [1, 2, 3] {
    let patch = Patch::{ x0: 1, y0: 2, x1: 7, y1: 6, step, }
    // Linear values make the absolute error constant at every valid site.
    for dx in [-4, -1, 0, 1, 4] {
      for dy in [-4, -1, 0, 1, 3] {
        assert_eq(
          patch.cost(image, image, dx, dy),
          (dx + dy * image.w).abs().to_double(),
        )
      }
    }
    for (dx, dy) in [(-5, 0), (5, 0), (0, -5), (0, 4)] {
      assert_eq(patch.cost(image, image, dx, dy), 1.0e12)
    }
  }
}

///|
test "handheld 8-shot truth: motion, static detail, noise and moving subject" {
  let shifts = [
    (0, 0),
    (-8, 4),
    (2, 8),
    (6, -4),
    (-4, -6),
    (4, 0),
    (8, 6),
    (0, -4),
  ]
  let photos = Array::makei(8, i => {
    photo(i, shifts[i].0, shifts[i].1, moving=true)
  })
  let plan = prepare(photos, reference=0)
  let result = plan.finish(plan.rows(y=0, height=192))
  let mut error = 0.0
  let mut points = 0
  for i in 1..<8 {
    for y = 16; y < 192; y = y + 32 {
      for x = 16; x < 256; x = x + 32 {
        if x >= 64 && x < 208 && y >= 64 && y < 128 {
          continue
        }
        let m = plan.alignments[i].at(x, y)
        let dx = m.dx - shifts[i].0.to_double()
        let dy = m.dy - shifts[i].1.to_double()
        error += (dx * dx + dy * dy).sqrt()
        points += 1
      }
    }
  }
  let single = [0.0, 0.0]
  let mean = [0.0, 0.0]
  let merged = [0.0, 0.0]
  let count = [0, 0]
  for y in 16..<176 {
    for x in 16..<240 {
      let k = if x >= 80 && x < 188 && y >= 76 && y < 116 { 1 } else { 0 }
      let signal = target(x, y, (y & 1) * 2 + (x & 1), 80).to_double()
      let p = y * 256 + x
      let a = photos[0].samples[p].to_double() - signal
      let b = result.samples[p].to_double() / 15.0 - signal
      let mut sum = 0.0
      for image in photos {
        sum += image.samples[p].to_double()
      }
      let avg = sum / 8.0 - signal
      count[k] += 1
      single[k] += a * a
      mean[k] += avg * avg
      merged[k] += b * b
    }
  }
  let gain = (single[0] / merged[0]).sqrt()
  let displacement = error / points.to_double()
  let motion = (merged[1] / single[1]).sqrt()
  for i, name in ["static", "moving"] {
    let n = count[i].to_double()
    let errors = [single, mean, merged].map(e => (e[i] / n).sqrt())
    println(
      "\{name} RMSE (single, mean, burst): \{errors[0]}, \{errors[1]}, \{errors[2]}",
    )
    assert_true(merged[i] < mean[i])
  }
  println(
    "eight frames: gain=\{gain}, alignment=\{displacement} px, moving/single=\{motion}",
  )
  assert_eq(plan.aligned, 8)
  assert_true(gain >= 0.9 * 8.0.sqrt())
  assert_true(displacement < 0.5)
  assert_true(motion <= 1.0)
  assert_eq(result.meta.white, 65535.0)
  assert_eq(result.meta.black, [960.0, 960.0, 960.0, 960.0])
  assert_true(
    (result.meta.hints.noise_profile[0].offset -
    photos[0].meta.hints.noise_profile[0].offset / 8.0).abs() <
    1.0e-18,
  )
}

///|
test "a slanted step keeps its contrast after odd and even displacements" {
  let shifts = [
    (0, 0),
    (5, -3),
    (-3, 5),
    (8, 4),
    (-6, 0),
    (-4, 2),
    (2, 7),
    (1, 0),
  ]
  // One sharp step through a textured background. Use differences two
  // sites apart to compare the same Bayer phase on either side.
  fn value(x : Int32, y : Int32, phase : Int32) -> Int32 {
    target(x, y, phase, -200) + (if x >= 96 + y / 5 { 1600 } else { 0 })
  }
  let images = Array::makei(shifts.length(), i => {
    let (dx, dy) = shifts[i]
    let img = photo(i, dx, dy)
    for y in 0..<192 {
      for x in 0..<256 {
        let phase = (y & 1) * 2 + (x & 1)
        let p = y * 256 + x
        let added = value(x - dx, y - dy, phase) -
          target(x - dx, y - dy, phase, -200)
        img.samples[p] = (img.samples[p].to_int() + added).to_uint16()
      }
    }
    img
  })
  let plan = prepare(images, reference=0)
  let result = plan.rows(y=0, height=192)
  assert_eq(plan.aligned, shifts.length())
  let mut truth = 0.0
  let mut single = 0.0
  let mut mean = 0.0
  let mut burst = 0.0
  for y in 16..<176 {
    let edge = 96 + y / 5
    for x in (edge - 2)..<edge {
      let phase = (y & 1) * 2 + (x & 1)
      let p = y * 256 + x
      truth += (value(x + 2, y, phase) - value(x, y, phase)).to_double()
      single += images[0].samples[p + 2].to_double() -
        images[0].samples[p].to_double()
      for img in images {
        mean += (img.samples[p + 2].to_double() - img.samples[p].to_double()) /
          8.0
      }
      burst += (result[p + 2].to_double() - result[p].to_double()) / 15.0
    }
  }
  let contrast = [single, mean, burst].map(s => s / truth)
  println(
    "edge contrast (single, mean, burst): \{contrast[0]}, \{contrast[1]}, \{contrast[2]}",
  )
  assert_true((burst / truth - 1.0).abs() < 0.05)
  assert_true((burst - truth).abs() < (mean - truth).abs())
}

///|
test "single and identical frames, upper limit, mismatches and missing profile" {
  let a = photo(0, 0, 0, profile=false, w=97, h=75)
  assert_eq(merge([a]).to_le_bytes(), a.to_le_bytes())
  let same = prepare(Array::make(15, a))
  assert_eq(same.reference, 0)
  assert_eq(same.aligned, 15)
  for f in same.alignments {
    assert_eq(f.global, zero)
  }
  let result = same.finish(same.rows(y=0, height=75))
  for i in 0..<a.samples.length() {
    assert_eq(result.samples[i].to_int(), 15 * a.samples[i].to_int())
  }
  assert_true(result.meta.hints.noise_profile[0].offset > 0.0)
  let b = photo(1, 0, 0, w=97, h=75)
  let unrelated = photo(2, 0, 0, w=97, h=75)
  unrelated.samples.fill(3960)
  let batch = prepare([unrelated, a, b])
  assert_true(batch.reference != 0)
  assert_false(batch.alignments[0].usable)
  assert_eq(batch.aligned, 2)
  let bright = photo(3, 0, 0, w=97, h=75, shutter=2)
  for bad in [[], Array::make(16, a), [a, bright], [a, photo(0, 0, 0)]] {
    assert_true(
      (Ok(merge(bad)) catch { e => Err(e) }) is Err(@dng.InvalidOption(_)),
    )
  }
  assert_true(
    (Ok(merge([a], reference=1)) catch { e => Err(e) })
    is Err(@dng.InvalidOption(_)),
  )
}

///|
test "odd translations and out-of-order bands match a serial merge" {
  let images = [photo(0, 0, 0), photo(1, 5, -3), photo(2, -9, 7)]
  let full = prepare(images, reference=0)
  for (i, dx, dy) in [(1, 5.0, -3.0), (2, -9.0, 7.0)] {
    let m = full.alignments[i].global
    println("odd: \{m.dx},\{m.dy}")
    assert_true((m.dx - dx).abs() < 0.5 && (m.dy - dy).abs() < 0.5)
  }
  let expected = full.rows(y=0, height=192)
  for (y, height) in [(91, 101), (0, 37), (37, 54)] {
    let partial = prepare(images, reference=0, y~, height~)
    let result = partial.rows(y~, height~)
    for i in 0..<result.length() {
      assert_eq(result[i], expected[y * 256 + i])
    }
  }
}

///|
test "independent noise at both ends of the 3 to 15 frame range" {
  let images = Array::makei(15, i => photo(i, 0, 0, w=160, h=128))
  for n in [3, 15] {
    let stack = merge(images[:n].to_owned(), reference=0)
    let mut err = 0.0
    let mut ref_err = 0.0
    for y in 0..<128 {
      for x in 0..<160 {
        let value = target(x, y, (y & 1) * 2 + (x & 1), -200).to_double()
        let i = y * 160 + x
        let d = stack.samples[i].to_double() / 15.0 - value
        let a = images[0].samples[i].to_double() - value
        err += d * d
        ref_err += a * a
      }
    }
    let gain = (ref_err / err).sqrt()
    println("\{n} frames, static gain=\{gain}")
    assert_true(gain >= 0.9 * n.to_double().sqrt())
  }
}

///|
test "fractional shifts and a strip containing only the last odd row" {
  let images = [photo(0, 0, 0, w=197, h=129)]
  // Generate a half-pixel diagonal displacement of the scene while
  // keeping the CFA fixed and adding noise at the destination sites.
  for (k, dx, dy) in [(1, 4, -3), (2, -7, 4)] {
    let image = photo(k, dx, dy, w=197, h=129)
    for y in 0..<129 {
      for x in 0..<197 {
        let phase = (y & 1) * 2 + (x & 1)
        let p = y * 197 + x
        let a = target(x - dx, y - dy, phase, -200)
        let b = target(x - dx - 1, y - dy, phase, -200)
        let c = target(x - dx, y - dy - 1, phase, -200)
        let d = target(x - dx - 1, y - dy - 1, phase, -200)
        image.samples[p] = (image.samples[p].to_int() -
        a +
        (a + b + c + d + 2) / 4).to_uint16()
      }
    }
    images.push(image)
  }
  let full = prepare(images, reference=0)
  for (i, dx, dy) in [(1, 4.5, -2.5), (2, -6.5, 4.5)] {
    let delta = full.alignments[i].global
    let ex = delta.dx - dx
    let ey = delta.dy - dy
    println("fractional: \{delta.dx},\{delta.dy}")
    assert_true((ex * ex + ey * ey).sqrt() < 0.5)
  }
  let band = prepare(images, reference=0, y=128, height=1)
  let last = band.rows(y=128, height=1)
  let all = full.rows(y=0, height=129)
  for i in 0..<197 {
    assert_eq(last[i], all[128 * 197 + i])
  }
  assert_true(
    (Ok(band.rows(y=127, height=1)) catch { e => Err(e) })
    is Err(@dng.InvalidOption(_)),
  )
  assert_true(
    (Ok(band.finish(last)) catch { e => Err(e) }) is Err(@dng.InvalidOption(_)),
  )
}

///|
test "rewritten sensor samples, calibration and image digest survive a DNG round trip" {
  let input = sensor(111, 93)
  let base = @dng.decode(input)
  let plan = prepare([base, base, base], reference=1)
  let rows = plan.rows(y=0, height=plan.height)
  let raw = plan.finish(rows)
  let encoded = plan.dng(input, rows)
  let read = @dng.decode(encoded)
  assert_eq(read.to_le_bytes(), raw.to_le_bytes())
  assert_eq(read.meta.black, raw.meta.black)
  assert_eq(read.meta.white, raw.meta.white)
  assert_eq(
    read.meta.hints.noise_profile[0].scale,
    raw.meta.hints.noise_profile[0].scale,
  )
  let checks = @dng.verify_digests(encoded)
  assert_true(!checks.is_empty() && checks.all(d => d.matches))
  assert_eq(prepare([base]).dng(input, base.samples), input)
}

///|
test "local motion at a partial bottom edge is independent of band origin" {
  let base = photo(0, 0, 0, h=193)
  let other = photo(1, 0, 0, h=193)
  let moved = photo(1, 6, -8, h=193)
  for i in (128 * 256)..<(193 * 256) {
    other.samples[i] = moved.samples[i]
  }
  let full = prepare([base, other], reference=0)
  let last = prepare([base, other], reference=0, y=192, height=1)
  let expected = full.rows(y=192, height=1)
  let actual = last.rows(y=192, height=1)
  let m = full.alignments[1].at(80, 192)
  assert_true((m.dx - 6.0).abs() < 0.5 && (m.dy + 8.0).abs() < 0.5)
  assert_eq(last.alignments[1].at(80, 192), m)
  for i in 0..<256 {
    assert_eq(expected[i], actual[i])
  }
}

///|
test "sharpness from non-red sites and pairwise exposure range" {
  let blurry = photo(0, 0, 0, w=96, h=80)
  let sharp = photo(0, 0, 0, w=96, h=80)
  for y in 0..<80 {
    for x in 0..<96 {
      let i = y * 96 + x
      blurry.samples[i] = 500
      sharp.samples[i] = if (x & 1) == 0 {
        500
      } else if (x & 2) == 0 {
        380
      } else {
        620
      }
    }
  }
  assert_eq(prepare([blurry, sharp, blurry]).reference, 1)
  let bracket = [100, 94, 106].map(n => photo(n, 0, 0, w=16, h=16, shutter=n))
  assert_true(
    (Ok(prepare(bracket)) catch { e => Err(e) }) is Err(@dng.InvalidOption(_)),
  )
}

///|
test "prefer matching Bayer phases on low-contrast fine lines" {
  // A one-pixel translation forces interpolation across both sides of
  // each line. Fix the offsets to separate weighting from registration.
  let raw = @dng.decode(sensor(96, 96))
  let odd = @dng.decode(sensor(96, 96))
  for y in 0..<96 {
    for x in 0..<96 {
      let p = y * 96 + x
      if y < 48 {
        raw.samples[p] = if (x & 2) == 0 { 1020 } else { 980 }
        odd.samples[p] = if ((x - 1) & 2) == 0 { 1020 } else { 980 }
      } else {
        raw.samples[p] = 1000
        odd.samples[p] = 1006
      }
    }
  }
  let base = Frame::new(raw)
  let other = Frame::new(odd)
  let plan = Plan::{
    frames: [base, base, other],
    reference: 0,
    aligned: 3,
    y: 0,
    height: 96,
    alignments: [
      constant(zero, true),
      constant(zero, true),
      constant({ dx: 1.0, dy: 0.0, }, true),
    ],
  }
  let pixels = plan.rows(y=0, height=96)
  let edge = (pixels[0].to_int() - pixels[2].to_int()).to_double() / 600.0
  println("fine line contrast: \{edge}")
  assert_true(edge >= 0.75)
  // At noise-level differences the three observations still weigh equally.
  assert_eq(pixels[48 * 96].to_int(), 1002 * 15)
}
