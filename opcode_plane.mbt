// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
// Work one plane at a time. A warp or repair reads a snapshot of its
// predecessor. Point operations can overwrite the working buffer.
fn apply_plane(
  input : FixedArray[Double],
  frame : Rect,
  ops : Array[Correction],
  c : Int32,
  maximum : Double,
  stored~ : Bool = false,
  integer~ : Bool = false,
  normalized~ : Bool = false,
  opacity? : Opacity,
) -> FixedArray[Double] raise DngError {
  let mut values = input
  let mut width = frame.width
  let mut height = frame.height
  for index, op in ops {
    match op {
      Trim(t) => {
        let src = values
        values = FixedArray::makei(t.width * t.height, i => {
          src[(i / t.width + t.y) * width + i % t.width + t.x].clamp(
            min=0.0,
            max=maximum,
          )
        })
        width = t.width
        height = t.height
      }
      Deform(warp, bounds) => {
        let src = values
        let weights = if opacity is Some(layer) {
          let read = layer.before(ops, index, stored, normalized)
          Some(
            FixedArray::makei(src.length(), i => {
              let a = read(i % width, i / width)
              src[i] *= a
              a
            }),
          )
        } else {
          None
        }
        values = FixedArray::makei(width * height, i => {
          let at = warp.position(i % width, i / width, c)
          let filter = at.filter(bounds, 1, height)
          let v = filter.plane(src, width)
          let color = if weights is Some(a) {
            unpremultiply(v, filter.plane(a, width))
          } else {
            v
          }
          let v = color.clamp(min=0.0, max=maximum)
          if integer {
            v.round()
          } else {
            v
          }
        })
      }
      Repair(bad, bounds) => {
        let src = values
        let valid : ((Int32) -> Bool)? = if opacity is Some(layer) {
          let read = layer.before(ops, index, stored, normalized)
          Some(i => read(i % width, i / width) > 0.0)
        } else {
          None
        }
        // List 3, like list 2, uses linear codes for monochrome repairs.
        let normalized = !stored
        let dst = FixedArray::make(src.length(), 0.0)
        for i, v in src {
          let value = if bad.defective(i, v, normalized) &&
            valid.map_or(true, defined => defined(i)) {
            bad.repair(
              i % width,
              i / width,
              bounds,
              width,
              integer,
              j => src[j],
              normalized~,
              valid?,
            )
          } else {
            v
          }
          dst[i] = value.clamp(min=0.0, max=maximum)
        }
        values = dst
      }
      Multiply(m) if normalized => m.apply(values, width, height, sample=c)
      _ => {
        let float_table = stored && !integer
        for y in 0..<height {
          for x in 0..<width {
            let i = y * width + x
            let v = if float_table &&
              op is Lookup(area, _) &&
              area.applies(x, y, c) {
              op.value(x, y, width, height, c, 1.0, values[i], false)
            } else {
              op.value(x, y, width, height, c, maximum, values[i], stored)
            }
            values[i] = if integer { v.round() } else { v }
          }
        }
      }
    }
  }
  values
}

///|
// Keep the original sensor buffer immutable. The common single Bayer
// repair needs no extra stored-code copy. Other list-1 combinations use
// the result of each preceding instruction, including repeated repairs.
fn RawImage::normalized(
  self : RawImage,
  plan : OpcodePlan,
  sample : Int32,
  opacity? : Opacity,
  region? : Rect,
) -> FixedArray[Double] raise DngError {
  let m = self.meta
  let active = m.active
  let scale = 1.0 / (m.white_levels[sample] - m.black_max[sample])
  let step = m.samples_per_pixel
  let bad = match plan.stored {
    [Repair(b, _)] if m.sample_format == 1 && opacity is None => Some(b)
    _ => None
  }
  let codes = if plan.stored.is_empty() || bad is Some(_) {
    None
  } else {
    let values = FixedArray::makei(m.width * m.height, i => {
      self.data[i * step + sample]
    })
    Some(
      apply_plane(
        values,
        { x: 0, y: 0, width: m.width, height: m.height, },
        plan.stored,
        sample,
        if m.bits > 16 {
          4294967295.0
        } else {
          65535.0
        },
        stored=true,
        integer=m.sample_format == 1,
        opacity?,
      ),
    )
  }
  let marker = bad.bind(b => b.marker_code())
  let area = region.unwrap_or(active.raster())
  let values = FixedArray::make(area.width * area.height, 0.0)
  if step == 1 &&
    plan.stored.is_empty() &&
    self.cell_levels() &&
    self.data is U16(samples) {
    m.load_cells(samples, area, values, [1.0, 1.0, 1.0, 1.0])
  } else {
    for y in area.y..<(area.y + area.height) {
      let source = (y + active.y) * plan.raw.width + active.x
      let dest = (y - area.y) * area.width - area.x
      for x in area.x..<(area.x + area.width) {
        let code = if codes is Some(a) {
          a[source + x]
        } else {
          let stored = self.data[(source + x) * step + sample]
          if marker is Some(value) &&
            stored == value.to_double() &&
            bad is Some(b) {
            self.repair(x + active.x, y + active.y, b, sample)
          } else {
            stored
          }
        }
        let linear = self.linear_code(code)
        values[dest + x] = normalize_site(
          linear,
          m.black_level(x, y, sample),
          scale,
        )
      }
    }
  }
  if bad is Some(b) && b.marker is None {
    for i in b.sites.keys() {
      let x = i % m.width - active.x
      let y = i / m.width - active.y
      if x >= area.x &&
        x < area.x + area.width &&
        y >= area.y &&
        y < area.y + area.height {
        let code = self.repair(x + active.x, y + active.y, b, sample)
        let v = self.linear_code(code)
        values[(y - area.y) * area.width + x - area.x] = normalize_site(
          v,
          m.black_level(x, y, sample),
          scale,
        )
      }
    }
  }
  if region is Some(_) {
    // A bounded request is available only for point operations. Their
    // coordinates, including pitch and gain-map spacing, remain global.
    for op in plan.linear {
      if op is Multiply(map) {
        map.apply(values, active.width, active.height, sample~, region?)
        continue
      }
      for j in 0..<area.height {
        for i in 0..<area.width {
          let k = j * area.width + i
          values[k] = op.value(
            i + area.x,
            j + area.y,
            active.width,
            active.height,
            sample,
            1.0,
            values[k],
            false,
          )
        }
      }
    }
    return values
  }
  apply_plane(
    values,
    active.raster(),
    plan.linear,
    sample,
    1.0,
    normalized=true,
    opacity?,
  )
}

///|
// A non-monotone row footprint or more than one warp cannot reuse a ring
// of source rows. Reconstruct once in scan order (including AHD), then
// process each camera plane without retaining every intermediate image.
fn Reconstruction::corrected(
  self : Reconstruction,
  plan : OpcodePlan,
  meta : Metadata,
  gains : Array[Double],
  opacity? : Opacity,
) -> Reconstruction raise DngError {
  let channels = meta.color_planes
  let b = plan.sensor
  let n = b.width * b.height
  guard n <= 150_000_000 / channels else {
    raise Unsupported("too many samples for buffered lens correction")
  }
  let planes = Array::makei(channels, _ => FixedArray::make(n, 0.0))
  for y in 0..<b.height {
    self.prepare(y)
    for x in 0..<b.width {
      let i = y * b.width + x
      if channels != 3 {
        for c in 0..<channels {
          planes[c][i] = self.channel(x, y, c)
        }
      } else {
        let RGB(r, g, blue) = self.pixel(x, y)
        planes[0][i] = r
        planes[1][i] = g
        planes[2][i] = blue
      }
    }
  }
  for c in 0..<channels {
    planes[c] = apply_plane(
      planes[c],
      b,
      plan.rgb,
      meta.opcode_plane(c),
      gains[c],
      opacity?,
    )
  }
  Buffered(planes, plan.bounds.width)
}
