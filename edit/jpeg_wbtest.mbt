// SPDX-License-Identifier: Apache-2.0

///|
// A small baseline decoder written from ITU-T T.81. It takes every table from
// the file, so a wrong table in the encoder shows up as a wrong picture.
priv struct Reader {
  data : Bytes
  mut at : Int32
  mut bits : Int32
  mut count : Int32
}

///|
fn Reader::word(self : Reader, at : Int32) -> Int32 {
  (self.data[at].to_int() << 8) | self.data[at + 1].to_int()
}

///|
fn Reader::bit(self : Reader) -> Int32 {
  if self.count == 0 {
    self.bits = self.data[self.at].to_int()
    self.at += if self.bits == 255 {
      // Only a stuffed zero may follow inside a strip.
      guard self.data[self.at + 1] == 0 else { abort("marker in the scan") }
      2
    } else {
      1
    }
    self.count = 8
  }
  self.count -= 1
  (self.bits >> self.count) & 1
}

///|
/// A signed value of `size` bits (F.2.2.1).
fn Reader::signed(self : Reader, size : Int32) -> Int32 {
  let mut v = 0
  for _ in 0..<size {
    v = (v << 1) | self.bit()
  }
  if size > 0 && v < 1 << (size - 1) {
    v - (1 << size) + 1
  } else {
    v
  }
}

///|
/// Symbols by code length and code (C.2).
fn Reader::symbol(self : Reader, table : Map[(Int32, Int32), Int32]) -> Int32 {
  let mut code = 0
  for size in 1..<17 {
    code = (code << 1) | self.bit()
    if table.get((size, code)) is Some(v) {
      return v
    }
  }
  abort("unknown code")
}

///|
/// Decode to RGB values, three per pixel.
fn decode_jpeg(data : Bytes) -> (Int32, Int32, FixedArray[Double]) {
  let r = { data, at: 2, bits: 0, count: 0, }
  let quant : Map[Int32, Array[Int32]] = Map([])
  let codes : Map[Int32, Map[(Int32, Int32), Int32]] = Map([])
  let mut width = 0
  let mut height = 0
  let mut interval = 0
  let mut double = false
  let mut gray = false
  while r.word(r.at) != 0xffda {
    let marker = r.word(r.at)
    let size = r.word(r.at + 2)
    let p = r.at + 4
    match marker {
      0xffdb =>
        quant[data[p].to_int()] = Array::makei(64, i => data[p + 1 + i].to_int())
      0xffc0 => {
        height = r.word(p + 1)
        width = r.word(p + 3)
        gray = data[p + 5] == 1
        double = data[p + 7] == b'\x22'
      }
      0xffc4 => {
        let table : Map[(Int32, Int32), Int32] = Map([])
        let mut code = 0
        let mut k = p + 17
        for length in 1..<17 {
          for _ in 0..<data[p + length].to_int() {
            table[(length, code)] = data[k].to_int()
            code += 1
            k += 1
          }
          code = code << 1
        }
        codes[data[p].to_int()] = table
      }
      0xffdd => interval = r.word(p)
      _ => ()
    }
    r.at += 2 + size
  }
  r.at += 2 + r.word(r.at + 2)
  let side = if double { 16 } else { 8 }
  let across = (width + side - 1) / side
  let down = (height + side - 1) / side
  let stride = across * side
  let planes = Array::makei(3, _ => FixedArray::make(stride * down * side, 0.0))
  let last = [0, 0, 0]
  for mcu in 0..<(across * down) {
    if interval > 0 && mcu > 0 && mcu % interval == 0 {
      assert_marker(r, 0xffd0 + (mcu / interval - 1) % 8)
      last.fill(0)
    }
    let parts = if gray {
      [(0, 0, 0)]
    } else if double {
      [(0, 0, 0), (0, 8, 0), (0, 0, 8), (0, 8, 8), (1, 0, 0), (2, 0, 0)]
    } else {
      [(0, 0, 0), (1, 0, 0), (2, 0, 0)]
    }
    for part in parts {
      let (c, u, v) = part
      let q = quant[c.min(1)]
      let block = FixedArray::make(64, 0.0)
      last[c] += r.signed(r.symbol(codes[c.min(1)]))
      block[0] = (last[c] * q[0]).to_double()
      let mut k = 1
      while k < 64 {
        let symbol = r.symbol(codes[16 + c.min(1)])
        let size = symbol & 15
        if symbol == 0 {
          break
        }
        k += symbol >> 4
        if size > 0 {
          block[zigzag[k]] = (r.signed(size) * q[k]).to_double()
        }
        k += 1
      }
      let scale = if double && c > 0 { 2 } else { 1 }
      for y in 0..<8 {
        for x in 0..<8 {
          let value = inverse(block, x, y)
          for j in 0..<scale {
            for i in 0..<scale {
              let px = mcu % across * side + u + x * scale + i
              let py = mcu / across * side + v + y * scale + j
              planes[c][py * stride + px] = value
            }
          }
        }
      }
    }
  }
  assert_marker(r, 0xffd9)
  let rgb = FixedArray::make(width * height * 3, 0.0)
  for y in 0..<height {
    for x in 0..<width {
      let p = y * stride + x
      let light = planes[0][p] + 128.0
      let blue = planes[1][p]
      let red = planes[2][p]
      let i = (y * width + x) * 3
      rgb[i] = light + 1.402 * red
      rgb[i + 1] = light - 0.344136 * blue - 0.714136 * red
      rgb[i + 2] = light + 1.772 * blue
    }
  }
  (width, height, rgb)
}

///|
fn assert_marker(r : Reader, marker : Int32) -> Unit {
  guard r.word(r.at) == marker else { abort("wrong marker") }
  r.at += 2
  r.count = 0
}

///|
/// One pixel of the inverse transform (A.3.3).
fn inverse(block : FixedArray[Double], x : Int32, y : Int32) -> Double {
  let mut sum = 0.0
  for v in 0..<8 {
    for u in 0..<8 {
      if block[v * 8 + u] != 0.0 {
        let cu = if u == 0 { 0.5.sqrt() } else { 1.0 }
        let cv = if v == 0 { 0.5.sqrt() } else { 1.0 }
        sum += 0.25 *
          cu *
          cv *
          block[v * 8 + u] *
          @math.cos((2 * x + 1).to_double() * u.to_double() * @math.PI / 16.0) *
          @math.cos((2 * y + 1).to_double() * v.to_double() * @math.PI / 16.0)
      }
    }
  }
  sum
}

///|
/// Smooth colors with some texture.
fn sample_picture(width : Int32, height : Int32) -> Raster {
  {
    width,
    height,
    margin: 0,
    data: FixedArray::makei(width * height * 3, i => {
      let x = (i / 3 % width).to_double()
      let y = (i / 3 / width).to_double()
      let wave = match i % 3 {
        0 => @math.sin(x * 0.11 + y * 0.05)
        1 => @math.cos(x * 0.07 - y * 0.09)
        _ => @math.sin(y * 0.13)
      }
      let grain = (i * 7919 % 23).to_double() / 23.0 - 0.5
      Float::from_double(0.5 + 0.38 * wave + 0.03 * grain)
    }),
  }
}

///|
fn error_after(
  picture : Raster,
  quality : Int32,
  subsampled : Bool,
  strip : Int32,
) -> Double {
  let writer = JpegWriter::new(
    picture.width,
    picture.height,
    quality~,
    subsampled~,
    strip~,
  )
  let parts = [writer.header()]
  for i in 0..<writer.strips() {
    parts.push(writer.encode(picture, i, y=i * writer.strip))
  }
  let file = Bytes::from_array(
    parts.iter().flat_map(part => part.iter()).to_array(),
  )
  let (width, height, rgb) = decode_jpeg(file)
  assert_eq((width, height), (picture.width, picture.height)) catch {
    _ => abort("wrong size")
  }
  let mut sum = 0.0
  for i, v in rgb {
    let d = v - picture.data[i].to_double() * 255.0
    sum += d * d
  }
  (sum / rgb.length().to_double()).sqrt()
}

///|
test "written pictures decode to what was encoded" {
  // With the same settings libjpeg loses 2.1, 0.8, 4.7, 5.8 and 4.2 levels
  // on these pictures, whose grain is finer than halved color can keep.
  let picture = sample_picture(75, 61)
  assert_true(error_after(picture, 95, false, 16) < 2.1)
  assert_true(error_after(picture, 100, false, 64) < 0.6)
  assert_true(error_after(picture, 92, true, 16) < 4.8)
  assert_true(error_after(picture, 60, true, 32) < 5.9)
  // A picture smaller than one block.
  assert_true(error_after(sample_picture(3, 5), 95, true, 16) < 4.5)
}

///|
test "small JPEG bands retain predictors, padding and restart boundaries" {
  let raster = sample_picture(73, 101)
  for subsampled in [false, true] {
    let writer = JpegWriter::new(69, 97, subsampled~, strip=48)
    for i in 0..<writer.strips() {
      let start = 2 + i * writer.strip
      let full = writer.encode(raster, i, x=3, y=start)
      let strip = writer.start_strip(i)
      let height = (writer.height - i * writer.strip).min(writer.strip)
      for offset = 0; offset < height; offset = offset + 16 {
        let rows = (height - offset).min(16)
        let part = strip.push(raster, x=3, y=start + offset, rows~)
        assert_eq(part, if offset + rows == height { full } else { b"" })
      }
    }
  }
}

///|
test "a strip does not depend on the pixels around it" {
  // Offset in both axes, with an incomplete last row and column of MCUs.
  let whole = sample_picture(51, 43)
  let stride = 37 * 3
  let part : Raster = {
    width: 37,
    height: 11,
    margin: 0,
    data: FixedArray::makei(stride * 11, i => {
      whole.data[whole.index(5, 21 + i / stride) + i % stride]
    }),
  }
  for subsampled in [false, true] {
    let writer = JpegWriter::new(37, 27, quality=90, subsampled~, strip=16)
    assert_eq(writer.encode(whole, 1, x=5, y=21), writer.encode(part, 1))
  }
}

///|
test "a long AC code cannot discard pending bits or escape a marker" {
  let bits = BitSink::new(64)
  let separate = BitSink::new(64)
  // Seven pending bits, sixteen prefix bits and ten amplitude bits exceed
  // one word. Include positive and negative values, and a stuffed byte.
  let code = ac_luma_codes[0xfa]
  assert_eq(code & 31, 16)
  for value in [1023, -1023] {
    for out in [bits, separate] {
      out.put(0x7f, 7)
    }
    bits.coefficient(code, value, 10)
    separate.put(code >> 5, 16)
    separate.put(if value > 0 { 1023 } else { 0 }, 10)
  }
  let body = separate.finish()
  let strip = bits.finish(marker=0xd9)
  assert_eq(strip[:body.length()].to_owned(), body)
  assert_eq(strip[body.length():].to_owned(), b"\xff\xd9")
}

///|
test "the Exif block points to its values" {
  let caption = {
    make: "Leica",
    model: "M11",
    lens_make: "",
    lens_model: "Summilux 1:1.4/35",
    date: "2026:12:25 18:30:00",
    offset: "+08:00",
    artist: "",
    copyright: "",
    exposure_time: 0.0005,
    f_number: 1.8,
    iso: 200,
    focal_length: 35.0,
    focal_length_35mm: 0,
  }
  let mut data = caption.exif(6000, 4000)
  fn word(at : Int32) -> Int32 {
    data[at].to_int() | (data[at + 1].to_int() << 8)
  }

  fn long(at : Int32) -> Int32 {
    word(at) | (word(at + 2) << 16)
  }

  // Tag, type, count and value position of every entry.
  fn entries(start : Int32) -> Map[Int32, (Int32, Int32, Int32)] {
    let list : Map[Int32, (Int32, Int32, Int32)] = Map([])
    let mut last = 0
    for i in 0..<word(start) {
      let at = start + 2 + 12 * i
      guard word(at) > last else { abort("tags out of order") }
      last = word(at)
      list[last] = (word(at + 2), long(at + 4), at + 8)
    }
    list
  }

  fn text(entry : (Int32, Int32, Int32)) -> String {
    let at = if entry.1 <= 4 { entry.2 } else { long(entry.2) }
    @utf8.decode_lossy(data[at:at + entry.1 - 1])
  }

  fn scalar(entry : (Int32, Int32, Int32)) -> (Int32, Int32, Int32) {
    (entry.0, entry.1, long(entry.2))
  }

  assert_eq(data[:8], b"II*\x00\x08\x00\x00\x00"[:])
  let main = entries(8)
  assert_eq(text(main[0x0110]), "M11")
  let shot = entries(long(main[0x8769].2))
  assert_eq(text(shot[0xa434]), "Summilux 1:1.4/35")
  let time = long(shot[0x829a].2)
  assert_eq((long(time), long(time + 4)), (1, 2000))
  let stop = long(shot[0x829d].2)
  assert_eq((long(stop), long(stop + 4)), (18, 10))
  assert_eq(long(shot[0xa002].2), 6000)
  assert_false(shot.contains(0xa433))
  assert_eq(scalar(shot[0x8827]), (3, 1, 200))
  assert_false(shot.contains(0x8830))
  assert_false(shot.contains(0x8833))
  for iso in [65536, 102400, 204800] {
    data = { ..caption, iso, }.exif(6000, 4000)
    let high = entries(long(entries(8)[0x8769].2))
    assert_eq(scalar(high[0x8827]), (3, 1, 65535))
    assert_eq(scalar(high[0x8830]), (3, 1, 3))
    assert_eq(scalar(high[0x8833]), (4, 1, iso))
    assert_false(high.contains(0x8831))
    assert_false(high.contains(0x8832))
  }
  for
    (tag, kind, value) in [
      (0x8831, 1, 102400U),
      (0x8832, 2, 204800U),
      (0x8833, 3, 65535U),
      (0x8833, 3, 3000000000U),
    ] {
    data = caption.exif(6000, 4000, sensitivity=(tag, value))
    let high = entries(long(entries(8)[0x8769].2))
    assert_eq(scalar(high[0x8827]), (3, 1, 65535))
    assert_eq(scalar(high[0x8830]), (3, 1, kind))
    assert_eq(scalar(high[tag]), (4, 1, value.reinterpret_as_int()))
  }
}

///|
test "the restart interval fits its JPEG marker even on wide panoramas" {
  for width in [6000, 16384, 50000, 65535] {
    for subsampled in [false, true] {
      let writer = JpegWriter::new(width, 800, subsampled~)
      let side = if subsampled { 16 } else { 8 }
      let interval = (width + side - 1) / side * (writer.strip / side)
      let header = writer.header()
      let reader = { data: header, at: 2, bits: 0, count: 0, }
      while reader.word(reader.at) != 0xffdd {
        reader.at += 2 + reader.word(reader.at + 2)
      }
      assert_eq(reader.word(reader.at + 4), interval)
      assert_true(writer.strip > 0 && writer.strip % 16 == 0)
    }
  }
}

///|
test "8-bit RGB strips round trip and grayscale blocks pad their last sample" {
  let pixels = Bytes::makei(17 * 13, i => (i * 53 % 256).to_byte())
  let rgb = Bytes::makei(17 * 13 * 3, i => pixels[i / 3])
  assert_eq(Raster::from_rgb8(17, 13, rgb).bytes(), rgb)
  let (w, h, decoded) = decode_jpeg(jpeg_gray(17, 13, pixels, quality=100))
  assert_eq((w, h), (17, 13))
  for i in 0..<decoded.length() {
    assert_true((decoded[i] - rgb[i].to_int().to_double()).abs() < 2.0)
  }
  let (_, _, black) = decode_jpeg(jpeg_gray(1, 1, b"\x00"))
  assert_true(black[0].abs() < 0.5)
}

///|
test "three-component gray keeps the same luma across strip boundaries" {
  let pixels = Bytes::makei(9 * 259, i => (i * 37 % 256).to_byte())
  let (_, _, gray) = decode_jpeg(jpeg_gray(9, 259, pixels))
  let file = jpeg_gray(9, 259, pixels, rgb=true)
  let frame = file.find(b"\xff\xc0").unwrap()
  assert_eq(file[frame + 9], b'\x03')
  let (w, h, rgb) = decode_jpeg(file)
  assert_eq((w, h), (9, 259))
  for i, v in rgb {
    assert_eq(v, gray[i])
  }
}

///|
test "an exact strip boundary does not add an empty JPEG strip" {
  for (height, count) in [(31, 2), (32, 2), (33, 3)] {
    assert_eq(JpegWriter::new(16, height, strip=16).strips(), count)
  }
}
