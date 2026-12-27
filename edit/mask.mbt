// SPDX-License-Identifier: Apache-2.0

///|
/// A mask covering the whole photograph, often at reduced resolution. Each
/// weight ranges from zero for no effect to one for the full adjustment.
///
/// ```mbt check
/// test {
///   let mask = @edit.Bitmap::new(1, 2, [1.0, 0.0])
///   let photo = @edit.Photo::new(400, 800, masks={ "sky": mask })
///   assert_eq(photo.masks["sky"].height, 2)
/// }
/// ```
pub struct Bitmap {
  width : Int32
  height : Int32
  priv data : FixedArray[Float]
}

///|
/// Wrap a row-major array of mask weights without copying it. Aborts unless
/// both dimensions are positive and the array has one weight per pixel.
///
/// ```mbt check
/// test {
///   let ramp = @edit.Bitmap::new(3, 1, [0.0, 0.5, 1.0])
///   assert_eq((ramp.width, ramp.height), (3, 1))
/// }
/// ```
pub fn Bitmap::new(
  width : Int32,
  height : Int32,
  data : FixedArray[Float],
) -> Bitmap {
  guard width > 0 && height > 0 && data.length() == width * height else {
    abort("a bitmap needs one weight for every pixel")
  }
  { width, height, data, }
}

///|
/// Longer side of a painted bitmap.
const BRUSH_EDGE : Int32 = 1024

///|
/// Paint a mask for the given photograph dimensions, limiting its longer side
/// to 1,024 pixels. The strongest touch wins within each stroke, and later
/// strokes add to or erase earlier ones.
///
/// ```mbt check
/// test {
///   let dot : @edit.Stroke = {
///     points: [{ x: 0.5, y: 0.5, }],
///     radius: 0.1,
///     softness: 0.5,
///     erase: false,
///   }
///   let mask = @edit.Bitmap::paint([dot], 2048, 1024)
///   assert_eq((mask.width, mask.height), (1024, 512))
/// }
/// ```
pub fn Bitmap::paint(
  strokes : Array[Stroke],
  width : Int32,
  height : Int32,
) -> Bitmap {
  let edge = width.max(height).to_double()
  let scale = (BRUSH_EDGE.to_double() / edge).min(1.0)
  let w = (width.to_double() * scale).round().to_int().max(1)
  let h = (height.to_double() * scale).round().to_int().max(1)
  let map = Bitmap::new(w, h, FixedArray::make(w * h, 0.0F))
  for stroke in strokes {
    map.add(stroke)
  }
  map
}

///|
/// Paint one more stroke.
fn Bitmap::add(self : Bitmap, stroke : Stroke) -> Unit {
  let w = self.width
  let h = self.height
  let data = self.data
  let radius = (stroke.radius * w.max(h).to_double()).max(0.5)
  // A tiny stroke can pass between all four neighbouring pixel centers.
  // Widen its falloff on both sides to approximate partial pixel coverage.
  let spread = (1.0 - radius).max(0.0)
  let core = radius * (1.0 - stroke.softness) - spread
  let radius = radius + spread
  let mut left = w
  let mut top = h
  let mut right = -1
  let mut bottom = -1
  for p in stroke.points {
    left = left.min((p.x * w.to_double() - radius).floor().to_int().max(0))
    top = top.min((p.y * h.to_double() - radius).floor().to_int().max(0))
    right = right.max((p.x * w.to_double() + radius).ceil().to_int().min(w - 1))
    bottom = bottom.max(
      (p.y * h.to_double() + radius).ceil().to_int().min(h - 1),
    )
  }
  if left > right || top > bottom {
    return
  }
  let across = right - left + 1
  let touch = FixedArray::make(across * (bottom - top + 1), 0.0F)
  let points = stroke.points
  for i in 0..<points.length() {
    let q = points[i]
    let p = if i > 0 { points[i - 1] } else { q }
    let px = p.x * w.to_double()
    let py = p.y * h.to_double()
    let dx = q.x * w.to_double() - px
    let dy = q.y * h.to_double() - py
    let size = dx * dx + dy * dy
    let x0 = (px.min(px + dx) - radius).floor().to_int().max(left)
    let x1 = (px.max(px + dx) + radius).ceil().to_int().min(right)
    let y0 = (py.min(py + dy) - radius).floor().to_int().max(top)
    let y1 = (py.max(py + dy) + radius).ceil().to_int().min(bottom)
    for y in y0..<=y1 {
      let vy = y.to_double() + 0.5 - py
      for x in x0..<=x1 {
        // Distance to the segment between two samples of the pointer.
        let vx = x.to_double() + 0.5 - px
        let t = if size > 0.0 {
          ((vx * dx + vy * dy) / size).clamp(min=0.0, max=1.0)
        } else {
          0.0
        }
        let ex = vx - t * dx
        let ey = vy - t * dy
        let distance = (ex * ex + ey * ey).sqrt()
        if distance < radius {
          let v = if distance <= core {
            1.0F
          } else {
            Float::from_double(1.0 - ramp(distance, core, radius))
          }
          let k = (y - top) * across + x - left
          if v > touch[k] {
            touch[k] = v
          }
        }
      }
    }
  }
  for y in top..<=bottom {
    for x in left..<=right {
      let v = touch[(y - top) * across + x - left]
      let k = y * w + x
      data[k] = if stroke.erase {
        data[k] * (1.0F - v)
      } else {
        data[k] + v * (1.0F - data[k])
      }
    }
  }
}

///|
/// Remembers the painted bitmap of one adjustment. While a stroke is drawn,
/// only this last stroke is painted again.
priv struct Painter {
  /// Every stroke but the last.
  mut done : Array[Stroke]
  mut base : Bitmap?
  mut last : Stroke?
  mut map : Bitmap?
}

///|
fn Painter::new() -> Painter {
  { done: [], base: None, last: None, map: None, }
}

///|
fn Painter::paint(
  self : Painter,
  strokes : Array[Stroke],
  width : Int32,
  height : Int32,
) -> Bitmap {
  let count = (strokes.length() - 1).max(0)
  let done = strokes[:count].to_owned()
  let last = strokes.last()
  let same = self.done == done
  if same && self.last == last && self.map is Some(map) {
    return map
  }
  let base = if same && self.base is Some(base) {
    base
  } else {
    Bitmap::paint(done, width, height)
  }
  let map = { ..base, data: base.data.copy(), }
  if last is Some(stroke) {
    map.add(stroke)
  }
  // Callers can extend or move points in place. Keep snapshots only when
  // the corresponding bitmap is rebuilt.
  fn snapshot(stroke : Stroke) -> Stroke {
    { ..stroke, points: stroke.points.copy(), }
  }
  if !same {
    self.done = done.map(snapshot)
  }
  self.base = Some(base)
  self.last = last.map(snapshot)
  self.map = Some(map)
  map
}

///|
/// A local adjustment with its weights ready to evaluate.
priv struct MaskPlan {
  local_edit : Local
  shape : MaskShape
}

///|
priv enum MaskShape {
  /// Weight ramp along x·a + y·b + c.
  Ramp(Double, Double, Double)
  /// Ellipse coordinates u = x·a + y·b + c and v = x·d + y·e + f, then the
  /// inner radius of the soft edge.
  Ellipse(FixedArray[Double], Double)
  Painted(Bitmap, Double, Double)
  Everywhere
}

///|
/// Prepare the enabled adjustments of a photograph. A stored mask that the
/// file does not contain has no effect.
fn Edits::mask_plans(self : Edits, photo : Photo) -> Array[MaskPlan] {
  let plans = []
  for index, l in self.locals {
    if !l.enabled ||
      (
        l.exposure == 0.0 &&
        l.highlights == 0.0 &&
        l.shadows == 0.0 &&
        l.clarity == 0.0 &&
        l.warmth == 0.0 &&
        l.tint == 0.0 &&
        l.saturation == 0.0
      ) {
      continue
    }
    if photo.mask_shape(l, index) is Some(shape) {
      plans.push({ local_edit: l, shape, })
    }
  }
  plans
}

///|
/// Weights of the adjustment at `index` of the list.
fn Photo::mask_shape(self : Photo, l : Local, index : Int32) -> MaskShape? {
  let w = self.width.to_double()
  let h = self.height.to_double()
  match l.shape {
    Linear(p, q) => {
      let x = p.x * w
      let y = p.y * h
      let dx = q.x * w - x
      let dy = q.y * h - y
      let size = dx * dx + dy * dy
      if size < 1.0e-6 {
        Some(Everywhere)
      } else {
        Some(Ramp(dx / size, dy / size, -(x * dx + y * dy) / size))
      }
    }
    Radial(center, rx, ry, angle~, feather~) => {
      let t = angle * @math.PI / 180.0
      let cos = @math.cos(t)
      let sin = @math.sin(t)
      let x = center.x * w
      let y = center.y * h
      let rx = rx * w
      let ry = ry * h
      Some(
        Ellipse(
          [
            cos / rx,
            sin / rx,
            -(x * cos + y * sin) / rx,
            -sin / ry,
            cos / ry,
            (x * sin - y * cos) / ry,
          ],
          (1.0 - feather).min(0.995),
        ),
      )
    }
    Brush(strokes) => {
      while self.painters.length() <= index {
        self.painters.push(Painter::new())
      }
      let map = self.painters[index].paint(strokes, self.width, self.height)
      Some(Painted(map, map.width.to_double() / w, map.height.to_double() / h))
    }
    Stored(name) =>
      self.masks
      .get(name)
      .map(map => {
        Painted(map, map.width.to_double() / w, map.height.to_double() / h)
      })
  }
}

///|
/// Weights of one row of pixels in photograph coordinates.
fn MaskPlan::weights(
  self : MaskPlan,
  dst : FixedArray[Float],
  count : Int32,
  x : Double,
  y : Double,
  dx : Double,
  dy : Double,
) -> Unit {
  match self.shape {
    Ramp(a, b, c) => {
      let start = Float::from_double(x * a + y * b + c)
      let step = Float::from_double(dx * a + dy * b)
      for p in 0..<count {
        let t = unit(start + step * Float::from_int(p))
        dst[p] = 1.0F - t * t * (3.0F - 2.0F * t)
      }
    }
    Ellipse(m, core) => {
      let u = Float::from_double(x * m[0] + y * m[1] + m[2])
      let du = Float::from_double(dx * m[0] + dy * m[1])
      let v = Float::from_double(x * m[3] + y * m[4] + m[5])
      let dv = Float::from_double(dx * m[3] + dy * m[4])
      let core = Float::from_double(core)
      for p in 0..<count {
        let t = Float::from_int(p)
        let a = u + du * t
        let b = v + dv * t
        let size = a * a + b * b
        dst[p] = if size >= 1.0F {
          0.0F
        } else {
          1.0F - smoothstep(size.sqrt(), core, 1.0F)
        }
      }
    }
    Painted(map, sx, sy) => {
      let u = Float::from_double(x * sx - 0.5)
      let v = Float::from_double(y * sy - 0.5)
      let du = Float::from_double(dx * sx)
      let dv = Float::from_double(dy * sy)
      let right = Float::from_int(map.width - 1)
      let bottom = Float::from_int(map.height - 1)
      let data = map.data
      for p in 0..<count {
        let t = Float::from_int(p)
        let a = u + du * t
        let b = v + dv * t
        let a = if a > 0.0F { if a < right { a } else { right } } else { 0.0F }
        let b = if b > 0.0F {
          if b < bottom {
            b
          } else {
            bottom
          }
        } else {
          0.0F
        }
        let left = a.to_int()
        let top = b.to_int()
        let fx = a - Float::from_int(left)
        let fy = b - Float::from_int(top)
        let i = top * map.width + left
        let j = if left + 1 < map.width { 1 } else { 0 }
        let k = if top + 1 < map.height { map.width } else { 0 }
        let upper = data[i] + fx * (data[i + j] - data[i])
        let lower = data[i + k] + fx * (data[i + k + j] - data[i + k])
        dst[p] = upper + fy * (lower - upper)
      }
    }
    Everywhere => dst.fill(1.0F, start=0, end=count)
  }
  if self.local_edit.invert {
    for p in 0..<count {
      dst[p] = 1.0F - dst[p]
    }
  }
}
