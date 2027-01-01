// SPDX-License-Identifier: Apache-2.0

///|
/// The upright crop rectangle in pixels of the straightened photograph. Its
/// upper left corner is `(x, y)`, and rotation can place its corners outside
/// the original bounds.
///
/// ```mbt check
/// test {
///   let frame : @edit.Frame = { x: 2.0, y: 0.0, width: 4.0, height: 4.0, }
///   assert_true(@edit.Geometry::whole().covers(frame, 8, 4))
/// }
/// ```
#derive(Eq, Debug)
pub(all) struct Frame {
  x : Double
  y : Double
  width : Double
  height : Double
}

///|
/// Remove the crop while keeping the mirror setting, quarter turns and
/// straightening angle.
///
/// ```mbt check
/// test {
///   let square = @edit.Geometry::whole().rotate(1).with_ratio(1.0, 8, 4)
///   assert_eq(square.uncropped().output_size(8, 4), (4, 8))
/// }
/// ```
pub fn Geometry::uncropped(self : Geometry) -> Geometry {
  { ..self, center_x: 0.5, center_y: 0.5, width: 1.0, height: 1.0, }
}

///|
fn Geometry::plane_size(
  self : Geometry,
  width : Int32,
  height : Int32,
) -> (Double, Double) {
  let (w, h) = self.uncropped().output_size(width, height)
  (w.to_double(), h.to_double())
}

///|
/// Use the same rounding for the crop frame and the scene sampler on
/// every target. A one-bit difference can change the nearest pixel.
fn crop_rotation(degrees : Double) -> (Double, Double) {
  if degrees == 0.0 {
    return (1.0, 0.0)
  }
  let t = degrees * @math.PI / 180.0
  (@correctly_rounded.cos(t), @correctly_rounded.sin(t))
}

///|
/// Turn a vector clockwise.
fn turn(x : Double, y : Double, degrees : Double) -> (Double, Double) {
  if degrees == 0.0 {
    return (x, y)
  }
  let (cos, sin) = crop_rotation(degrees)
  (cos * x - sin * y, sin * x + cos * y)
}

///|
/// Each crop side projects onto its original axis with a factor of cos(angle).
/// A tilted side can therefore be longer than the photograph along that axis.
fn crop_extent_limit(angle : Double) -> Double {
  1.0 / crop_rotation(angle).0
}

///|
/// Return the crop in pixels of the straightened photograph, given the
/// original width and height in pixels.
///
/// ```mbt check
/// test {
///   let square = @edit.Geometry::whole().with_ratio(1.0, 8, 4)
///   assert_eq(square.frame(8, 4).x, 2.0)
/// }
/// ```
pub fn Geometry::frame(self : Geometry, width : Int32, height : Int32) -> Frame {
  let (w, h) = self.plane_size(width, height)
  let (x, y) = turn(
    (self.center_x - 0.5) * w,
    (self.center_y - 0.5) * h,
    -self.angle,
  )
  let across = self.width * w
  let down = self.height * h
  {
    x: (w - across) / 2.0 + x,
    y: (h - down) / 2.0 + y,
    width: across,
    height: down,
  }
}

///|
/// Set the crop from a frame in straightened pixels and the original
/// photograph dimensions. Use `covers` first to check that the frame fits.
///
/// ```mbt check
/// test {
///   let frame : @edit.Frame = { x: 2.0, y: 1.0, width: 4.0, height: 2.0, }
///   let crop = @edit.Geometry::whole().with_frame(frame, 8, 4)
///   assert_eq(crop.output_size(8, 4), (4, 2))
/// }
/// ```
pub fn Geometry::with_frame(
  self : Geometry,
  frame : Frame,
  width : Int32,
  height : Int32,
) -> Geometry {
  let (w, h) = self.plane_size(width, height)
  let (x, y) = turn(
    frame.x + (frame.width - w) / 2.0,
    frame.y + (frame.height - h) / 2.0,
    self.angle,
  )
  {
    ..self,
    center_x: 0.5 + x / w,
    center_y: 0.5 + y / h,
    width: frame.width / w,
    height: frame.height / h,
  }
}

///|
/// Check that all four corners of a frame lie inside the straightened
/// photograph, given its original dimensions in pixels.
///
/// ```mbt check
/// test {
///   let frame : @edit.Frame = { x: 5.0, y: 0.0, width: 4.0, height: 4.0, }
///   assert_false(@edit.Geometry::whole().covers(frame, 8, 4))
/// }
/// ```
pub fn Geometry::covers(
  self : Geometry,
  frame : Frame,
  width : Int32,
  height : Int32,
) -> Bool {
  let (w, h) = self.plane_size(width, height)
  // Allow for rounding.
  let slack = 0.001
  for i in 0..<4 {
    let x = frame.x + (if i % 2 == 0 { 0.0 } else { frame.width })
    let y = frame.y + (if i < 2 { 0.0 } else { frame.height })
    let (u, v) = turn(x - w / 2.0, y - h / 2.0, self.angle)
    if u.abs() > w / 2.0 + slack || v.abs() > h / 2.0 + slack {
      return false
    }
  }
  true
}

///|
/// Move or resize a crop from a valid frame toward a target, stopping at the
/// photograph's edge. Pass the original width and height in pixels.
///
/// ```mbt check
/// test {
///   let g = @edit.Geometry::whole()
///   let start = g.with_ratio(1.0, 8, 4).frame(8, 4)
///   let end = g.reach(start, { ..start, x: 6.0, }, 8, 4)
///   assert_true((end.x - 4.0).abs() < 0.01)
/// }
/// ```
pub fn Geometry::reach(
  self : Geometry,
  from : Frame,
  to : Frame,
  width : Int32,
  height : Int32,
) -> Frame {
  fn between(t : Double) -> Frame {
    {
      x: from.x + t * (to.x - from.x),
      y: from.y + t * (to.y - from.y),
      width: from.width + t * (to.width - from.width),
      height: from.height + t * (to.height - from.height),
    }
  }

  if self.covers(to, width, height) {
    return to
  }
  // The frames inside a photograph form a convex set.
  let mut low = 0.0
  let mut high = 1.0
  for _ in 0..<40 {
    let t = (low + high) / 2.0
    if self.covers(between(t), width, height) {
      low = t
    } else {
      high = t
    }
  }
  between(low)
}

///|
/// Set the crop angle in clockwise degrees, keeping the center and aspect
/// ratio and shrinking the crop only as needed to fit. A centered crop that
/// was as large as possible at the old angle can grow to fit the new one.
///
/// ```mbt check
/// test {
///   let tilted = @edit.Geometry::whole().straighten(10.0, 800, 600)
///   assert_true(tilted.width < 1.0)
///   assert_eq(tilted.straighten(0.0, 800, 600).output_size(800, 600), (800, 600))
/// }
/// ```
pub fn Geometry::straighten(
  self : Geometry,
  angle : Double,
  width : Int32,
  height : Int32,
) -> Geometry {
  let largest = self.uncropped().shrink(self.angle, width, height)
  let start = if (self.center_x - 0.5).abs() < 1.0e-9 &&
    (self.center_y - 0.5).abs() < 1.0e-9 &&
    (self.width - largest.width).abs() < 1.0e-6 &&
    (self.height - largest.height).abs() < 1.0e-6 {
    self.uncropped()
  } else {
    self
  }
  start.shrink(angle, width, height)
}

///|
fn Geometry::shrink(
  self : Geometry,
  angle : Double,
  width : Int32,
  height : Int32,
) -> Geometry {
  let turned = { ..self, angle, }
  let full = turned.frame(width, height)
  let point = {
    x: full.x + full.width / 2.0,
    y: full.y + full.height / 2.0,
    width: 0.0,
    height: 0.0,
  }
  let frame = turned.reach(point, full, width, height)
  if frame == full {
    turned
  } else {
    {
      ..turned,
      width: turned.width * frame.width / full.width,
      height: turned.height * frame.height / full.height,
    }
  }
}

///|
/// Return the largest crop with the given width-to-height ratio that fits the
/// photograph, keeping it near the current center. Pass the original
/// dimensions in pixels.
///
/// ```mbt check
/// test {
///   let wide = @edit.Geometry::whole().with_ratio(16.0 / 9.0, 800, 600)
///   assert_eq(wide.output_size(800, 600), (800, 450))
/// }
/// ```
pub fn Geometry::with_ratio(
  self : Geometry,
  ratio : Double,
  width : Int32,
  height : Int32,
) -> Geometry {
  let (w, h) = self.plane_size(width, height)
  // Start at the bound for each side alone. shrink then fits all four corners.
  let across = w.min(h * ratio) * crop_extent_limit(self.angle)
  let down = across / ratio
  let start = { ..self.uncropped(), width: across / w, height: down / h, }
  let start = start.shrink(self.angle, width, height)
  let from = start.frame(width, height)
  let now = self.frame(width, height)
  // Move towards the old center, one direction after the other.
  let x = now.x + (now.width - from.width) / 2.0
  let y = now.y + (now.height - from.height) / 2.0
  let there = start.reach(from, { ..from, x, }, width, height)
  let there = start.reach(there, { ..there, y, }, width, height)
  start.with_frame(there, width, height)
}

///|
/// Rotate the finished picture clockwise by the given number of quarter turns.
/// Negative values turn it counterclockwise.
///
/// ```mbt check
/// test {
///   let portrait = @edit.Geometry::whole().rotate(-1)
///   assert_eq(portrait.output_size(800, 600), (600, 800))
/// }
/// ```
pub fn Geometry::rotate(self : Geometry, quarters : Int32) -> Geometry {
  let mut g = self
  for _ in 0..<((quarters % 4 + 4) % 4) {
    g = {
      ..g,
      quarter_turns: (g.quarter_turns + 1) % 4,
      center_x: 1.0 - g.center_y,
      center_y: g.center_x,
      width: g.height,
      height: g.width,
    }
  }
  g
}

///|
/// Mirror the finished picture from left to right, reflecting the crop center
/// and reversing the direction of rotation.
///
/// ```mbt check
/// test {
///   let left = { ..@edit.Geometry::whole(), center_x: 0.25, width: 0.5, }
///   assert_eq(left.flip().center_x, 0.75)
/// }
/// ```
pub fn Geometry::flip(self : Geometry) -> Geometry {
  {
    ..self,
    mirror: !self.mirror,
    // Mirroring reverses the direction of a turn.
    quarter_turns: (4 - self.quarter_turns) % 4,
    angle: -self.angle,
    center_x: 1.0 - self.center_x,
  }
}
