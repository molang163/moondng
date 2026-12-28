// SPDX-License-Identifier: Apache-2.0

///|
/// A rectangle of interleaved linear RGB, with values that can fall below zero
/// or exceed one. Each pixel spans `step` photograph pixels per side, so
/// overviews and full-resolution tiles share the same coordinates.
///
/// ```mbt check
/// test {
///   let tile = @edit.Scene::new(1, 1, [0.25, 0.5, 1.25], x=20.0, y=8.0)
///   assert_eq(tile.average(20.5, 8.5, 0)[2], 1.25)
/// }
/// ```
pub struct Scene {
  width : Int32
  height : Int32
  x : Double
  y : Double
  step : Double
  priv pyramid : Bool
  priv levels : Array[Level]
}

///|
priv struct Level {
  width : Int32
  height : Int32
  data : FixedArray[Float]
}

///|
/// Wrap row-major RGB data at photograph pixel coordinates `(x, y)` without
/// copying it. Keep the pixels unchanged while using the scene. Unless
/// `pyramid=false`, each smaller level is averaged from the previous one
/// the first time a view needs it.
/// Aborts unless both dimensions are positive and the array contains exactly
/// three values per pixel.
///
/// ```mbt check
/// test {
///   let pixels = FixedArray::make(4 * 2 * 3, 0.5F)
///   let overview = @edit.Scene::new(4, 2, pixels, step=2.0, pyramid=false)
///   assert_eq(overview.width.to_double() * overview.step, 8.0)
/// }
/// ```
pub fn Scene::new(
  width : Int32,
  height : Int32,
  data : FixedArray[Float],
  x~ : Double = 0.0,
  y~ : Double = 0.0,
  step~ : Double = 1.0,
  pyramid~ : Bool = true,
) -> Scene {
  guard width > 0 && height > 0 && data.length() == width * height * 3 else {
    abort("a scene needs three values for every pixel")
  }
  { width, height, x, y, step, pyramid, levels: [{ width, height, data, }], }
}

///|
/// Average 2×2 pixels. An odd last row or column averages with itself.
fn Level::halve(self : Level) -> Level {
  let width = (self.width + 1) / 2
  let height = (self.height + 1) / 2
  let src = self.data
  let data = FixedArray::make(width * height * 3, 0.0F)
  for y in 0..<height {
    let upper = 2 * y * self.width * 3
    let lower = (2 * y + 1).min(self.height - 1) * self.width * 3
    for x in 0..<width {
      let left = 2 * x * 3
      let right = (2 * x + 1).min(self.width - 1) * 3
      let i = (y * width + x) * 3
      for c in 0..<3 {
        data[i + c] = 0.25F *
          (
            src[upper + left + c] +
            src[upper + right + c] +
            src[lower + left + c] +
            src[lower + right + c]
          )
      }
    }
  }
  { width, height, data, }
}

///|
/// Return the mean red, green and blue values in a square centered at
/// photograph coordinates `(x, y)`. The radius `reach` counts scene pixels and
/// the window repeats edge pixels when it extends outside the scene.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(2, 1, [0.0, 0.0, 0.0, 0.75, 0.0, 0.0])
///   assert_eq(scene.average(0.5, 0.5, 1)[0], 0.25)
/// }
/// ```
pub fn Scene::average(
  self : Scene,
  x : Double,
  y : Double,
  reach : Int32,
) -> FixedArray[Double] {
  let level = self.levels[0]
  let cx = ((x - self.x) / self.step).floor().to_int()
  let cy = ((y - self.y) / self.step).floor().to_int()
  let sum = [0.0, 0.0, 0.0]
  let mut count = 0
  for v in (cy - reach)..<=(cy + reach) {
    for u in (cx - reach)..<=(cx + reach) {
      let i = (
          v.clamp(min=0, max=level.height - 1) * level.width +
          u.clamp(min=0, max=level.width - 1)
        ) *
        3
      for c in 0..<3 {
        sum[c] += level.data[i + c].to_double()
      }
      count += 1
    }
  }
  FixedArray::makei(3, c => sum[c] / count.to_double())
}

///|
/// Mirror the photograph, turn it clockwise in quarter turns and crop it. The
/// crop center and size are fractions of the turned photograph, and `angle`
/// rotates the crop clockwise in degrees around its center.
///
/// ```mbt check
/// test {
///   let middle = { ..@edit.Geometry::whole(), width: 0.5, height: 0.5, }
///   assert_eq(middle.output_size(800, 600), (400, 300))
/// }
/// ```
#derive(Eq, Debug)
pub(all) struct Geometry {
  mirror : Bool
  quarter_turns : Int32
  angle : Double
  center_x : Double
  center_y : Double
  width : Double
  height : Double
}

///|
/// Return the full photograph with no mirror, rotation, straightening or crop.
///
/// ```mbt check
/// test {
///   let full = @edit.Geometry::whole()
///   assert_eq(full.output_size(800, 600), (800, 600))
/// }
/// ```
pub fn Geometry::whole() -> Geometry {
  {
    mirror: false,
    quarter_turns: 0,
    angle: 0.0,
    center_x: 0.5,
    center_y: 0.5,
    width: 1.0,
    height: 1.0,
  }
}

///|
/// An affine transform from finished pixel edges to original photograph pixel
/// edges. The source coordinates are `a*x + b*y + tx` and `c*x + d*y + ty`.
///
/// ```mbt check
/// test {
///   let m = @edit.Geometry::whole().flip().mapping(800, 600)
///   assert_eq(m.a * 100.0 + m.tx, 700.0)
/// }
/// ```
#derive(Eq, Debug)
pub struct Mapping {
  a : Double
  b : Double
  c : Double
  d : Double
  tx : Double
  ty : Double
}

///|
/// Return the finished width and height in pixels after rotation and cropping.
/// Each dimension rounds to the nearest pixel with a minimum of one.
///
/// ```mbt check
/// test {
///   let portrait = @edit.Geometry::whole().rotate(1)
///   assert_eq(portrait.output_size(800, 600), (600, 800))
/// }
/// ```
pub fn Geometry::output_size(
  self : Geometry,
  width : Int32,
  height : Int32,
) -> (Int32, Int32) {
  let (w, h) = if self.quarter_turns % 2 == 0 {
    (width, height)
  } else {
    (height, width)
  }
  (
    (w.to_double() * self.width).round().to_int().max(1),
    (h.to_double() * self.height).round().to_int().max(1),
  )
}

///|
/// Build the transform from finished coordinates back to the original
/// photograph, given its full width and height in pixels.
///
/// ```mbt check
/// test {
///   let square = @edit.Geometry::whole().with_ratio(1.0, 800, 600)
///   let m = square.mapping(800, 600)
///   assert_eq((m.tx, m.ty), (100.0, 0.0))
/// }
/// ```
pub fn Geometry::mapping(
  self : Geometry,
  width : Int32,
  height : Int32,
) -> Mapping {
  let (out_width, out_height) = self.output_size(width, height)
  let w = width.to_double()
  let h = height.to_double()
  let turns = (self.quarter_turns % 4 + 4) % 4
  let (across, down) = if turns % 2 == 0 { (w, h) } else { (h, w) }
  let (cos, sin) = if self.angle == 0.0 {
    (1.0, 0.0)
  } else {
    let t = self.angle * @math.PI / 180.0
    (@math.cos(t), @math.sin(t))
  }
  // Output to the turned photograph.
  let half_x = out_width.to_double() * 0.5
  let half_y = out_height.to_double() * 0.5
  let px = self.center_x * across - cos * half_x + sin * half_y
  let py = self.center_y * down - sin * half_x - cos * half_y
  // Undo the quarter turns, then the mirror.
  let (a, b, c, d, tx, ty) = match turns {
    0 => (cos, -sin, sin, cos, px, py)
    1 => (sin, cos, -cos, sin, py, h - px)
    2 => (-cos, sin, -sin, -cos, w - px, h - py)
    _ => (-sin, -cos, cos, -sin, w - py, px)
  }
  let (a, b, tx) = if self.mirror { (-a, -b, w - tx) } else { (a, b, tx) }
  // Snap to whole pixels in the source, so half-pixel ties always select
  // the same row or column, even after a flip. Allow for rounding in 1-x.
  if self.angle == 0.0 {
    {
      a,
      b,
      c,
      d,
      tx: (tx + 0.5 + 1.0e-9).floor(),
      ty: (ty + 0.5 + 1.0e-9).floor(),
    }
  } else {
    { a, b, c, d, tx, ty, }
  }
}

///|
/// A rectangle of scene-linear pixels resampled before tone and color edits.
/// The origin is in finished pixels and `scale` counts raster pixels per
/// finished pixel.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(4, 2, FixedArray::make(24, 0.5F))
///   let map = @edit.Geometry::whole().mapping(4, 2)
///   let view = scene.view(map, 2, 1, scale=0.5)
///   assert_eq(view.width.to_double() / view.scale, 4.0)
/// }
/// ```
pub struct View {
  width : Int32
  height : Int32
  x : Double
  y : Double
  scale : Double
  priv mapping : Mapping
  priv data : FixedArray[Float]
  priv mut light_removed : Removed?
  priv mut color_removed : Removed?
}

///|
/// Resample the scene into a raster of the given dimensions, starting at `(x,
/// y)` in finished pixels. Areas outside the scene repeat its border.
///
/// ```mbt check
/// test {
///   let scene = @edit.Scene::new(4, 2, FixedArray::make(24, 0.5F))
///   let map = @edit.Geometry::whole().rotate(1).mapping(4, 2)
///   let bottom = scene.view(map, 2, 2, y=2.0)
///   assert_eq(bottom.y, 2.0)
/// }
/// ```
pub fn Scene::view(
  self : Scene,
  mapping : Mapping,
  width : Int32,
  height : Int32,
  x~ : Double = 0.0,
  y~ : Double = 0.0,
  scale~ : Double = 1.0,
) -> View {
  let data = FixedArray::make(width * height * 3, 0.0F)
  let m = mapping
  // Raster pixels per output pixel decide which level to read.
  let ratio = (m.a * m.d - m.b * m.c).abs().sqrt() / (scale * self.step)
  let mut n = 0
  let mut size = 1.0
  while self.pyramid && ratio > 2.0 * size {
    if n + 1 == self.levels.length() {
      let last = self.levels[n]
      if last.width.max(last.height) <= 16 {
        break
      }
      self.levels.push(last.halve())
    }
    n += 1
    size *= 2.0
  }
  let level = self.levels[n]
  let unit = 1.0 / (self.step * size)
  let dx = (m.a / scale * unit, m.c / scale * unit)
  let dy = (m.b / scale * unit, m.d / scale * unit)
  let origin = (
    (m.a * x + m.b * y + m.tx - self.x) * unit,
    (m.c * x + m.d * y + m.ty - self.y) * unit,
  )
  let spread = ratio / size
  // An unrotated 1:1 strip is already on the output grid. Keep the
  // edge-clamping sampler for margins extending past the photograph.
  let copy = dx == (1.0, 0.0) &&
    dy == (0.0, 1.0) &&
    origin.0 == origin.0.floor() &&
    origin.1 == origin.1.floor() &&
    origin.0 >= 0.0 &&
    origin.1 >= 0.0 &&
    origin.0 + width.to_double() <= level.width.to_double() &&
    origin.1 + height.to_double() <= level.height.to_double()
  // A turned picture at full size would lose sharpness with bilinear weights.
  let cubic = m.a != 0.0 && m.b != 0.0 && spread > 0.7 && spread < 1.4
  // For an axis-aligned reduction every row uses the same two samples per
  // column. Compute their clamped offsets and weights just once.
  let columns = if spread > 1.01 && dx.1 == 0.0 && dy.0 == 0.0 {
    FixedArray::makei(width * 2, i => {
      let u = i.to_double() * 0.5 + 0.25
      axis_sample(origin.0 + dx.0 * u, level.width, 3)
    })
  } else {
    []
  }
  for j in 0..<height {
    let v = j.to_double() + 0.5
    let sx = origin.0 + dy.0 * v
    let sy = origin.1 + dy.1 * v
    let row = j * width * 3
    if copy {
      level.data.blit_to(
        data,
        src_offset=((origin.1.to_int() + j) * level.width + origin.0.to_int()) *
          3,
        dst_offset=row,
        len=width * 3,
      )
    } else if cubic {
      for i in 0..<width {
        let u = i.to_double() + 0.5
        level.cubic(sx + dx.0 * u, sy + dx.1 * u, data, row + i * 3)
      }
    } else if columns.length() > 0 {
      let top = axis_sample(sy + dy.1 * -0.25, level.height, level.width * 3)
      let bottom = axis_sample(sy + dy.1 * 0.25, level.height, level.width * 3)
      for i in 0..<width {
        let left = columns[i * 2]
        let right = columns[i * 2 + 1]
        let at = row + i * 3
        level.blend(left, top, 0.25F, data, at)
        level.blend(right, top, 0.25F, data, at)
        level.blend(left, bottom, 0.25F, data, at)
        level.blend(right, bottom, 0.25F, data, at)
      }
    } else if spread > 1.01 {
      // Four bilinear reads inside the footprint keep fine lines from
      // flickering between two levels.
      for i in 0..<width {
        let u = i.to_double() + 0.5
        for k in 0..<4 {
          let p = if (k & 1) == 0 { -0.25 } else { 0.25 }
          let q = if k < 2 { -0.25 } else { 0.25 }
          level.bilinear(
            sx + dx.0 * (u + p) + dy.0 * q,
            sy + dx.1 * (u + p) + dy.1 * q,
            0.25F,
            data,
            row + i * 3,
          )
        }
      }
    } else {
      for i in 0..<width {
        let u = i.to_double() + 0.5
        level.bilinear(sx + dx.0 * u, sy + dx.1 * u, 1.0F, data, row + i * 3)
      }
    }
  }
  {
    width,
    height,
    x,
    y,
    scale,
    mapping,
    data,
    light_removed: None,
    color_removed: None,
  }
}

///|
#valtype
priv struct AxisSample {
  offset : Int32
  next : Int32
  weight : Float
}

///|
fn axis_sample(position : Double, size : Int32, stride : Int32) -> AxisSample {
  let p = (position - 0.5).clamp(min=0.0, max=(size - 1).to_double())
  let i = p.to_int()
  {
    offset: i * stride,
    next: if i + 1 < size {
      stride
    } else {
      0
    },
    weight: Float::from_double(p - i.to_double()),
  }
}

///|
/// Add a weighted bilinear sample at pixel-edge coordinates.
fn Level::bilinear(
  self : Level,
  x : Double,
  y : Double,
  weight : Float,
  dst : FixedArray[Float],
  at : Int32,
) -> Unit {
  self.blend(
    axis_sample(x, self.width, 3),
    axis_sample(y, self.height, self.width * 3),
    weight,
    dst,
    at,
  )
}

///|
fn Level::blend(
  self : Level,
  x : AxisSample,
  y : AxisSample,
  weight : Float,
  dst : FixedArray[Float],
  at : Int32,
) -> Unit {
  let i = x.offset + y.offset
  let (fx, fy) = (x.weight, y.weight)
  let (right, below) = (x.next, y.next)
  let data = self.data
  for c in 0..<3 {
    let p = data[i + c]
    let q = data[i + below + c]
    let upper = p + fx * (data[i + right + c] - p)
    let lower = q + fx * (data[i + below + right + c] - q)
    dst[at + c] += weight * (upper + fy * (lower - upper))
  }
}

///|
/// Catmull-Rom weights for the four pixels around a fraction.
fn cubic_weights(t : Float) -> (Float, Float, Float, Float) {
  let t2 = t * t
  let t3 = t2 * t
  (
    0.5F * (2.0F * t2 - t3 - t),
    0.5F * (3.0F * t3 - 5.0F * t2 + 2.0F),
    0.5F * (4.0F * t2 - 3.0F * t3 + t),
    0.5F * (t3 - t2),
  )
}

///|
fn Level::cubic(
  self : Level,
  x : Double,
  y : Double,
  dst : FixedArray[Float],
  at : Int32,
) -> Unit {
  let u = (x - 0.5).clamp(min=0.0, max=(self.width - 1).to_double())
  let v = (y - 0.5).clamp(min=0.0, max=(self.height - 1).to_double())
  let left = u.to_int()
  let top = v.to_int()
  let (a0, a1, a2, a3) = cubic_weights(Float::from_double(u - left.to_double()))
  let (b0, b1, b2, b3) = cubic_weights(Float::from_double(v - top.to_double()))
  let x0 = (left - 1).max(0) * 3
  let x1 = left * 3
  let x2 = (left + 1).min(self.width - 1) * 3
  let x3 = (left + 2).min(self.width - 1) * 3
  let stride = self.width * 3
  let y0 = (top - 1).max(0) * stride
  let y1 = top * stride
  let y2 = (top + 1).min(self.height - 1) * stride
  let y3 = (top + 2).min(self.height - 1) * stride
  let d = self.data
  for c in 0..<3 {
    let p = a0 * d[y0 + x0 + c] +
      a1 * d[y0 + x1 + c] +
      a2 * d[y0 + x2 + c] +
      a3 * d[y0 + x3 + c]
    let q = a0 * d[y1 + x0 + c] +
      a1 * d[y1 + x1 + c] +
      a2 * d[y1 + x2 + c] +
      a3 * d[y1 + x3 + c]
    let r = a0 * d[y2 + x0 + c] +
      a1 * d[y2 + x1 + c] +
      a2 * d[y2 + x2 + c] +
      a3 * d[y2 + x3 + c]
    let s = a0 * d[y3 + x0 + c] +
      a1 * d[y3 + x1 + c] +
      a2 * d[y3 + x2 + c] +
      a3 * d[y3 + x3 + c]
    dst[at + c] = b0 * p + b1 * q + b2 * r + b3 * s
  }
}
