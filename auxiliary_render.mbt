// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

///|
fn AuxiliaryInfo::code_scale(self : AuxiliaryInfo) -> Double {
  if self.sample_format == 3 {
    1.0
  } else {
    1.0 / (0xffff_ffffU >> (32 - self.bits)).to_double()
  }
}

///|
/// Return the distance at zero-based column `x` and row `y` in the stored
/// depth map, in the units of `Metadata.depth`. Unknown distances, non-depth
/// images and out-of-bounds coordinates return `None`.
///
/// ```mbt check
/// test {
///   let preview = @moondng.decode_auxiliary(example_dng())
///   assert_eq(preview.distance_at(0, 0), None)
/// }
/// ```
pub fn AuxiliaryImage::distance_at(
  self : AuxiliaryImage,
  x : Int32,
  y : Int32,
) -> Double? {
  let a = self.info
  guard a.role is (Depth | ReducedDepth) &&
    self.reference is Some((main, _)) &&
    main.depth is Some(d) &&
    x >= 0 &&
    y >= 0 &&
    x < a.width &&
    y < a.height else {
    return None
  }
  d.distance(self.data[y * a.width + x] / ((1 << a.bits) - 1).to_double())
}

///|
// Transparency covers the stored sensor. Depth covers the same field of
// view at its own resolution. Semantic masks can omit a zero border.
fn AuxiliaryImage::plane(
  self : AuxiliaryImage,
  meta : Metadata,
) -> SemanticMask raise DngError {
  let a = self.info
  let active = if a.role is (Transparency | ReducedTransparency) {
    guard a.width == meta.width &&
      a.height == meta.height &&
      self.reference is Some((owner, _)) &&
      owner.ifd_offset == meta.ifd_offset &&
      owner.ifd_offset64 == meta.ifd_offset64 else {
      raise InvalidOption("transparency mask belongs to a different image")
    }
    Rect::{ x: 0, y: 0, width: a.width, height: a.height, }
  } else {
    guard a.role is (Semantic | Depth | ReducedDepth) else {
      raise InvalidOption("alignment requires a mask or depth map")
    }
    meta.active
  }
  let area = a.mask_sub_area
  {
    name: a.semantic_name,
    mapping: None,
    active,
    width: a.width,
    height: a.height,
    left: if area.is_empty() {
      0.0
    } else {
      area[1]
    },
    top: if area.is_empty() {
      0.0
    } else {
      area[0]
    },
    full_width: if area.is_empty() {
      a.width.to_double()
    } else {
      area[2]
    },
    full_height: if area.is_empty() {
      a.height.to_double()
    } else {
      area[3]
    },
    data: self.data,
    scale: a.code_scale(),
  }
}

///|
// For coverage, use the green coordinate of the optical correction,
// preserving fractional positions that source_position rounds for a probe.
priv struct Opacity {
  plane : SemanticMask
  meta : Metadata
  plan : OpcodePlan
  sensor : Bool
  channel : Int32
}

///|
fn Opacity::new(
  layer : AuxiliaryImage,
  meta : Metadata,
  plan : OpcodePlan,
  sensor : Bool,
  sample : Int32,
) -> Opacity raise DngError {
  {
    plane: layer.plane(meta),
    meta,
    plan,
    sensor,
    channel: if meta.bayer == NoCFA {
      (meta.samples_per_pixel - 1).min(1)
    } else {
      sample
    },
  }
}

///|
fn Opacity::at(self : Opacity, x : Int32, y : Int32) -> Double {
  let p = WarpPoint::{ u: x.to_double(), v: y.to_double(), }
  let sensor = if self.sensor {
    p
  } else {
    p.backwards(self.plan.rgb, self.meta.opcode_plane(1))
  }
  let site = sensor.stored_point(self.meta, self.plan, self.channel)
  self.plane.weight(site.u + 0.5, site.v + 0.5)
}

///|
fn Opacity::integrate(self : Opacity, fx : Footprint, fy : Footprint) -> Double {
  let mut sum = 0.0
  for y in fy.first..<fy.end {
    let mut row = 0.0
    for x in fx.first..<fx.end {
      row += self.at(x, y) * fx.weight(x)
    }
    sum += row * fy.weight(y)
  }
  sum
}

///|
fn AuxiliaryImage::aligned_plane(
  self : AuxiliaryImage,
  bits : Int32,
  orientation : Int32?,
  best : Bool,
  lens : Bool,
) -> Image raise DngError {
  guard self.reference is Some((m, corrections)) else {
    raise InvalidOption("alignment requires a matching RAW image")
  }
  let plan = corrections.select(lens)
  guard m.render_geometry(best, lens~) is Some(g) &&
    g.bounds.layout(orientation.unwrap_or(m.orientation)) is Some(layout) else {
    raise InvalidOption("invalid alignment geometry or orientation")
  }
  let plane = self.plane(m).for_output(m, plan, false, 0)
  let alpha = self.info.role is (Transparency | ReducedTransparency)
  let coverage = if alpha {
    Some(Opacity::new(self, m, plan, false, 0))
  } else {
    None
  }
  let horizontal = if alpha {
    footprints(
      g.x - m.active.x.to_double(),
      g.width,
      g.bounds.width,
      m.active.width,
    )
  } else {
    []
  }
  let stride = 3 * (bits / 8)
  let max_code = (1 << bits) - 1
  let pixels = FixedArray::make(layout.width * layout.height * stride, b'\x00')
  for y in 0..<g.bounds.height {
    let fy = footprint(
      g.y - m.active.y.to_double(),
      g.height,
      g.bounds.height,
      m.active.height,
      y,
    )
    let v = g.y + plan.bounds.y.to_double() + (y.to_double() + 0.5) * g.step_y
    let row = layout.origin + y * layout.step_y
    for x in 0..<g.bounds.width {
      let value = if coverage is Some(opacity) {
        opacity.integrate(horizontal[x], fy)
      } else {
        let u = g.x +
          plan.bounds.x.to_double() +
          (x.to_double() + 0.5) * g.step_x
        plane.weight(u, v)
      }
      store_rgb(
        pixels,
        (row + x * layout.step_x) * stride,
        bits,
        true,
        max_code,
        value,
        value,
        value,
      )
    }
  }
  {
    width: layout.width,
    height: layout.height,
    bits,
    pixels: Bytes::from_array(pixels[:]),
    stage: Sensor,
    tone: Linear,
    alpha: None,
    preview: None,
  }
}

///|
/// Render an 8- or 16-bit RGB image using the layer's orientation by default.
/// Masks and depth maps render as linear grayscale, with `align=true` mapping
/// them to the camera crop. Rendered previews use their own profile.
/// Use `camera_image` for additional RAW controls.
///
/// Invalid depth, orientation or alignment options raise `InvalidOption`.
/// Malformed input raises `Invalid`, and unsupported rendering features
/// raise `Unsupported`.
///
/// ```mbt check
/// test {
///   let preview = @moondng.decode_auxiliary(example_dng())
///   let image = preview.develop(bits=16)
///   assert_eq(image.pixels.length(), 6) // One RGB pixel
/// }
/// ```
pub fn AuxiliaryImage::develop(
  self : AuxiliaryImage,
  bits~ : Int32 = 8,
  orientation? : Int32,
  align~ : Bool = false,
  best_quality~ : Bool = false,
  lens~ : Bool = true,
) -> Image raise DngError {
  guard bits is (8 | 16) else {
    raise InvalidOption("output depth must be 8 or 16 bits")
  }
  if align {
    return self.aligned_plane(bits, orientation, best_quality, lens)
  }
  if self.camera_image is Some(raw) {
    return raw.develop(bits~, orientation?, best_quality~, lens~)
  }
  let a = self.info
  let bounds = Rect::{ x: 0, y: 0, width: a.width, height: a.height, }
  guard bounds.layout(orientation.unwrap_or(a.orientation)) is Some(layout) else {
    raise InvalidOption("orientation must be between 1 and 8")
  }
  let color = match self.color {
    Some(Err(e)) => raise e
    Some(Ok(c)) => Some(c)
    None => None
  }
  let stride = 3 * (bits / 8)
  let max_code = (1 << bits) - 1
  let scale = a.code_scale()
  let pixels = FixedArray::make(layout.width * layout.height * stride, b'\x00')
  let values = FixedArray::make(3, 0.0)
  let n = a.samples_per_pixel
  for y in 0..<a.height {
    let row = layout.origin + y * layout.step_y
    for x in 0..<a.width {
      let j = (y * a.width + x) * n
      let dest = (row + x * layout.step_x) * stride
      if color is Some((c, chroma)) {
        if chroma is Some(k) {
          // Lossless preview data remains YCbCr for sample export.
          let (r, g, b) = k.rgb(
            self.data[j],
            self.data[j + 1],
            self.data[j + 2],
          )
          values[0] = r
          values[1] = g
          values[2] = b
        } else {
          for i in 0..<n {
            let value = (self.data[j + i] * scale).clamp(min=0.0, max=1.0)
            values[i] = if a.photometric == 0 { 1.0 - value } else { value }
          }
        }
        if c is SRGB {
          // Already sRGB. Bypass a redundant inverse/forward roundtrip.
          store_rgb(
            pixels,
            dest,
            bits,
            true,
            max_code,
            values[0],
            values[1],
            values[2],
          )
        } else {
          let RGB(r, g, b) = c.apply(values)
          store_rgb(pixels, dest, bits, false, max_code, r, g, b)
        }
      } else {
        let v = self.data[j] * scale
        store_rgb(pixels, dest, bits, true, max_code, v, v, v)
      }
    }
  }
  let linear = color is None
  {
    width: layout.width,
    height: layout.height,
    bits,
    pixels: Bytes::from_array(pixels[:]),
    stage: if linear {
      Sensor
    } else {
      SRGB
    },
    tone: if linear {
      Linear
    } else {
      Clip
    },
    alpha: None,
    preview: None,
  }
}
