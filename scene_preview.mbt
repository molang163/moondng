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
// Use measured sites directly only when every earlier correction can
// be evaluated in place. The caller retains the full renderer otherwise.
fn RawImage::bin_preview(
  self : RawImage,
  tile : SceneTile,
  layout : Layout,
  area : Rect,
  plan : OpcodePlan,
  output : OutputTransform,
  algorithm : Demosaicer,
  lens : Bool,
) -> Bool raise DngError {
  let m = self.meta
  let bayer = m.bayer.is_bayer() && m.active.width >= 2 && m.active.height >= 2
  let rgb = m.bayer == NoCFA && m.color_planes == 3 && algorithm == Bilinear
  guard (bayer || rgb) &&
    (
      plan.stored.is_empty() ||
      (bayer && m.sample_format == 1 && plan.stored is [Repair(_, _)])
    ) &&
    !plan.linear.any(op => op is (Deform(_, _) | Trim(_) | Repair(_, _))) else {
    return false
  }
  if plan.rgb.is_empty() {
    if rgb {
      let source = LinearSource::new(self, output.gains, lens)
      source.bin_rgb(tile, layout, area, output)
    } else {
      self.bin(tile, layout, area, output, plan)
    }
    return true
  }
  guard bayer && m.cfa_plane_color == [0, 1, 2] else { return false }
  // Only smooth gains can be sampled once at a reduced pixel center.
  // Preserve order around a single warp, including clipping between gains.
  let mut split : (Int32, Warp)? = None
  for index, op in plan.rgb {
    match op {
      Multiply(m) if m.area.row_pitch == 1 && m.area.col_pitch == 1 => ()
      Radial(_) => ()
      Deform(warp, _) if warp.streaming && split is None =>
        split = Some((index, warp))
      _ => return false
    }
  }
  if split is Some((index, warp)) {
    let before = plan.rgb[:index].to_owned()
    let after = plan.rgb[index + 1:].to_owned()
    if warp.low == 1.0 && warp.high == 1.0 {
      // Keep the requested block boundaries for identity warps.
      self.bin(tile, layout, area, output, plan, shading=before + after)
    } else {
      guard tile.step <= m.active.width && tile.step <= m.active.height else {
        return false
      }
      self.warp_preview(tile, layout, area, output, plan, warp, before, after)
    }
  } else {
    self.bin(tile, layout, area, output, plan, shading=plan.rgb)
  }
  true
}

///|
// The two greens in a Bayer cell are samples of the same camera channel.
// Subtract each site's own black level and apply gain maps before merging.
fn RawImage::bin(
  self : RawImage,
  tile : SceneTile,
  layout : Layout,
  area : Rect,
  output : OutputTransform,
  plan : OpcodePlan,
  before_warp~ : Bool = false,
  shading~ : Array[Correction] = [],
) -> Unit raise DngError {
  let meta = self.meta
  let left = area.x
  let top = area.y
  // Warp in balanced sensor units. Restore preview gain and clip for
  // display only after the last post-warp correction.
  let preview = if before_warp { 1.0 } else { self.preview_gain() }
  let output = if before_warp {
    { ..output, clip_camera: false, }
  } else {
    output
  }
  let cols = bin_spans(left, area.width, tile.step, layout.step_x < 0)
  let rows = bin_spans(top, area.height, tile.step, layout.step_y < 0)
  let transpose = !before_warp && meta.orientation >= 5
  let sums = FixedArray::make(3, 0.0)
  let counts = FixedArray::make(3, 0)
  let direct = self.cell_levels() &&
    plan.stored.is_empty() &&
    plan.linear.is_empty() &&
    meta.samples_per_pixel == 1
  let pattern = meta.cfa_pattern
  let scale = 1.0 / (meta.white_levels[0] - meta.black_max[0])
  // Evaluate gain maps one band at a time. This reuses the column
  // interpolation table across many rows without a full-size mosaic.
  // A very large step could cover the entire frame in a single block.
  // In that case retain the direct, constant-space site reader.
  let bands = (!plan.stored.is_empty() || !plan.linear.is_empty()) &&
    tile.step <= 64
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
      values = self.normalized(plan, 0, region~)
    }
    for i, xs in cols {
      let k = 3 *
        (if transpose { i * tile.width + j } else { j * tile.width + i })
      for c in 0..<3 {
        sums[c] = 0.0
        counts[c] = 0
      }
      if direct && self.data is U16(samples) {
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
            sums[c] += self.bin_site(plan, x, y, scale)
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
                sums[c] += self.bin_site(plan, x, y, scale)
                counts[c] += 1
              }
            }
          }
        }
      }
      let r = sums[0] / counts[0].to_double() * output.gains[0]
      let g = sums[1] / counts[1].to_double() * output.gains[1]
      let b = sums[2] / counts[2].to_double() * output.gains[2]
      let RGB(r, g, b) = if shading.is_empty() {
        RGB(r, g, b)
      } else {
        correct_rgb(
          shading,
          (xs.start + xs.end) / 2,
          (ys.start + ys.end) / 2,
          meta.active.width,
          meta.active.height,
          output.gains,
          r,
          g,
          b,
        )
      }
      let RGB(r, g, b) = output.camera_value(
        r / preview,
        g / preview,
        b / preview,
        0.0,
      )
      tile.data[k] = Float::from_double(r)
      tile.data[k + 1] = Float::from_double(g)
      tile.data[k + 2] = Float::from_double(b)
    }
  }
}

///|
// Short outer blocks can need one extra row or column beyond the current
// band. Use absolute stored coordinates for repairs, active coordinates
// for the black pattern and any gain maps that follow linearization.
fn RawImage::bin_site(
  self : RawImage,
  plan : OpcodePlan,
  x : Int32,
  y : Int32,
  scale : Double,
) -> Double raise DngError {
  let m = self.meta
  let a = m.active
  let i = (y + a.y) * m.width + x + a.x
  let stored = self.data[i * m.samples_per_pixel]
  let code = if plan.stored is [Repair(bad, _)] &&
    (match bad.marker {
      Some(v) => stored == v.to_double()
      None => bad.sites.contains(i)
    }) {
    self.repair(x + a.x, y + a.y, bad, 0)
  } else {
    stored
  }
  let v = normalize_site(self.linear_code(code), m.black_level(x, y, 0), scale)
  correct_channel(plan.linear, x, y, a.width, a.height, 0, 1.0, v)
}

///|
// LinearRaw has a complete camera triplet at each site. When calibration
// is position independent, a 16-bit code always gives the same Float as
// a full-size scene pixel. Build the tables only for a large enough view.
fn LinearSource::bin_rgb(
  self : LinearSource,
  tile : SceneTile,
  layout : Layout,
  area : Rect,
  output : OutputTransform,
) -> Unit raise DngError {
  let m = self.raw.meta
  let a = m.active
  let preview = self.raw.preview_gain()
  let cols = bin_spans(area.x, area.width, tile.step, layout.step_x < 0)
  let rows = bin_spans(area.y, area.height, tile.step, layout.step_y < 0)
  let transpose = m.orientation >= 5
  let table = if self.cell_levels &&
    self.ops.is_empty() &&
    m.black_repeat_dim == [1, 1] &&
    area.width * area.height >= 65536 &&
    self.raw.data is U16(_) {
    let r = FixedArray::make(65536, 0.0F)
    let g = FixedArray::make(65536, 0.0F)
    let b = FixedArray::make(65536, 0.0F)
    for i in 0..<65536 {
      let v = i.to_double()
      let RGB(red, green, blue) = output.camera_value(
        normalize_site(v, m.black[0], self.scales[0]) * self.gains[0] / preview,
        normalize_site(v, m.black[1], self.scales[1]) * self.gains[1] / preview,
        normalize_site(v, m.black[2], self.scales[2]) * self.gains[2] / preview,
        0.0,
      )
      r[i] = Float::from_double(red)
      g[i] = Float::from_double(green)
      b[i] = Float::from_double(blue)
    }
    Some((r, g, b))
  } else {
    None
  }
  for j, ys in rows {
    for i, xs in cols {
      // Use a wider accumulator even when a single block spans millions
      // of sites. A Float sum of ones stops changing after 2^24 samples.
      let mut r = 0.0
      let mut g = 0.0
      let mut b = 0.0
      if table is Some((red, green, blue)) && self.raw.data is U16(samples) {
        for y in ys.start..<ys.end {
          let base = ((y + a.y) * m.width + a.x) * 3
          for x in xs.start..<xs.end {
            let idx = base + x * 3
            r += red[samples[idx].to_int()].to_double()
            g += green[samples[idx + 1].to_int()].to_double()
            b += blue[samples[idx + 2].to_int()].to_double()
          }
        }
      } else {
        for y in ys.start..<ys.end {
          for x in xs.start..<xs.end {
            let RGB(rr, gg, bb) = self.pixel(x, y)
            let RGB(rr, gg, bb) = output.camera_value(
              rr / preview,
              gg / preview,
              bb / preview,
              0.0,
            )
            r += Float::from_double(rr).to_double()
            g += Float::from_double(gg).to_double()
            b += Float::from_double(bb).to_double()
          }
        }
      }
      let n = ((xs.end - xs.start) * (ys.end - ys.start)).to_double()
      let k = 3 *
        (if transpose { i * tile.width + j } else { j * tile.width + i })
      tile.data[k] = Float::from_double(r / n)
      tile.data[k + 1] = Float::from_double(g / n)
      tile.data[k + 2] = Float::from_double(b / n)
    }
  }
}
