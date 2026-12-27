// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Signal in short-frame DN above black. A bright strip will saturate
// every longer exposure. A smaller subject moves in front of the shadows.
fn radiance(x : Int32, y : Int32, phase : Int32, index : Int32) -> Int32 {
  let value = target(x, y, phase, -200)
  if x >= 180 + y / 8 {
    2400 + value / 2
  } else if x >= 48 + 28 * index && x < 72 + 28 * index && y >= 80 && y < 120 {
    460
  } else {
    value / 6
  }
}

///|
fn exposure_photo(
  index : Int32,
  dx : Int32,
  dy : Int32,
  ratio : Int32,
) -> @dng.RawImage raise @dng.DngError {
  let raw = photo(index, dx, dy, shutter=ratio)
  for y in 0..<192 {
    for x in 0..<256 {
      let phase = (y & 1) * 2 + (x & 1)
      let p = y * 256 + x
      let noise = raw.samples[p].to_int() - target(x - dx, y - dy, phase, -200)
      let code = 64 + ratio * radiance(x - dx, y - dy, phase, index) + noise
      raw.samples[p] = code.clamp(min=0, max=4369).to_uint16()
    }
  }
  raw
}

///|
test "bracket uses longer exposures for shadows and the shortest for motion and clipped highlights" {
  let short = exposure_photo(0, 0, 0, 1)
  let medium = exposure_photo(1, 4, -6, 4)
  let long = exposure_photo(2, -8, 4, 8)
  let result = bracket([medium, short, long])
  assert_eq(result.reference, 1)
  assert_eq(result.aligned, 3)
  assert_eq(result.ratios, [4.0, 1.0, 8.0])
  assert_eq(result.raw.meta.sample_format, 3)
  assert_eq(result.raw.meta.bits, 32)
  assert_eq(result.raw.meta.white, 1.0)
  assert_true(result.raw.meta.hints.noise_profile.is_empty())
  let single = [0.0, 0.0, 0.0]
  let hdr = [0.0, 0.0, 0.0]
  let count = [0, 0, 0]
  for y in 16..<176 {
    for x in 16..<240 {
      let truth = radiance(x, y, (y & 1) * 2 + (x & 1), 0).to_double()
      let i = y * 256 + x
      let a = short.samples[i].to_double() - 64.0
      let b = result.raw.data[i] * 4305.0
      let k = if x >= 180 + y / 8 {
        assert_true((a - b).abs() < 0.001)
        2
      } else if x >= 48 && x < 128 && y >= 80 && y < 120 {
        1
      } else {
        0
      }
      single[k] += (a - truth) * (a - truth)
      hdr[k] += (b - truth) * (b - truth)
      count[k] += 1
    }
  }
  for k, name in ["shadow", "motion", "highlight"] {
    let n = count[k].to_double()
    println(
      "bracket \{name} RMSE: \{(single[k]/n).sqrt()} -> \{(hdr[k]/n).sqrt()} DN",
    )
  }
  assert_true(hdr[0] * 4.0 < single[0])
  assert_true(hdr[1] <= single[1] * 1.0001)
  let bytes = result.dng(sensor(256, 192))
  let read = @dng.decode(bytes)
  assert_eq(read.to_le_bytes(), result.raw.to_le_bytes())
  assert_eq(read.meta.sample_format, 3)
  assert_eq(read.meta.white, 1.0)
  assert_eq(read.meta.black, [0.0, 0.0, 0.0, 0.0])
  assert_true(read.meta.hints.noise_profile.is_empty())
  let checks = @dng.verify_digests(bytes)
  assert_true(!checks.is_empty() && checks.all(d => d.matches))
}

///|
test "a bracket needs a usable long frame, valid exposure metadata and a short reference" {
  let a = exposure_photo(0, 0, 0, 1)
  let b = exposure_photo(1, 0, 0, 2)
  let missing = photo(2, 0, 0, shutter=0)
  let different = photo(3, 0, 0, shutter=2)
  different.samples.fill(4000)
  for bad in [[a], [a, a], [a, missing], [a, different]] {
    assert_true(
      (Ok(bracket(bad)) catch { e => Err(e) }) is Err(@dng.InvalidOption(_)),
    )
  }
  assert_true(
    (Ok(bracket([a, b], reference=1)) catch { e => Err(e) })
    is Err(@dng.InvalidOption(_)),
  )
  assert_eq(bracket([a, b, a], reference=2).reference, 2)
}

///|
test "an entirely saturated longer exposure adds no information" {
  let a = photo(0, 0, 0, shutter=1)
  let b = photo(1, 0, 0, shutter=2)
  a.samples.fill(3000)
  b.samples.fill(4369)
  assert_true(
    (Ok(bracket([a, b])) catch { e => Err(e) }) is Err(@dng.InvalidOption(_)),
  )
}

///|
test "clipped sites keep their own positions in full and partial 8x8 tiles" {
  let short = photo(0, 0, 0, w=13, h=11)
  let long = photo(1, 0, 0, w=13, h=11, shutter=2)
  for i in 0..<short.samples.length() {
    // Alternate saturated and usable sites, including the last pixel.
    let value = if i % 2 == 0 { 2153 } else { 400 + i * 5 }
    short.samples[i] = (64 + value).to_uint16()
    long.samples[i] = (64 + 2 * (value + 1)).min(4369).to_uint16()
  }
  let result = bracket([short, long])
  for i in 0..<short.samples.length() {
    let original = short.samples[i].to_double() - 64.0
    let change = result.raw.data[i] * 4305.0 - original
    if i % 2 == 0 {
      assert_true(change.abs() < 0.001)
    } else {
      assert_true(change > 0.7 && change < 0.9)
    }
  }
}
