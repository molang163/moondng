// SPDX-License-Identifier: Apache-2.0

///|
/// The rectangle that is kept, in pixels of the straightened photograph. The
/// rectangle is upright and the photograph around it is turned, so its
/// corners may stick out of the plane from (0, 0) to `plane_size`.
#derive(Eq, Debug)
pub(all) struct Frame {
  x : Double
  y : Double
  width : Double
  height : Double
}

///|
/// The same orientation and angle without any crop.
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
/// Turn a vector clockwise.
fn turn(x : Double, y : Double, degrees : Double) -> (Double, Double) {
  if degrees == 0.0 {
    return (x, y)
  }
  let t = degrees * @math.PI / 180.0
  let cos = @math.cos(t)
  let sin = @math.sin(t)
  (cos * x - sin * y, sin * x + cos * y)
}

///|
/// Where the crop lies on the straightened photograph.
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
/// Crop to a frame. The caller keeps it inside the photograph.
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
/// Whether every corner of a frame shows a part of the photograph.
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
/// Follow a pointer from a frame that is inside the photograph to a wanted
/// one, as far as the photograph reaches.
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
/// Straighten to an angle in degrees. The crop keeps its center and shape and
/// shrinks only if it would leave the photograph. A centered crop that was
/// already as large as possible stays so, which lets it grow again.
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
/// The largest crop with a ratio of width to height, near the current one.
pub fn Geometry::with_ratio(
  self : Geometry,
  ratio : Double,
  width : Int32,
  height : Int32,
) -> Geometry {
  let (w, h) = self.plane_size(width, height)
  let across = w.min(h * ratio)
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
/// Turn the finished picture by quarters, clockwise.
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
/// Mirror the finished picture from left to right.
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
