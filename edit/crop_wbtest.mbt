// SPDX-License-Identifier: Apache-2.0

///|
fn cropped() -> Geometry {
  {
    ..Geometry::whole(),
    angle: 7.0,
    center_x: 0.45,
    center_y: 0.55,
    width: 0.5,
    height: 0.4,
  }
}

///|
/// Photograph position of a relative position of the finished picture.
fn spot(g : Geometry, x : Double, y : Double) -> (Double, Double) {
  let (w, h) = g.output_size(600, 400)
  let m = g.mapping(600, 400)
  let x = x * w.to_double()
  let y = y * h.to_double()
  (m.a * x + m.b * y + m.tx, m.c * x + m.d * y + m.ty)
}

///|
fn close(a : (Double, Double), b : (Double, Double)) -> Bool {
  (a.0 - b.0).abs() < 1.0e-6 && (a.1 - b.1).abs() < 1.0e-6
}

///|
test "crop rotation and scene mapping use the same rounded coefficients" {
  // These angles from two studio recipes differed in the last bit across
  // targets. At a sampling boundary that can round a channel up or down.
  for
    (angle, cos, sin) in [
      (42.4, 0.7384553406258839, 0.6743023875837233),
      (13.1, 0.9739759672790517, 0.22665130743685502),
    ] {
    let g = { ..Geometry::whole(), angle, }
    let m = g.mapping(1920, 1080)
    assert_eq((m.a, m.c), (cos, sin))
    assert_eq(turn(1.0, 0.0, angle), (cos, sin))
    assert_eq(crop_extent_limit(angle), 1.0 / cos)
  }
}

///|
test "a frame describes the crop on the straightened photograph" {
  let g = cropped()
  let f = g.frame(600, 400)
  let back = g.with_frame(f, 600, 400)
  assert_true((back.center_x - g.center_x).abs() < 1.0e-12)
  assert_true((back.center_y - g.center_y).abs() < 1.0e-12)
  assert_true((back.width - g.width).abs() < 1.0e-12)
  // The corner of the frame shows the same place as the finished picture.
  let m = g.uncropped().mapping(600, 400)
  let corner = (m.a * f.x + m.b * f.y + m.tx, m.c * f.x + m.d * f.y + m.ty)
  assert_true(close(corner, spot(g, 0.0, 0.0)))
}

///|
test "a frame follows the pointer up to the edge of the photograph" {
  let whole = Geometry::whole()
  let f = { x: 100.0, y: 100.0, width: 200.0, height: 100.0, }
  let to = { ..f, x: 500.0, }
  let reached = whole.reach(f, to, 600, 400)
  assert_true((reached.x - 400.0).abs() < 0.01)
  let g = { ..whole, angle: 10.0, }
  let reached = g.reach(f, to, 600, 400)
  assert_true(g.covers(reached, 600, 400))
  assert_false(g.covers({ ..reached, x: reached.x + 0.01, }, 600, 400))
  // A frame that fits is taken as it is.
  assert_eq(g.reach(f, { ..f, x: 120.0, }, 600, 400), { ..f, x: 120.0, })
}

///|
test "straightening crops as little as possible and can be undone" {
  let whole = Geometry::whole()
  let mut last = 1.0
  for angle in 1..<46 {
    let g = whole.straighten(angle.to_double(), 600, 400)
    assert_true(g.covers(g.frame(600, 400), 600, 400))
    assert_eq(g.width, g.height)
    assert_true(g.width < last)
    last = g.width
  }
  let g = whole.straighten(12.0, 600, 400).straighten(0.0, 600, 400)
  assert_eq(g, whole)
  // A smaller crop that still fits keeps its size.
  let small = cropped().straighten(-3.0, 600, 400)
  assert_eq(small.width, 0.5)
  // The largest centered rectangle can still have room to slide sideways.
  let moved = { ..whole.straighten(10.0, 600, 400), center_x: 0.54, }
  assert_true(moved.covers(moved.frame(600, 400), 600, 400))
  let adjusted = moved.straighten(9.0, 600, 400)
  assert_eq(adjusted, { ..moved, angle: 9.0, })
  assert_true(adjusted.covers(adjusted.frame(600, 400), 600, 400))
}

///|
test "a fixed ratio gives the largest crop near the old one" {
  let g = Geometry::whole().with_ratio(1.0, 600, 400)
  assert_eq(g.output_size(600, 400), (400, 400))
  assert_eq(g.center_x, 0.5)
  let g = { ..Geometry::whole(), center_x: 0.9, width: 0.2, height: 0.2, }.with_ratio(
    1.0, 600, 400,
  )
  assert_eq(g.output_size(600, 400), (400, 400))
  assert_true((g.center_x - 2.0 / 3.0).abs() < 1.0e-4)
  let g = { ..Geometry::whole(), angle: 20.0, quarter_turns: 1, }.with_ratio(
    16.0 / 9.0,
    600,
    400,
  )
  let f = g.frame(600, 400)
  assert_true(g.covers(f, 600, 400))
  assert_true((f.width / f.height - 16.0 / 9.0).abs() < 1.0e-9)
}

///|
test "rotating and mirroring move every pixel to its new place" {
  let g = cropped()
  // An odd number of rows and columns puts the edges between two choices.
  let odd = { ..g, angle: 0.0, width: 299.0 / 600.0, height: 101.0 / 400.0, }
  for
    start in [
      g,
      g.rotate(1),
      g.flip(),
      g.flip().rotate(3),
      odd,
      odd.rotate(1),
      odd.flip(),
    ] {
    for p in [(0.1, 0.2), (0.7, 0.3), (0.5, 0.9)] {
      let (x, y) = p
      let place = spot(start, x, y)
      assert_true(close(place, spot(start.rotate(1), 1.0 - y, x)))
      assert_true(close(place, spot(start.rotate(-1), y, 1.0 - x)))
      assert_true(close(place, spot(start.flip(), 1.0 - x, y)))
    }
  }
  assert_eq(g.rotate(4), g)
  assert_eq(g.flip().flip().angle, g.angle)
}

///|
test "a straightened crop can extend past a side of the original" {
  let g = Geometry::whole().straighten(45.0, 600, 400)
  // Drag the sides in before extending the top and bottom.
  let a = g.frame(600, 400)
  let b = g.reach(a, { ..a, x: 250.0, width: a.x + a.width - 250.0, }, 600, 400)
  let c = g.reach(b, { ..b, width: 100.0, }, 600, 400)
  let d = g.reach(
    c,
    { ..c, y: -20.0, height: c.y + c.height + 20.0, },
    600,
    400,
  )
  let frame = g.reach(d, { ..d, height: 440.0, }, 600, 400)
  assert_true(g.covers(frame, 600, 400))
  let tall = g.with_frame(frame, 600, 400)
  assert_eq(tall.output_size(600, 400), (100, 440))
  for geometry in [tall, tall.rotate(1), tall.flip()] {
    let edits = { ..Edits::new(), geometry, }
    assert_eq(
      Edits::parse(@json.parse(edits.to_json().stringify())).geometry,
      geometry,
    )
  }
  let flat = Edits::parse({ "geometry": { "height": 1.1 } })
  assert_eq(flat.geometry.height, 1.0)
}

///|
test "the largest tilted crop is limited by the projected sides" {
  for angle in [-45.0, 45.0] {
    let g = Geometry::whole().straighten(angle, 600, 400)
    let tall = g.with_ratio(0.2, 600, 400)
    let f = tall.frame(600, 400)
    assert_true(g.covers(f, 600, 400))
    assert_eq(tall.output_size(600, 400), (94, 471))
    assert_false(g.covers({ ..f, height: f.height + 0.01, }, 600, 400))
    let wide = g.rotate(1).with_ratio(5.0, 600, 400)
    assert_eq(wide.output_size(600, 400), (471, 94))
    assert_true(wide.covers(wide.frame(600, 400), 600, 400))
  }
}
