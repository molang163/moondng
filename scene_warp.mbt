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
  let transpose = self.meta.orientation >= 5
  let bounds = grid.raster()
  let shared = warp.curves.all(k => k == warp.curves[0])
  let rgb = FixedArray::make(3, 0.0)
  for j, ys in rows {
    for i, xs in cols {
      let u = xs.center()
      let v = ys.center()
      for c in 0..<(if shared { 1 } else { 3 }) {
        let p = warp.position_at(u, v, c)
        let q : WarpPoint = {
          u: bin_position(p.u, step, w) - grid.x.to_double(),
          v: bin_position(p.v, step, h) - grid.y.to_double(),
        }
        let filter = q.filter(bounds, 3, grid.height)
        for k in c..<(if shared { 3 } else { c + 1 }) {
          rgb[k] = filter
            .plane(src.data, grid.width * 3, offset=k)
            .clamp(min=0.0, max=gains[k])
        }
      }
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
      let k = 3 *
        (if transpose { i * tile.width + j } else { j * tile.width + i })
      tile.data[k] = Float::from_double(r)
      tile.data[k + 1] = Float::from_double(g)
      tile.data[k + 2] = Float::from_double(b)
    }
  }
}
