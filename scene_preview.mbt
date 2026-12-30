// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Edges in the active sensor. When mirrored, the *first* sensor block
// can be short. Subdivide in display order before mapping back to RAW.
#valtype
priv struct BinSpan {
  start : Int32
  end : Int32
}

///|
fn bin_spans(
  origin : Int32,
  length : Int32,
  step : Int32,
  reverse : Bool,
) -> FixedArray[BinSpan] {
  FixedArray::makei((length - 1) / step + 1, i => {
    let a = i * step
    let b = a + step.min(length - a)
    if reverse {
      { start: origin + length - b, end: origin + length - a, }
    } else {
      { start: origin + a, end: origin + b, }
    }
  })
}

///|
// The two greens in a Bayer cell are samples of the same camera channel.
// Subtract each site's own black level and apply gain maps before merging.
fn LinearSource::bin(
  self : LinearSource,
  tile : SceneTile,
  layout : Layout,
  area : Rect,
  left : Int32,
  top : Int32,
  output : OutputTransform,
) -> Unit raise DngError {
  let meta = self.raw.meta
  let preview = self.raw.preview_gain()
  let cols = bin_spans(left, area.width, tile.step, layout.step_x < 0)
  let rows = bin_spans(top, area.height, tile.step, layout.step_y < 0)
  let transpose = meta.orientation >= 5
  // An interleaved LinearRaw with the same black level at every site of
  // each plane can reuse one calibration per code. Small windows cost
  // less to sample directly than to fill all three tables.
  if meta.bayer == NoCFA &&
    area.width * area.height >= 65536 &&
    self.raw.data is U16(samples) &&
    self.uniform_corrections() &&
    meta.uniform_rgb_black() {
    self.bin_codes(samples, tile, cols, rows, output, preview)
    return
  }
  let sums = FixedArray::make(3, 0.0)
  let counts = FixedArray::make(3, 0)
  let cells = if self.cell_levels &&
    meta.samples_per_pixel == 1 &&
    (
      self.ops.is_empty() ||
      (tile.step <= 64 && self.ops.all(op => op is Multiply(_)))
    ) &&
    self.raw.data is U16(samples) {
    Some(samples)
  } else {
    None
  }
  // Map interpolation needs the original sensor coordinates. Reuse one
  // band of complete bins, including the short end of a mirrored crop.
  let batch = (64 / tile.step).max(1)
  let values = if cells is Some(_) && !self.ops.is_empty() {
    FixedArray::make(area.width * area.height.min(64), 0.0)
  } else {
    []
  }
  let mut first = 0
  let pattern = meta.cfa_pattern
  let scale = self.scales[0]
  for j, ys in rows {
    if !values.is_empty() && j % batch == 0 && cells is Some(samples) {
      let last = rows[(j + batch - 1).min(rows.length() - 1)]
      first = ys.start.min(last.start)
      let region = Rect::{
        x: left,
        y: first,
        width: area.width,
        height: ys.end.max(last.end) - first,
      }
      meta.load_cells(samples, region, values, [1.0, 1.0, 1.0, 1.0])
      for op in self.ops {
        if op is Multiply(map) {
          map.apply(values, meta.active.width, meta.active.height, region~)
        }
      }
    }
    for i, xs in cols {
      let k = 3 *
        (if transpose { i * tile.width + j } else { j * tile.width + i })
      if meta.bayer == NoCFA {
        for y in ys.start..<ys.end {
          for x in xs.start..<xs.end {
            let RGB(r, g, b) = self.pixel(x, y)
            let RGB(r, g, b) = output.camera_value(
              r / preview,
              g / preview,
              b / preview,
              0.0,
            )
            tile.data[k] += Float::from_double(r)
            tile.data[k + 1] += Float::from_double(g)
            tile.data[k + 2] += Float::from_double(b)
          }
        }
        let n = Float::from_int((xs.end - xs.start) * (ys.end - ys.start))
        for c in 0..<3 {
          tile.data[k + c] /= n
        }
        continue
      }
      for c in 0..<3 {
        sums[c] = 0.0
        counts[c] = 0
      }
      if cells is Some(samples) {
        // Two adjacent Bayer sites always belong to different channels.
        // Accumulate pairs in sensor order so that neither green shifts.
        let width = xs.end - xs.start
        let pairs = width / 2
        let extra = width & 1
        for y in ys.start..<ys.end {
          let phase = (y & 1) * 2 + (xs.start & 1)
          let a = pattern[phase]
          let b = pattern[phase ^ 1]
          let mut u = sums[a]
          let mut v = sums[b]
          if values.is_empty() {
            let pos = (y + meta.active.y) * meta.width +
              meta.active.x +
              xs.start
            let black_a = meta.black[phase]
            let black_b = meta.black[phase ^ 1]
            for p in 0..<pairs {
              let k = pos + p * 2
              u += normalize_site(samples[k].to_double(), black_a, scale)
              v += normalize_site(samples[k + 1].to_double(), black_b, scale)
            }
            if extra != 0 {
              u += normalize_site(
                samples[pos + width - 1].to_double(),
                black_a,
                scale,
              )
            }
          } else {
            let pos = (y - first) * area.width + xs.start - left
            for p in 0..<pairs {
              let k = pos + p * 2
              u += values[k]
              v += values[k + 1]
            }
            if extra != 0 {
              u += values[pos + width - 1]
            }
          }
          sums[a] = u
          sums[b] = v
          counts[a] += pairs + extra
          counts[b] += pairs
        }
      } else {
        for y in ys.start..<ys.end {
          for x in xs.start..<xs.end {
            let c = pattern[(y & 1) * 2 + (x & 1)]
            sums[c] += self.channel(x, y, 0)
            counts[c] += 1
          }
        }
      }
      if xs.end - xs.start == 1 || ys.end - ys.start == 1 {
        // Only missing channels use neighbors. For a single row/column
        // use both sides where possible, even outside the requested crop.
        for c in 0..<3 {
          if counts[c] != 0 {
            continue
          }
          let dx = if xs.end - xs.start == 1 { 1 } else { 0 }
          let dy = if ys.end - ys.start == 1 { 1 } else { 0 }
          for
            y in (ys.start - dy).max(0)..<(ys.end + dy).min(meta.active.height) {
            for
              x in (xs.start - dx).max(0)..<(xs.end + dx).min(meta.active.width) {
              if meta.bayer.channel(x, y) == c {
                sums[c] += self.channel(x, y, 0)
                counts[c] += 1
              }
            }
          }
        }
      }
      let RGB(r, g, b) = output.camera_value(
        sums[0] / counts[0].to_double() * output.gains[0] / preview,
        sums[1] / counts[1].to_double() * output.gains[1] / preview,
        sums[2] / counts[2].to_double() * output.gains[2] / preview,
        0.0,
      )
      tile.data[k] = Float::from_double(r)
      tile.data[k + 1] = Float::from_double(g)
      tile.data[k + 2] = Float::from_double(b)
    }
  }
}

///|
// Some phones declare a 2×2 pattern even when each channel's four
// entries are identical. Row and column deltas still need site coordinates.
fn Metadata::uniform_rgb_black(self : Metadata) -> Bool {
  if !self.black_delta_h.is_empty() || !self.black_delta_v.is_empty() {
    return false
  }
  for i in 3..<self.black.length() {
    if self.black[i] != self.black[i % 3] {
      return false
    }
  }
  true
}

///|
fn LinearSource::bin_codes(
  self : LinearSource,
  samples : Samples,
  tile : SceneTile,
  cols : FixedArray[BinSpan],
  rows : FixedArray[BinSpan],
  output : OutputTransform,
  preview : Double,
) -> Unit {
  let m = self.raw.meta
  let red = FixedArray::make(65536, 0.0F)
  let green = FixedArray::make(65536, 0.0F)
  let blue = FixedArray::make(65536, 0.0F)
  for i in 0..<65536 {
    // Fold LinearizationTable into the calibration, including its last
    // entry for codes beyond the end of a short table.
    let v = self.raw.linear_code(i.to_double())
    let r = normalize_site(v, m.black[0], self.scales[0])
    let g = normalize_site(v, m.black[1], self.scales[1])
    let b = normalize_site(v, m.black[2], self.scales[2])
    let RGB(r, g, b) = correct_rgb(
      self.ops,
      0,
      0,
      m.active.width,
      m.active.height,
      unity_rgb,
      r,
      g,
      b,
    )
    let RGB(r, g, b) = output.camera_value(
      r * self.gains[0] / preview,
      g * self.gains[1] / preview,
      b * self.gains[2] / preview,
      0.0,
    )
    red[i] = Float::from_double(r)
    green[i] = Float::from_double(g)
    blue[i] = Float::from_double(b)
  }
  let transpose = m.orientation >= 5
  for j, ys in rows {
    for i, xs in cols {
      // Match the Float rounding and sensor order of the direct path.
      let mut r = 0.0F
      let mut g = 0.0F
      let mut b = 0.0F
      for y in ys.start..<ys.end {
        let base = ((y + m.active.y) * m.width + m.active.x) * 3
        for x in xs.start..<xs.end {
          let idx = base + x * 3
          r += red[samples[idx].to_int()]
          g += green[samples[idx + 1].to_int()]
          b += blue[samples[idx + 2].to_int()]
        }
      }
      let n = Float::from_int((xs.end - xs.start) * (ys.end - ys.start))
      let k = 3 *
        (if transpose { i * tile.width + j } else { j * tile.width + i })
      tile.data[k] = r / n
      tile.data[k + 1] = g / n
      tile.data[k + 2] = b / n
    }
  }
}
