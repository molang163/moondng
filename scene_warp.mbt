// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Warp positions index pixel centers, starting at zero.
fn BinSpan::center(self : BinSpan) -> Double {
  (self.start + self.end - 1).to_double() * 0.5
}

///|
// The input grid starts at the active sensor origin, independent of the
// requested tile. Its last center may be less than one step from its
// neighbor. Interpolate that final interval at its actual spacing.
fn bin_position(p : Double, step : Int32, limit : Int32) -> Double {
  let last = (limit - 1) / step
  let u = (p + 0.5) / step.to_double() - 0.5
  if last > 0 && u > (last - 1).to_double() {
    let span = step + (limit - last * step)
    let t = (p + 0.5 - (last * step).to_double() + 0.5 * step.to_double()) *
      2.0 /
      span.to_double()
    (last - 1).to_double() + t.min(1.0)
  } else {
    u.clamp(min=0.0, max=last.to_double())
  }
}

///|
// A streaming radial warp is monotone in each corresponding axis, but
// may bend along an edge. Visit the actual (possibly half-pixel) block
// centers on all four sides. Include the four cubic taps on each axis.
fn Warp::preview_grid(
  self : Warp,
  area : Rect,
  sensor : Rect,
  xs : FixedArray[BinSpan],
  ys : FixedArray[BinSpan],
  step : Int32,
) -> Rect {
  let w = sensor.width
  let h = sensor.height
  let mut x0 = (w - 1).to_double()
  let mut y0 = (h - 1).to_double()
  let mut x1 = 0.0
  let mut y1 = 0.0
  for c in 0..<self.curves.length() {
    for row in ys {
      x0 = x0.min(self.position_at(area.x.to_double(), row.center(), c).u)
      x1 = x1.max(
        self.position_at((area.x + area.width - 1).to_double(), row.center(), c).u,
      )
    }
    for col in xs {
      y0 = y0.min(self.position_at(col.center(), area.y.to_double(), c).v)
      y1 = y1.max(
        self.position_at(
          col.center(),
          (area.y + area.height - 1).to_double(),
          c,
        ).v,
      )
    }
  }
  let x = (bin_position(x0, step, w).to_int() - 1).max(0)
  let y = (bin_position(y0, step, h).to_int() - 1).max(0)
  let right = (bin_position(x1, step, w).to_int() + 3).min((w - 1) / step + 1)
  let bottom = (bin_position(y1, step, h).to_int() + 3).min((h - 1) / step + 1)
  { x, y, width: right - x, height: bottom - y, }
}

///|
// For a constant radial scale, each output column has the same four
// source columns on every row, even for a reversed crop or a short bin.
// Keep the four horizontal results needed for the next vertical cubic.
fn WarpFilter::resample_row(
  self : WarpFilter,
  src : SceneTile,
  filters : FixedArray[WarpFilter],
  rows : FixedArray[Int32],
  lines : FixedArray[Double],
  bases : FixedArray[Int32],
) -> Unit {
  let stride = filters.length() * 3
  for offset in 0..<4 {
    let y = match offset {
      0 => self.y0
      1 => self.y1
      2 => self.y2
      _ => self.y3
    }
    let slot = y % 4
    bases[offset] = slot * stride
    if rows[slot] == y {
      continue
    }
    rows[slot] = y
    let a = y * src.width * 3
    let b = slot * stride
    for i, f in filters {
      lines[b + 3 * i] = f.line(src.data, a)
      lines[b + 3 * i + 1] = f.line(src.data, a + 1)
      lines[b + 3 * i + 2] = f.line(src.data, a + 2)
    }
  }
}

///|
#inline
fn preview_strip(data : FixedArray[Float], i : Int32, t : Double) -> Double {
  cubic(
    data[i].to_double(),
    data[i + 3].to_double(),
    data[i + 6].to_double(),
    data[i + 9].to_double(),
    t,
  )
}

///|
// A shared lens curve needs one 4x4 neighborhood for all of RGB. When
// all 16 taps fit, the central interval is necessarily full size, even
// if the last bin is short. Use the general filter at the boundary.
fn WarpPoint::preview_interior(
  self : WarpPoint,
  grid : Rect,
  src : SceneTile,
  dst : FixedArray[Float],
  offset : Int32,
  limits : Array[Double],
) -> Bool {
  let step = src.step.to_double()
  let x = (self.u + 0.5) / step - 0.5 - grid.x.to_double()
  let y = (self.v + 0.5) / step - 0.5 - grid.y.to_double()
  guard x >= 1.0 &&
    x < (grid.width - 2).to_double() &&
    y >= 1.0 &&
    y < (grid.height - 2).to_double() else {
    return false
  }
  let i = x.to_int()
  let j = y.to_int()
  let tx = x - i.to_double()
  let ty = y - j.to_double()
  let stride = 3 * grid.width
  let start = (j - 1) * stride + 3 * (i - 1)
  for c in 0..<3 {
    let a = start + c
    let value = cubic(
      preview_strip(src.data, a, tx),
      preview_strip(src.data, a + stride, tx),
      preview_strip(src.data, a + 2 * stride, tx),
      preview_strip(src.data, a + 3 * stride, tx),
      ty,
    )
    dst[offset + c] = Float::from_double(value.clamp(min=0.0, max=limits[c]))
  }
  true
}

///|
// A reduced preview evaluates the distortion once per output site and
// distinct lens curve. Full resolution still filters the demosaiced RAW.
fn RawImage::warp_preview(
  self : RawImage,
  tile : SceneTile,
  layout : Layout,
  area : Rect,
  output : OutputTransform,
  plan : OpcodePlan,
  warp : Warp,
  before : Array[Correction],
  after : Array[Correction],
) -> Unit raise DngError {
  let step = tile.step
  let cols = bin_spans(area.x, area.width, step, layout.step_x < 0)
  let rows = bin_spans(area.y, area.height, step, layout.step_y < 0)
  let sensor = self.meta.active
  let w = sensor.width
  let h = sensor.height
  let grid = warp.preview_grid(area, sensor, cols, rows, step)
  let x = grid.x * step
  let y = grid.y * step
  let sites : Rect = {
    x,
    y,
    width: (grid.width * step).min(w - x),
    height: (grid.height * step).min(h - y),
  }
  let src : SceneTile = {
    width: grid.width,
    height: grid.height,
    x,
    y,
    step,
    data: FixedArray::make(3 * grid.width * grid.height, 0.0F),
    recovery: [],
  }
  self.bin(
    src,
    sites.layout(1).unwrap(),
    sites,
    output,
    plan,
    before_warp=true,
    shading=before,
  )
  let preview = self.preview_gain()
  let gains = output.gains
  // With no further opcodes and unit preview gain, camera clipping
  // and the warp clamp reduce to a single upper bound per channel.
  let direct = after.is_empty() && preview == 1.0
  let limits = if direct && output.clip_camera && gains.length() == 3 {
    gains.map(g => g.min(1.0))
  } else {
    gains
  }
  let transpose = self.meta.orientation >= 5
  let bounds = grid.raster()
  let shared = warp.curves.all(k => k == warp.curves[0])
  let rgb = FixedArray::make(3, 0.0)
  let k = warp.curves[0]
  let separable = shared && k[1] == 0.0 && k[2] == 0.0 && k[3] == 0.0
  let filters : FixedArray[WarpFilter] = if separable {
    FixedArray::makei(cols.length(), i => {
      let p = warp.position_at(cols[i].center(), 0.0, 0)
      let q : WarpPoint = {
        u: bin_position(p.u, step, w) - grid.x.to_double(),
        v: 0.0,
      }
      q.filter(bounds, 3, grid.height)
    })
  } else {
    []
  }
  let stride = 3 * filters.length()
  let lines = FixedArray::make(4 * stride, 0.0)
  let cached = FixedArray::make(4, -1)
  let bases = FixedArray::make(4, 0)
  for j, ys in rows {
    let v = ys.center()
    let ty = if separable {
      let p = warp.position_at(0.0, v, 0)
      let q : WarpPoint = {
        u: 0.0,
        v: bin_position(p.v, step, h) - grid.y.to_double(),
      }
      let f = q.filter(bounds, 3, grid.height)
      f.resample_row(src, filters, cached, lines, bases)
      f.ty
    } else {
      0.0
    }
    for i, xs in cols {
      let k = 3 *
        (if transpose { i * tile.width + j } else { j * tile.width + i })
      if separable {
        for c in 0..<3 {
          let a = i * 3 + c
          let value = cubic(
            lines[bases[0] + a],
            lines[bases[1] + a],
            lines[bases[2] + a],
            lines[bases[3] + a],
            ty,
          ).clamp(min=0.0, max=limits[c])
          if direct {
            tile.data[k + c] = Float::from_double(value)
          } else {
            rgb[c] = value
          }
        }
      } else {
        for c in 0..<(if shared { 1 } else { 3 }) {
          let p = warp.position_at(xs.center(), v, c)
          if direct &&
            shared &&
            p.preview_interior(grid, src, tile.data, k, limits) {
            continue
          }
          let q : WarpPoint = {
            u: bin_position(p.u, step, w) - grid.x.to_double(),
            v: bin_position(p.v, step, h) - grid.y.to_double(),
          }
          let filter = q.filter(bounds, 3, grid.height)
          for plane in c..<(if shared { 3 } else { c + 1 }) {
            let value = filter
              .plane(src.data, grid.width * 3, offset=plane)
              .clamp(min=0.0, max=limits[plane])
            if direct {
              tile.data[k + plane] = Float::from_double(value)
            } else {
              rgb[plane] = value
            }
          }
        }
      }
      if direct {
        continue
      }
      let u = xs.center()
      let RGB(r, g, b) = correct_rgb(
        after,
        (u + 0.5).to_int(),
        (v + 0.5).to_int(),
        w,
        h,
        gains,
        rgb[0],
        rgb[1],
        rgb[2],
      )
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
