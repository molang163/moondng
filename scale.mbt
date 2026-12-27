// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Coordinates are pixel edges in the original sensor. The output raster
// is in square pixels and is oriented only after this mapping.
priv struct RenderGeometry {
  bounds : Rect
  x : Double
  y : Double
  width : Double
  height : Double
  step_x : Double
  step_y : Double
}

///|
// A rational boundary such as 7/10 - 2/10 may land a few ulps on the
// wrong side of a pixel or half-pixel. Correct only arithmetic roundoff,
// retaining genuine fractional positions for filtering.
fn pixel_boundary(value : Double, operand~ : Double = 0.0) -> Double {
  let nearest = value.round()
  if (value - nearest).abs() <= 1.0e-15 * value.abs().max(operand).max(1.0) {
    nearest
  } else {
    value
  }
}

///|
fn crop_axis(
  origin : Double,
  extent : Double,
  scaled : Double,
  low : Double,
  high : Double,
) -> (Double, Double, Double) {
  if low == 0.0 && high == 1.0 {
    return (origin, extent, (pixel_boundary(scaled * 2.0) * 0.5).round())
  }
  let first = pixel_boundary(origin + extent * low)
  let last = pixel_boundary(origin + extent * high)
  // When subtracting nearby edges the absolute error comes from the
  // original coordinates and can be many ulps of the short difference.
  let size = pixel_boundary(
      scaled * (high - low) * 2.0,
      operand=scaled * high * 2.0,
    ) *
    0.5
  (first, pixel_boundary(last - first, operand=last), size.round())
}

///|
// A smaller enhanced layer or an opcode trim can leave less source data
// than the requested crop. Slide the window back before reducing its extent.
// Keep the original requested size for the output raster.
fn crop_source(
  origin : Double,
  size : Double,
  limit : Int32,
) -> (Double, Double) {
  let end = limit.to_double()
  if origin + size <= end {
    (origin, size)
  } else {
    let extent = size.min(end)
    (end - extent, extent)
  }
}

///|
fn Metadata::render_geometry(
  self : Metadata,
  best : Bool,
  lens~ : Bool = true,
) -> RenderGeometry? {
  let factor = if best { self.best_quality_scale } else { 1.0 }
  let trim = if lens { self.opcode_bounds } else { self.required_bounds }
  let bounds = trim.unwrap_or(self.active)
  let (x, width) = crop_source(
    self.default_crop_origin[0],
    self.default_crop_size[0],
    bounds.width,
  )
  let (y, height) = crop_source(
    self.default_crop_origin[1],
    self.default_crop_size[1],
    bounds.height,
  )
  // Apply relative edges before orientation. Keep fractional sensor positions
  // until the resampler computes its footprints.
  let edges = self.default_user_crop
  let (x, width, w) = crop_axis(
    x + self.active.x.to_double(),
    width,
    self.default_crop_size[0] * self.default_scale[0] * factor,
    edges[1],
    edges[3],
  )
  let (y, height, h) = crop_axis(
    y + self.active.y.to_double(),
    height,
    self.default_crop_size[1] * self.default_scale[1] * factor,
    edges[0],
    edges[2],
  )
  guard width > 0.0 &&
    height > 0.0 &&
    w >= 1.0 &&
    h >= 1.0 &&
    w <= MAX_IMAGE_SIDE.to_double() &&
    h <= MAX_IMAGE_SIDE.to_double() &&
    w * h <= MAX_IMAGE_PIXELS.to_double() else {
    return None
  }
  Some({
    bounds: { x: 0, y: 0, width: w.to_int(), height: h.to_int(), },
    x,
    y,
    width,
    height,
    step_x: width / w,
    step_y: height / h,
  })
}

///|
/// Return the width and height in pixels after crop, scaling and orientation.
/// Set best_quality=true to include BestQualityScale. Invalid geometry or a
/// TIFF orientation outside 1–8 gives None.
///
/// ```mbt check
/// test {
///   let meta = @moondng.inspect_dng(example_dng())
///   assert_eq(meta.display_size(), Some((4, 4)))
/// }
/// ```
pub fn Metadata::display_size(
  self : Metadata,
  best_quality~ : Bool = false,
  lens~ : Bool = true,
  orientation? : Int32,
) -> (Int32, Int32)? {
  guard self.render_geometry(best_quality, lens~) is Some(g) &&
    g.bounds.layout(orientation.unwrap_or(self.orientation)) is Some(layout) else {
    return None
  }
  Some((layout.width, layout.height))
}

///|
// Integrate the overlap with each source pixel when reducing. For
// enlargement a one-site footprint gives bilinear interpolation between
// pixel centers, replicating the boundary of the enclosing crop.
priv struct Footprint {
  first : Int32
  end : Int32
  left : Double
  right : Double
}

///|
fn footprint(
  origin : Double,
  extent : Double,
  count : Int32,
  limit : Int32,
  i : Int32,
) -> Footprint {
  let low = origin.floor().max(0.0)
  let high = pixel_boundary(origin + extent).ceil().min(limit.to_double())
  let step = extent / count.to_double()
  let length = step.max(1.0).min(high - low)
  let center = origin + (i.to_double() + 0.5) * step
  let left = (center - length * 0.5).clamp(min=low, max=high - length)
  let right = (left + length).min(high)
  { first: left.to_int(), end: right.ceil().to_int(), left, right, }
}

///|
fn footprints(
  origin : Double,
  extent : Double,
  count : Int32,
  limit : Int32,
) -> FixedArray[Footprint] {
  FixedArray::makei(count, i => footprint(origin, extent, count, limit, i))
}

///|
fn Footprint::weight(self : Footprint, i : Int32) -> Double {
  ((i + 1).to_double().min(self.right) - i.to_double().max(self.left)) /
  (self.right - self.left)
}

///|
// A shrinking footprint can span many rows, but adjacent footprints
// share at most one. During enlargement the same pair may be read many
// times. Two cached rows suffice in both cases and preserve AHD scan order.
priv struct ScaleRows {
  horizontal : FixedArray[Footprint]
  vertical : FixedArray[Footprint]
  input : FixedArray[Double]
  rows : FixedArray[FixedArray[Double]]
  values : FixedArray[Double]
  channels : Int32
  display_offset : Int32
  display_white : Array[Double]
  mut next : Int32
}

///|
fn ScaleRows::new(
  meta : Metadata,
  g : RenderGeometry,
  planes : Int32,
  with_alpha : Bool,
  clip : Bool,
  edit_white : Array[Double],
  window? : Rect,
) -> ScaleRows? {
  let x = g.x - meta.active.x.to_double()
  let y = g.y - meta.active.y.to_double()
  if g.step_x == 1.0 && g.step_y == 1.0 && x == x.floor() && y == y.floor() {
    return None
  }
  let edit_display = !edit_white.is_empty()
  let display_offset = if edit_display { planes } else if clip { 0 } else { -1 }
  let channels = planes +
    (if edit_display { meta.color_planes } else { 0 }) +
    (if with_alpha { 1 } else { 0 })
  // Keep the original footprint centers and crop edges on a subwindow.
  // Recomputing the scale for a tile would repeat its boundary pixels.
  let area = window.unwrap_or(g.bounds)
  let n = channels * area.width
  Some({
    horizontal: FixedArray::makei(area.width, i => {
      footprint(x, g.width, g.bounds.width, meta.active.width, area.x + i)
    }),
    vertical: FixedArray::makei(area.height, i => {
      footprint(y, g.height, g.bounds.height, meta.active.height, area.y + i)
    }),
    input: FixedArray::make(channels * meta.active.width, 0.0),
    rows: FixedArray::makei(2, _ => FixedArray::make(n, 0.0)),
    values: FixedArray::make(n, 0.0),
    channels,
    display_offset,
    display_white: if clip && !edit_display {
      Array::make(meta.color_planes, 1.0)
    } else {
      edit_white
    },
    next: 0,
  })
}

///|
fn ScaleRows::prepare(
  self : ScaleRows,
  frame : RenderSource,
  y : Int32,
  opacity : Opacity?,
) -> Unit {
  let n = self.channels
  let taps = self.horizontal
  let along = self.vertical[y]
  self.values.fill(0.0)
  for sy in along.first..<along.end {
    let row = self.rows[sy % 2]
    if sy >= self.next {
      frame.prepare(sy)
      for sx in taps[0].first..<taps[taps.length() - 1].end {
        let base = sx * n
        let excess = frame.read(sx, sy, self.input, base)
        if frame.recovered is Some(_) {
          self.input[base + frame.channels] = excess
        }
        // Clip each source pixel at camera white before mixing it with
        // darker neighbors. A separate copy is only needed for editing.
        if self.display_offset >= 0 {
          let limit = (1.0 + excess) * frame.preview_gain
          for c in 0..<frame.channels {
            self.input[base + self.display_offset + c] = self.input[base + c].min(
              limit * self.display_white[c],
            )
          }
        }
        // Only defined pixels contribute color. Interpolate coverage with
        // the same weights, then unassociate once after both filters.
        if opacity is Some(mask) {
          let a = mask.at(sx, sy)
          for c in 0..<(n - 1) {
            self.input[base + c] *= a
          }
          self.input[base + n - 1] = a
        }
      }
      row.fill(0.0)
      for x, t in taps {
        for sx in t.first..<t.end {
          let w = t.weight(sx)
          for c in 0..<n {
            row[x * n + c] += self.input[sx * n + c] * w
          }
        }
      }
      self.next = sy + 1
    }
    let w = along.weight(sy)
    for i, v in row {
      self.values[i] += v * w
    }
  }
}
