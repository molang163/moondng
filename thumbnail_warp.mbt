// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Small drafts for a Bayer camera with a single RGB warp. Average the
// measured sites at about twice the target resolution, then evaluate each lens
// curve at the output block center. This keeps black levels and sensor
// gain maps at their original positions without a full-size demosaic.
fn RawImage::thumbnail_scene(
  self : RawImage,
  step : Int32,
) -> SceneTile raise DngError {
  let plan = self.lens.full
  let meta = self.meta
  let sensor = meta.active.raster()
  guard step >= 4 &&
    self.data.length() > 0 &&
    meta.bayer.is_bayer() &&
    meta.cfa_plane_color == [0, 1, 2] &&
    sensor.width >= 2 &&
    sensor.height >= 2 &&
    meta.render_geometry(false) is Some(g) &&
    g.step_x == 1.0 &&
    g.step_y == 1.0 &&
    g.x == g.x.floor() &&
    g.y == g.y.floor() &&
    plan.stored.is_empty() &&
    !plan.linear.any(op => op is (Deform(_, _) | Trim(_) | Repair(_, _))) &&
    !plan.rgb.is_empty() &&
    plan.rgb[0] is Deform(warp, _) &&
    warp.streaming &&
    plan.rgb[1:].all(op => {
      op is Radial(_) ||
      (op is Multiply(m) && m.area.row_pitch == 1 && m.area.col_pitch == 1)
    }) &&
    self.preview_gain() == 1.0 &&
    g.bounds.layout(meta.orientation) is Some(layout) &&
    sensor.layout(1) is Some(upright) else {
    return self.scene(step~)
  }
  let output = self.scene_output(plan, look=false)
  guard output.icc is None else { return self.scene(step~) }
  fn grid(w : Int32, h : Int32, step : Int32) -> SceneTile raise DngError {
    let width = (w - 1) / step + 1
    let height = (h - 1) / step + 1
    check_float_output(width, height)
    {
      width,
      height,
      x: 0,
      y: 0,
      step,
      data: FixedArray::make(width * height * 3, 0.0F),
      recovery: [],
    }
  }
  let source = LinearSource::new(
    { ..self, meta: { ..meta, orientation: 1, }, },
    unity_rgb,
    true,
  )
  let area = g
    .mosaic_region(g.bounds, meta, plan, Bilinear, false)
    .unwrap_or(sensor)
  let bins = grid(area.width, area.height, (step + 2) / 4 * 2)
  source.bin(bins, upright, area, area.x, area.y, {
    ..output,
    clip_camera: false,
  })
  let tile = grid(layout.width, layout.height, step)
  let after = plan.rgb[1:].to_owned()
  let cols = bin_spans(
    g.x.to_int() - meta.active.x,
    g.bounds.width,
    step,
    layout.step_x < 0,
  )
  let rows = bin_spans(
    g.y.to_int() - meta.active.y,
    g.bounds.height,
    step,
    layout.step_y < 0,
  )
  // Even bins put red and blue half a site away from their center.
  // Average over the block footprint in each plane to avoid color fringes.
  let red = meta.bayer.phase(0, 0)
  let dx = (red & 1).to_double() - 0.5
  let dy = (red >> 1).to_double() - 0.5
  fn window(point : Double, size : Int32, limit : Int32) -> Footprint {
    let stride = bins.step.to_double()
    // A narrow last block still interpolates between neighboring bin centers.
    let radius = 0.5 * size.to_double().max(stride)
    let left = ((point + 0.5 - radius) / stride).clamp(
      min=0.0,
      max=(limit - 1).to_double(),
    )
    let right = ((point + 0.5 + radius) / stride).clamp(
      min=1.0,
      max=limit.to_double(),
    )
    { first: left.to_int(), end: right.ceil().to_int(), left, right, }
  }
  for j, row in rows {
    let y = (row.start + row.end - 1).to_double() * 0.5
    for i, col in cols {
      let x = (col.start + col.end - 1).to_double() * 0.5
      fn channel(c : Int32) -> Double {
        let p = warp.position_at(x, y, c)
        let sign = (c - 1).to_double()
        let xs = window(
          p.u - area.x.to_double() + sign * dx,
          col.end - col.start,
          bins.width,
        )
        let ys = window(
          p.v - area.y.to_double() + sign * dy,
          row.end - row.start,
          bins.height,
        )
        let mut value = 0.0
        for b in ys.first..<ys.end {
          let mut line = 0.0
          for a in xs.first..<xs.end {
            line += bins.data[(b * bins.width + a) * 3 + c].to_double() *
              xs.weight(a)
          }
          value += line * ys.weight(b)
        }
        value.clamp(min=0.0, max=output.gains[c])
      }
      let RGB(r, g, b) = correct_rgb(
        after,
        x.round().to_int(),
        y.round().to_int(),
        sensor.width,
        sensor.height,
        output.gains,
        channel(0),
        channel(1),
        channel(2),
      )
      let RGB(r, g, b) = output.camera_value(r, g, b, 0.0)
      let k = 3 *
        (if meta.orientation >= 5 {
          i * tile.width + j
        } else {
          j * tile.width + i
        })
      tile.data[k] = Float::from_double(r)
      tile.data[k + 1] = Float::from_double(g)
      tile.data[k + 2] = Float::from_double(b)
    }
  }
  tile
}
