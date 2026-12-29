// SPDX-License-Identifier: Apache-2.0

///|
/// Points of the selected curve. Without any point the curve is a straight
/// line.
fn curve_points(e : @edit.Edits, channel : Int32) -> Array[@edit.Point] {
  let points = match channel {
    0 => e.curve
    1 => e.red_curve
    2 => e.green_curve
    _ => e.blue_curve
  }
  if points.is_empty() {
    [{ x: 0.0, y: 0.0, }, { x: 1.0, y: 1.0, }]
  } else {
    points
  }
}

///|
fn with_curve(
  e : @edit.Edits,
  channel : Int32,
  points : Array[@edit.Point],
) -> @edit.Edits {
  let straight = points.length() == 2 &&
    points[0].x == 0.0 &&
    points[0].y == 0.0 &&
    points[1].x == 1.0 &&
    points[1].y == 1.0
  let points = if straight { [] } else { points }
  match channel {
    0 => { ..e, curve: points, }
    1 => { ..e, red_curve: points, }
    2 => { ..e, green_curve: points, }
    _ => { ..e, blue_curve: points, }
  }
}

///|
/// Draw a curve with the pointer: press on it to add a point, drag a point,
/// double-click it or drag it out of the box to remove it.
fn curve_editor() -> Js {
  let channel = Ref(0)
  let held = Ref(-1)
  let colors = ["#d8d8d8", "#e06a64", "#6cbf78", "#6f9bea"]
  let paper = canvas(560, 560)
  paper.attr("class", "curve")
  let size = 560.0
  let inset = 14.0
  let inner = size - 2.0 * inset
  fn draw() {
    paper.wipe()
    let grid = StringBuilder()
    for i in 0..<5 {
      let p = inset + inner * i.to_double() / 4.0
      grid.write_string("M\{p} \{inset}V\{inset + inner}")
      grid.write_string("M\{inset} \{p}H\{inset + inner}")
    }
    paper.path(grid.to_string(), "", "#343434", 2.0)
    paper.path(
      "M\{inset} \{inset + inner}L\{inset + inner} \{inset}",
      "",
      "#3f3f3f",
      2.0,
    )
    // Brightness of the finished picture behind the curve.
    let from = if channel.val == 0 { 768 } else { (channel.val - 1) * 256 }
    let mut top = 1.0
    for i in 2..<254 {
      top = top.max(view.counts[from + i])
    }
    let shape = StringBuilder()
    shape.write_string("M\{inset} \{inset + inner}")
    for i in 0..<256 {
      let v = (view.counts[from + i] / top).min(1.0)
      let x = to_fixed(inset + i.to_double() / 255.0 * inner, 1)
      let y = to_fixed(inset + inner * (1.0 - 0.8 * v), 1)
      shape.write_string("L\{x} \{y}")
    }
    shape.write_string("L\{inset + inner} \{inset + inner}Z")
    paper.path(shape.to_string(), "rgba(255,255,255,.07)", "", 0.0)
    let points = curve_points(edits(), channel.val)
    let spline = @edit.Spline::new(points)
    let line = StringBuilder()
    for i in 0..<=128 {
      let x = i.to_double() / 128.0
      let y = spline.at(x).clamp(min=0.0, max=1.0)
      line.write_string(if i == 0 { "M" } else { "L" })
      line.write_string(
        "\{to_fixed(inset + x * inner, 1)} \{to_fixed(inset + (1.0 - y) * inner, 1)}",
      )
    }
    paper.path(line.to_string(), "", colors[channel.val], 4.0)
    for i, p in points {
      let x = inset + p.x * inner
      let y = inset + (1.0 - p.y) * inner
      let r = if i == held.val { 11.0 } else { 8.0 }
      let dot = "M\{x - r} \{y}a\{r} \{r} 0 1 0 \{2.0 * r} 0a\{r} \{r} 0 1 0 \{-2.0 * r} 0Z"
      paper.path(dot, "#1f1f1f", colors[channel.val], 4.0)
    }
  }

  fn position(e : Js) -> (Double, Double) {
    let k = size / paper.box_width()
    (
      ((e.num("clientX") - paper.box_left()) * k - inset) / inner,
      1.0 - ((e.num("clientY") - paper.box_top()) * k - inset) / inner,
    )
  }

  fn nearest(points : Array[@edit.Point], x : Double, y : Double) -> Int32 {
    let mut best = -1
    let mut distance = 0.05
    for i, p in points {
      let dx = p.x - x
      let dy = p.y - y
      let d = (dx * dx + dy * dy).sqrt()
      if d < distance {
        best = i
        distance = d
      }
    }
    best
  }

  fn write(points : Array[@edit.Point], moving : Bool) {
    change(with_curve(edits(), channel.val, points), moving~)
  }

  paper.on("pointerdown", e => {
    if app.current is None {
      return
    }
    stop(e)
    paper.capture(e)
    let (x, y) = position(e)
    let points = curve_points(edits(), channel.val).copy()
    let mut at = nearest(points, x, y)
    if at < 0 {
      let x = x.clamp(min=0.0, max=1.0)
      at = 0
      while at < points.length() && points[at].x < x {
        at += 1
      }
      // Pressing near the line picks it up without a jump.
      let level = @edit.Spline::new(points).at(x)
      let y = if (level - y).abs() < 0.06 { level } else { y }
      points.insert(at, { x, y: y.clamp(min=0.0, max=1.0), })
      held.val = at
      write(points, true)
    }
    held.val = at
    draw()
  })
  paper.on("pointermove", e => {
    if held.val < 0 {
      return
    }
    let (x, y) = position(e)
    let points = curve_points(edits(), channel.val).copy()
    let i = held.val
    let last = points.length() - 1
    let gap = 1.0 / 64.0
    if i > 0 && i < last && (y < -0.12 || y > 1.12 || x < -0.12 || x > 1.12) {
      ignore(points.remove(i))
      held.val = -1
      write(points, false)
      return
    }
    let low = if i == 0 { 0.0 } else { points[i - 1].x + gap }
    let high = if i == last { 1.0 } else { points[i + 1].x - gap }
    points[i] = {
      x: x.clamp(min=low, max=high.max(low)),
      y: y.clamp(min=0.0, max=1.0),
    }
    write(points, true)
  })
  fn release(_ : Js) {
    if held.val >= 0 {
      held.val = -1
      settle()
    }
  }

  paper.on("pointerup", release)
  paper.on("pointercancel", release)
  paper.on("dblclick", e => {
    stop(e)
    let (x, y) = position(e)
    let points = curve_points(edits(), channel.val).copy()
    let i = nearest(points, x, y)
    if i > 0 && i < points.length() - 1 {
      ignore(points.remove(i))
      write(points, false)
    }
  })
  app.sync.push(() => if grayscale() { channel.val = 0 })
  let tabs = choice(
    [("全部", "All"), ("红", "Red"), ("绿", "Green"), ("蓝", "Blue")],
    () => channel.val,
    i => channel.val = i,
  )
  let seen = Ref(false)
  let paint = () => if seen.val { draw() }
  on_sight(paper, on => {
    seen.val = on
    paint()
  })
  restore_curve.val = () => if seen.val && paper.lost_picture() { draw() }
  app.sync.push(paint)
  view.drawn.push(calmly(paint))
  row("", [color_only(tabs), paper])
}
