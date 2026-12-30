// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
priv struct Levels {
  repeat : Array[Int32]
  base : Array[Double]
  horizontal : Array[Double]
  vertical : Array[Double]
  peak : Array[Double]
  white : Array[Double]
}

///|
// A column and row can coincide only within their respective phases.
// Taking three separate global maxima would invent a black level that
// need not occur anywhere in the active area (DNG 1.7.1, chapter 5).
fn phase_maxima(delta : Array[Double], period : Int32) -> Array[Double] {
  let peak = Array::make(period, 0.0)
  for i, value in delta {
    let phase = i % period
    if i < period || peak[phase] < value {
      peak[phase] = value
    }
  }
  peak
}

///|
fn Ifd::levels(
  self : Ifd,
  bits : Int32,
  planes : Int32,
  sample_format : Int32,
  active : Rect,
  issues : Array[CompatibilityIssue],
) -> Levels raise DngError {
  let repeat = if self.entries.contains(50713) {
    let (_, n, _) = self.field(50713, [3])
    // Some single-sample files encode the singleton pattern with one
    // SHORT. Require an explicit single BlackLevel to remove ambiguity.
    if n == 1 && planes == 1 && self.scalar(50713) == 1 {
      ignore(self.field(50714, [3, 4, 5], count=1))
      [1, 1]
    } else {
      self.ints(50713, 2)
    }
  } else {
    [1, 1]
  }
  let rows = repeat[0]
  let cols = repeat[1]
  guard rows > 0 && cols > 0 else { raise Invalid("zero BlackLevelRepeatDim") }
  guard rows <= 1_000_000 / cols / planes else {
    raise Unsupported("too many BlackLevel entries")
  }
  let count = rows * cols * planes
  let base = if self.entries.contains(50714) {
    // DNG pp. 27–28. Without repeat dimensions the default is one cell.
    // Like the SDK, ignore an extra pattern rather than guessing its shape.
    if !self.entries.contains(50713) &&
      self.entry_count(self.entries[50714]) > count.to_uint64() {
      ignore(self.field(50714, [3, 4, 5]))
      issues.push({
        field: "BlackLevel",
        message: "extra entries without BlackLevelRepeatDim, assuming zero",
      })
      Array::make(count, 0.0)
    } else {
      self.numbers(50714, count, [3, 4, 5], recover=("BlackLevel", issues))
    }
  } else {
    Array::make(count, 0.0)
  }
  let horizontal = self.numbers(
    50715,
    active.width,
    [10],
    recover=("BlackLevelDeltaH", issues),
  )
  let vertical = self.numbers(
    50716,
    active.height,
    [10],
    recover=("BlackLevelDeltaV", issues),
  )
  let h = phase_maxima(horizontal, cols)
  let v = phase_maxima(vertical, rows)
  let peak = Array::makei(planes, c => base[c] + h[0] + v[0])
  for row in 0..<rows.min(active.height) {
    for col in 0..<cols.min(active.width) {
      let offset = (row * cols + col) * planes
      for c in 0..<planes {
        peak[c] = peak[c].max(base[offset + c] + h[col] + v[row])
      }
    }
  }
  let max_code = (0xffff_ffffU >> (32 - bits)).to_double()
  let white = self.numbers(
    50717,
    planes,
    [3, 4],
    default=Array::make(planes, if sample_format == 3 { 1.0 } else { max_code }),
  )
  for c, w in white {
    guard w > 0.0 &&
      peak[c] < w &&
      (sample_format == 3 || w <= max_code.max(65535.0)) else {
      raise Invalid("invalid WhiteLevel or BlackLevel")
    }
  }
  let expanded = if rows <= 2 && cols <= 2 {
    Array::makei(4 * planes, i => {
      let cell = i / planes
      base[(cell / 2 % rows * cols + cell % cols) * planes + i % planes]
    })
  } else {
    base
  }
  { repeat, base: expanded, horizontal, vertical, peak, white, }
}

///|
// The parser expands 1x1, 1x2 and 2x1 black patterns to a complete 2x2
// cell. Row or column deltas still require the full site coordinates.
fn Metadata::cell_black(self : Metadata) -> Bool {
  self.black_repeat_dim[0] <= 2 &&
  self.black_repeat_dim[1] <= 2 &&
  self.black_delta_h.is_empty() &&
  self.black_delta_v.is_empty()
}

///|
fn RawImage::cell_levels(self : RawImage) -> Bool {
  self.table.length() == 0 && self.meta.cell_black()
}

///|
#inline
fn normalize_site(value : Double, black : Double, scale : Double) -> Double {
  ((value - black) * scale).clamp(min=0.0, max=1.0)
}

///|
fn Metadata::black_level(
  self : Metadata,
  x : Int32,
  y : Int32,
  sample : Int32,
) -> Double {
  let rows = self.black_repeat_dim[0]
  let cols = self.black_repeat_dim[1]
  let cell = if rows <= 2 && cols <= 2 {
    (y & 1) * 2 + (x & 1)
  } else {
    y % rows * cols + x % cols
  }
  let mut value = self.black[cell * self.samples_per_pixel + sample]
  if !self.black_delta_h.is_empty() {
    value += self.black_delta_h[x]
  }
  if !self.black_delta_v.is_empty() {
    value += self.black_delta_v[y]
  }
  value
}

///|
/// Return the black level in sample units, including horizontal and vertical
/// deltas. Returns None if the active-area coordinates or zero-based sample
/// index are out of range.
///
/// ```mbt check
/// test {
///   let meta = @moondng.inspect_dng(example_dng())
///   assert_eq(meta.black_at(1, 0, sample=0), Some(0.0))
/// }
/// ```
pub fn Metadata::black_at(
  self : Metadata,
  x : Int32,
  y : Int32,
  sample~ : Int32 = 0,
) -> Double? {
  guard x >= 0 &&
    x < self.active.width &&
    y >= 0 &&
    y < self.active.height &&
    sample >= 0 &&
    sample < self.samples_per_pixel else {
    return None
  }
  Some(self.black_level(x, y, sample))
}

///|
// A whole row shares two black levels. For uncorrected mosaics the
// factors also include white balance. For OpcodeList2 the caller uses
// unity so each opcode still sees the original normalized sensor values.
fn Metadata::load_cells(
  meta : Metadata,
  samples : Samples,
  area : Rect,
  values : FixedArray[Double],
  factors : Array[Double],
) -> Unit {
  let width = area.width
  let height = area.height
  let scale = 1.0 / (meta.white_levels[0] - meta.black_max[0])
  let black = meta.black
  let first = meta.active.x + area.x
  for j in 0..<height {
    let y = area.y + j
    let src = (meta.active.y + y) * meta.width + first
    let dst = j * width
    let phase = (y & 1) * 2
    let a = phase + (area.x & 1)
    let b = a ^ 1
    let black0 = black[a]
    let black1 = black[b]
    let gain0 = factors[a]
    let gain1 = factors[b]
    for i = 0; i < width - 1; i = i + 2 {
      values[dst + i] = normalize_site(
          samples[src + i].to_double(),
          black0,
          scale,
        ) *
        gain0
      values[dst + i + 1] = normalize_site(
          samples[src + i + 1].to_double(),
          black1,
          scale,
        ) *
        gain1
    }
    if (width & 1) != 0 {
      values[dst + width - 1] = normalize_site(
          samples[src + width - 1].to_double(),
          black0,
          scale,
        ) *
        gain0
    }
  }
}
