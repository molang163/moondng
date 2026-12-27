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
  let sums = FixedArray::make(3, 0.0)
  let counts = FixedArray::make(3, 0)
  let direct = self.cell_levels &&
    self.ops.is_empty() &&
    meta.samples_per_pixel == 1
  let pattern = meta.cfa_pattern
  let scale = self.scales[0]
  for j, ys in rows {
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
      if direct && self.raw.data is U16(samples) {
        // Adjacent Bayer samples have distinct colors. Keep both sums
        // local to a row, adding each channel in the original site order.
        let width = xs.end - xs.start
        let pairs = width / 2
        let extra = width & 1
        for y in ys.start..<ys.end {
          let pos = (y + meta.active.y) * meta.width + meta.active.x + xs.start
          let phase = (y & 1) * 2 + (xs.start & 1)
          let a = pattern[phase]
          let b = pattern[phase ^ 1]
          let black_a = meta.black[phase]
          let black_b = meta.black[phase ^ 1]
          let mut u = sums[a]
          let mut v = sums[b]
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
