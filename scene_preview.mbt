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
  plan : OpcodePlan,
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
  // Evaluate gain maps one band at a time. This reuses the column
  // interpolation table across many rows without a full-size mosaic.
  // A very large step could cover the entire frame in a single block.
  // In that case retain the direct, constant-space site reader.
  let bands = meta.bayer.is_bayer() && !self.ops.is_empty() && tile.step <= 64
  let batch = (64 / tile.step).max(1)
  let mut values : FixedArray[Double] = []
  let mut first = 0
  for j, ys in rows {
    if bands && j % batch == 0 {
      let last = rows[(j + batch - 1).min(rows.length() - 1)]
      first = ys.start.min(last.start)
      let region = Rect::{
        x: left,
        y: first,
        width: area.width,
        height: ys.end.max(last.end) - first,
      }
      values = self.raw.normalized(plan, 0, region~)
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
      if direct && self.raw.data is U16(samples) {
        for y in ys.start..<ys.end {
          let pos = (y + meta.active.y) * meta.width + meta.active.x
          let row = (y & 1) * 2
          for x in xs.start..<xs.end {
            let phase = row + (x & 1)
            let c = pattern[phase]
            sums[c] += normalize_site(
              samples[pos + x].to_double(),
              meta.black[phase],
              scale,
            )
            counts[c] += 1
          }
        }
      } else if bands {
        for y in ys.start..<ys.end {
          let pos = (y - first) * area.width - left
          let phase = (y & 1) * 2
          for x in xs.start..<xs.end {
            let c = pattern[phase + (x & 1)]
            sums[c] += values[pos + x]
            counts[c] += 1
          }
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
