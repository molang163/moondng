// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Fold linearization and the 2x2 black pattern into per-site tables. The
// range for each plane uses the peak black level, as in a stage-2 decode.
fn linear_tables(
  m : @dng.Metadata,
  file : Container,
) -> Array[FixedArray[UInt16]] raise @dng.DngError {
  let linear = match file.raw.fields.get(50712) {
    // Some ProRAW files have a zero-count SHORT instead of omitting 50712.
    Some(Field(3, n, v)) =>
      FixedArray::makei(n, i => {
        let p = 2 * i
        let lo = if file.le { p } else { p + 1 }
        let hi = if file.le { p + 1 } else { p }
        (v[lo].to_int() | (v[hi].to_int() << 8)).to_uint16()
      })
    None => FixedArray::make(0, (0).to_uint16())
    _ => raise @dng.Unsupported("invalid linearization table")
  }
  m.black.mapi((index, black) => {
    let c = index % m.samples_per_pixel
    let scale = 65535.0 / (m.white_levels[c] - m.black_max[c])
    FixedArray::makei(65536, code => {
      let value = if linear.length() == 0 {
        code
      } else {
        linear[code.min(linear.length() - 1)].to_int()
      }
      let x = (value.to_double() - black) * scale
      (x.clamp(min=0.0, max=65535.0) + 0.5).to_int().to_uint16()
    })
  })
}

///|
// Spend most of the precision on populated tones. Limit the clip to
// 0.001% at each end and keep a nonempty range even for a uniform image.
fn tone_range(bins : FixedArray[Int32], limit : Int32) -> (Int32, Int32) {
  let mut lo = 0
  let mut hi = 65535
  let mut left = limit
  while hi > 255 && bins[hi] <= left {
    left -= bins[hi]
    hi -= 1
  }
  left = limit
  while lo < hi - 255 && bins[lo] <= left {
    left -= bins[lo]
    lo += 1
  }
  (lo, hi)
}

///|
// On linear RGB, use the part of the scene curve actually occupied by
// the brightest channel. Solving t*(1+15*t*t)/16 = span avoids stretching
// shadows twice in underexposed scenes. Keep one curve for all channels.
fn scene_weight(ranges : Array[(Int32, Int32)]) -> Double {
  if ranges.length() == 1 {
    return 15.0
  }
  let mut width = 0
  for range in ranges {
    let (lo, hi) = range
    width = width.max(hi - lo)
  }
  let span = width.to_double() / 65535.0
  let mut t = 1.0
  for _ in 0..<8 {
    let w = 15.0 * t * t
    t -= (t * (1.0 + w) - 16.0 * span) / (1.0 + 3.0 * w)
  }
  // Keep at least one eighth of the linear slope on RGB. This limits
  // amplification of colour errors by the inverse curve near white.
  (15.0 * t * t).min(7.0)
}

///|
// Invert the scene curve by locating its half-code boundaries. This is
// monotonic, and avoids a cubic root per pixel or a fitted approximation.
fn scene_curve(lo : Int32, hi : Int32, weight : Double) -> FixedArray[UInt16] {
  let table = FixedArray::make(65536, (65535).to_uint16())
  let scale = (hi - lo).to_double() / (1.0 + weight)
  let mut value = 0
  for code in 0..<65535 {
    let x = (code.to_double() + 0.5) / 65535.0
    let end = (scale * x * (1.0 + weight * x * x)).to_int() + lo
    while value <= end {
      table[value] = code.to_uint16()
      value += 1
    }
  }
  table
}

///|
fn compand(
  reader : @dng.RawRows,
  tables : Array[FixedArray[UInt16]],
  rows~ : (Int32) -> Unit,
) -> Array[(Int32, Int32)] raise @dng.DngError {
  let m = reader.meta
  let area = m.active
  let planes = m.samples_per_pixel
  let bins = Array::makei(planes, _ => FixedArray::make(65536, 0))
  let pitch = m.width * planes
  reader.scan((top, data) => {
    guard data is U16(src) else {
      raise @dng.InvalidOption("lossy JPEG XL needs integer samples")
    }
    let last = (top + src.length() / pitch).min(area.y + area.height)
    for y in top.max(area.y)..<last {
      let row = ((y - area.y) & 1) * 2
      let mut i = (y - top) * pitch + area.x * planes
      for x in 0..<area.width {
        let cell = (row + (x & 1)) * planes
        for c in 0..<planes {
          let code = tables[cell + c][src[i].to_int()].to_int()
          bins[c][code] += 1
          i += 1
        }
      }
    }
    rows(top + src.length() / pitch)
  })
  let pixels = area.width.to_int64() * area.height.to_int64()
  let limit = ((pixels + 50000L) / 100000L).to_int()
  let ranges = bins.map(hist => tone_range(hist, limit))
  let weight = scene_weight(ranges)
  for plane, range in ranges {
    let (lo, hi) = range
    let curve = scene_curve(lo, hi, weight)
    for cell in 0..<4 {
      let table = tables[cell * planes + plane]
      for i in 0..<table.length() {
        table[i] = curve[table[i].to_int()]
      }
    }
  }
  ranges
}

///|
// OpcodeList2 is always big-endian. Restore linear light before applying
// the original lens corrections, preserving unknown opcodes byte for byte.
fn restore_curve(
  area : @dng.Rect,
  ranges : Array[(Int32, Int32)],
  old : @dng.TiffValue?,
) -> @dng.TiffValue raise @dng.DngError {
  let (count, tail) = match old {
    None => (0, b""[:])
    Some(Field(7, n, v)) if n >= 4 => {
      let mut count = 0
      for i in 0..<4 {
        count = (count << 8) | v[i].to_int()
      }
      (count, v[4:])
    }
    _ => raise @dng.Unsupported("invalid OpcodeList2")
  }
  let out = @buffer.Buffer()
  out.write_int_be(count + ranges.length())
  let weight = scene_weight(ranges)
  for plane, range in ranges {
    let (lo, hi) = range
    let span = (hi - lo).to_double() / 65535.0
    for
      word in [
        8,
        0x01030000,
        0,
        68,
        0,
        0,
        area.height,
        area.width,
        plane,
        1,
        1,
        1,
        3,
      ] {
      out.write_int_be(word)
    }
    out.write_double_be(lo.to_double() / 65535.0)
    out.write_double_be(span / (1.0 + weight))
    out.write_double_be(0.0)
    out.write_double_be(weight * span / (1.0 + weight))
  }
  out.write_bytesview(tail)
  let data = out.to_bytes()
  Field(7, data.length(), data[:])
}
