// SPDX-License-Identifier: Apache-2.0
// This product includes Gain Map technology under license by Adobe.

///|
test "only scene highlights rise above the SDR rendition" {
  let map = GainMap::new(@edit.JpegWriter::new(5, 1), scale=1)
  for y in [-1.0, 0.0, 0.25, 1.0] {
    assert_eq(map.boost(y), 1.0)
  }
  assert_eq(map.boost(2.0), 2.0)
  assert_eq(map.boost(2.5), 2.5)
  assert_eq(map.boost(4.0), 3.25)
  assert_true(map.boost(1000.0) > 3.99 && map.boost(1000.0) < 4.0)
  let scene : Array[Float] = [
    -1.0F,
    0.0F,
    0.0F,
    0.9F,
    0.9F,
    0.9F,
    1.0F,
    1.0F,
    1.0F,
    2.0F,
    2.0F,
    2.0F,
    10.0F,
    10.0F,
    10.0F,
  ]
  let pixels = b"\xff".repeat(12) + b"\x00\x00\x00"
  assert_eq(map.strip(0, pixels, scene), b"\x00\x00\x00\x80\x00")
}

///|
test "partial gain blocks cover the last column and row in separate workers" {
  let writer = @edit.JpegWriter::new(5, 17, strip=16)
  let map = GainMap::new(writer)
  assert_eq((map.width, map.height), (2, 5))
  let dim = Array::make(5 * 16 * 3, 0.75F)
  let light = Array::make(5 * 3, 2.0F)
  let last = map.strip(1, b"\x00".repeat(9) + b"\xff".repeat(6), light)
  let first = map.strip(0, b"\xff".repeat(5 * 16 * 3), dim)
  assert_eq(first, b"\x00".repeat(8))
  assert_eq(last, b"\x80\x80")
  let full = GainMap::new(@edit.JpegWriter::new(5, 17))
  let sdr = b"\xff".repeat(5 * 16 * 3) + b"\x00".repeat(9) + b"\xff".repeat(6)
  assert_eq(first + last, full.strip(0, sdr, dim + light))
}

///|
test "downsampling averages light before dividing" {
  let map = GainMap::new(@edit.JpegWriter::new(2, 1))
  let scene = [1.0F, 1.0F, 1.0F, 2.0F, 2.0F, 2.0F]
  // One light on black. Both renditions have zero luminance at the dark pixel.
  assert_eq(map.strip(0, b"\x00\x00\x00\xff\xff\xff", scene), b"\x80")
  // Two equal SDR weights, so the boost is 1.5.
  assert_eq(map.strip(0, b"\xff".repeat(6), scene), b"\x4b")
}

///|
fn be32(data : Bytes, at : Int32) -> Int32 {
  (data[at].to_int() << 24) |
  (data[at + 1].to_int() << 16) |
  (data[at + 2].to_int() << 8) |
  data[at + 3].to_int()
}

///|
test "MPF and Google directory point to the entire secondary JPEG, even with Exif" {
  let writer = @edit.JpegWriter::new(17, 19, strip=16, subsampled=true)
  let gain = GainMap::new(writer, headroom=8.0)
  let raster = @edit.Raster::from_rgb8(17, 19, b"\xff".repeat(17 * 19 * 3))
  let scans = writer.encode(raster, 0) + writer.encode(raster, 1, y=16)
  for exif in [b"", b"II*\x00\x08\x00\x00\x00\x00\x00\x00\x00\x00\x00"] {
    let (head, tail) = gain.finish(scans.length(), b"\x00".repeat(25), exif~)
    let plain = writer.header(exif~)
    let size = head.length() + scans.length()
    let tiff = head.find(b"MPF\x00MM").unwrap() + 4
    let entries = tiff + be32(head, tiff + 42)
    // ImageIO needs the MPF index before the first quantization table.
    assert_eq(tiff - 8, head.find(iso_version).unwrap() + iso_version.length())
    let dqt = plain.find(b"\xff\xdb").unwrap()
    assert_eq(head[entries + 32:], plain[dqt:])
    assert_eq(be32(head, entries + 4), size)
    assert_eq(be32(head, entries + 8), 0)
    assert_eq(be32(head, entries + 20), tail.length())
    let second = tiff + be32(head, entries + 24)
    assert_eq(second, size)
    let file = head + scans + tail
    assert_eq(file[second:second + 2], b"\xff\xd8"[:])
    assert_true(
      head.find(@utf8.encode("Item:Length=\"\{tail.length()}\"")) is Some(_),
    )
    assert_true(head.find(b"ICC_PROFILE\x00\x01\x01") is Some(_))
    assert_eq(tail[:2], b"\xff\xd8"[:])
    assert_eq(tail[tail.length() - 2:], b"\xff\xd9"[:])
    let flags = tail.find(iso_version).unwrap() + iso_version.length()
    assert_eq(tail[flags].to_int(), 0x40)
    assert_eq(be32(tail, flags + 9), 3000000)
    assert_eq(be32(tail, flags + 13), 1000000)
    assert_eq(be32(tail, flags + 25), 3000000)
    assert_true(tail.find(b"hdrgm:GainMapMax=\"3") is Some(_))
  }
}

///|
test "reject invalid headroom, scale, strip data and incomplete maps" {
  let writer = @edit.JpegWriter::new(5, 1)
  let map = GainMap::new(writer)
  assert_true(
    (Some(GainMap::new(writer, headroom=1.0)) catch { _ => None }) is None,
  )
  assert_true((Some(GainMap::new(writer, scale=3)) catch { _ => None }) is None)
  assert_true((Some(map.strip(0, b"", [])) catch { _ => None }) is None)
  assert_true((Some(map.strip(1, b"", [])) catch { _ => None }) is None)
  assert_true((Some(map.finish(4, b"\x00")) catch { _ => None }) is None)
}

///|
test "the editor keeps sharpening margins out of both planes, even after reuse" {
  let photo = @edit.Photo::new(32, 16)
  let data = FixedArray::makei(32 * 16 * 3, i => {
    if i / 3 % 32 < 16 {
      0.25F
    } else {
      1.0F
    }
  })
  let scene = @edit.Scene::new(32, 16, data)
  let renderer = @edit.Renderer::new(
    photo,
    @edit.Analysis::new(scene, photo),
    scene,
    32,
    16,
  )
  let writer = @edit.JpegWriter::new(32, 16)
  let gain = GainMap::new(writer)
  let edits = { ..@edit.Edits::new(), exposure: 1.0, sharpen: 40.0, }
  let (scan, codes) = gain.render(0, renderer, edits)
  assert_eq(scan, writer.encode(renderer.render(edits), 0))
  assert_eq(codes.length(), 32)
  for i, code in codes {
    if i % 8 < 4 {
      assert_eq(code.to_int(), 0)
    } else {
      assert_true((code.to_int() - 128).abs() <= 1)
    }
  }
  let (_, dim) = gain.render(0, renderer, @edit.Edits::new())
  assert_eq(dim, b"\x00".repeat(32))
}

///|
test "streamed HDR bands preserve gain blocks at odd image edges" {
  let photo = @edit.Photo::new(19, 53)
  let pixels = FixedArray::makei(19 * 53 * 3, i => {
    Float::from_int(i % 37) / 12.0F
  })
  let scene = @edit.Scene::new(19, 53, pixels)
  let analysis = @edit.Analysis::new(scene, photo)
  let edits = @edit.Edits::new()
  fn band(top : Int32, rows : Int32) -> @edit.Renderer {
    @edit.Renderer::new(photo, analysis, scene, 19, rows, y=top.to_double())
  }
  let writer = @edit.JpegWriter::new(19, 53, strip=32)
  for scale in [1, 2, 4, 8] {
    let map = GainMap::new(writer, scale~)
    let (scan, codes) = map.render(1, band(32, 21), edits)
    let strip = writer.start_strip(1)
    let (a, first) = map.render_band(1, band(32, 16), edits)
    assert_true(strip.push(a).is_empty())
    let (b, last) = map.render_band(1, band(48, 5), edits)
    assert_eq(strip.push(b), scan)
    assert_eq(first + last, codes)
    assert_true(
      (Some(map.render_band(1, band(32, 5), edits)) catch { _ => None }) is None,
    )
  }
}
