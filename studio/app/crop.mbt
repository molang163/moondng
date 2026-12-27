// SPDX-License-Identifier: Apache-2.0

///|
/// The frame drawn over the picture while cropping. It stays upright and the
/// photograph turns below it.
priv struct CropFrame {
  shade : Js
  grid : Js
  border : Js
  grips : Js
  mut grab : Grab
  /// Finished position and crop when the pointer went down.
  mut from : (Double, Double)
  mut start : @edit.Geometry
  /// Choice of the shape, and whether it stands upright.
  mut shape : Int32
  mut upright : Bool
  /// The choice that belongs to every crop so far, for undo and redo.
  mut chosen : Array[(@edit.Geometry, Int32, Bool)]
}

///|
#derive(Eq)
priv enum Grab {
  Nothing
  Move
  /// Edges that follow the pointer: -1 left or top, 1 right or bottom.
  Edges(Int32, Int32)
  Turn
}

///|
let crop_frame : CropFrame = {
  shade: create_svg("path"),
  grid: create_svg("path"),
  border: create_svg("path"),
  grips: create_svg("path"),
  grab: Nothing,
  from: (0.0, 0.0),
  start: @edit.Geometry::whole(),
  shape: 0,
  upright: false,
  chosen: [],
}

///|
/// Names of the shapes with width over height. Zero means any shape, one
/// below zero the shape of the photograph.
let shapes : Array[(String, String, Double)] = [
  ("自由", "Free", 0.0),
  ("原始", "Original", -1.0),
  ("1:1", "1:1", 1.0),
  ("5:4", "5:4", 1.25),
  ("4:3", "4:3", 4.0 / 3.0),
  ("3:2", "3:2", 1.5),
  ("16:9", "16:9", 16.0 / 9.0),
]

///|
fn CropFrame::ratio(self : CropFrame) -> Double {
  let ratio = shapes[self.shape].2
  let ratio = if ratio < 0.0 {
    let (w, h) = photo_size()
    w.max(h).to_double() / w.min(h).to_double()
  } else {
    ratio
  }
  if self.upright && ratio > 0.0 {
    1.0 / ratio
  } else {
    ratio
  }
}

///|
/// Another photograph starts without a shape.
fn CropFrame::clear(self : CropFrame) -> Unit {
  self.grab = Nothing
  self.shape = 0
  self.upright = false
  self.chosen = []
}

///|
/// Remember the shape once the crop rests.
fn CropFrame::note(self : CropFrame) -> Unit {
  guard app.grabbed is None else { return }
  let now = (edits().geometry, self.shape, self.upright)
  if self.chosen.last() is Some(last) && last.0 == now.0 {
    ignore(self.chosen.pop())
  }
  self.chosen.push(now)
  if self.chosen.length() > 200 {
    ignore(self.chosen.remove(0))
  }
}

///|
/// Undo and redo bring back the shape together with the crop. Otherwise the
/// next drag would jump to a shape that was already undone.
fn CropFrame::recall(self : CropFrame) -> Unit {
  let geometry = edits().geometry
  for i in 0..<self.chosen.length() {
    let (crop, shape, upright) = self.chosen[self.chosen.length() - 1 - i]
    if crop == geometry {
      self.shape = shape
      self.upright = upright
      return
    }
  }
  self.shape = 0
  self.upright = false
}

///|
/// Give up the movement under way. True if there was one.
fn CropFrame::cancel(self : CropFrame) -> Bool {
  if self.grab == Nothing {
    return false
  }
  self.grab = Nothing
  write_geometry(self.start, true)
  settle()
  true
}

///|
fn frame_now() -> @edit.Frame {
  let (w, h) = photo_size()
  edits().geometry.frame(w, h)
}

///|
/// What a press at this place would take hold of.
fn CropFrame::target(_ : CropFrame, e : Js) -> Grab {
  let (x, y) = view.pointed(e)
  let f = frame_now()
  let near = (if touch_screen() { 26.0 } else { 14.0 }) *
    pixel_ratio() /
    view.zoom
  fn edge(v : Double, low : Double, size : Double) -> Int32 {
    if (v - low).abs() < near.min(size / 3.0) {
      -1
    } else if (v - low - size).abs() < near.min(size / 3.0) {
      1
    } else {
      0
    }
  }

  let inside = x > f.x - near &&
    x < f.x + f.width + near &&
    y > f.y - near &&
    y < f.y + f.height + near
  if !inside {
    return Turn
  }
  match (edge(x, f.x, f.width), edge(y, f.y, f.height)) {
    (0, 0) => Move
    (a, b) => Edges(a, b)
  }
}

///|
fn CropFrame::hover(self : CropFrame, e : Js) -> Unit {
  view.box.style(
    "cursor",
    match self.target(e) {
      Turn => "alias"
      Move => "move"
      Edges(0, _) => "ns-resize"
      Edges(_, 0) => "ew-resize"
      Edges(a, b) => if a == b { "nwse-resize" } else { "nesw-resize" }
      Nothing => ""
    },
  )
}

///|
fn CropFrame::press(self : CropFrame, e : Js) -> Bool {
  self.grab = self.target(e)
  self.from = view.pointed(e)
  self.start = edits().geometry
  self.draw()
  true
}

///|
fn CropFrame::drag(self : CropFrame, e : Js) -> Unit {
  let (x, y) = view.pointed(e)
  let (w, h) = photo_size()
  let g = self.start
  let f = g.frame(w, h)
  let dx = x - self.from.0
  let dy = y - self.from.1
  match self.grab {
    Nothing => ()
    Move => {
      let to = g.reach(f, { ..f, x: f.x + dx, }, w, h)
      let to = g.reach(to, { ..to, y: to.y + dy, }, w, h)
      write_geometry(g.with_frame(to, w, h), true)
    }
    Turn => {
      let area = extent()
      let cx = area.x + area.width / 2.0
      let cy = area.y + area.height / 2.0
      let before = @math.atan2(self.from.1 - cy, self.from.0 - cx)
      let after = @math.atan2(y - cy, x - cx)
      let mut turn = (after - before) * 180.0 / @math.PI
      if turn > 180.0 {
        turn -= 360.0
      } else if turn < -180.0 {
        turn += 360.0
      }
      let angle = ((g.angle - turn) * 10.0).round() / 10.0
      let angle = angle.clamp(min=-45.0, max=45.0)
      write_geometry(g.straighten(angle, w, h), true)
    }
    Edges(a, b) => {
      let least = (f.width.min(f.height) * 0.9).min(48.0)
      fn stretch(
        low : Double,
        size : Double,
        side : Int32,
        by : Double,
      ) -> (Double, Double) {
        match side {
          0 => (low, size)
          -1 => {
            let to = (low + by).min(low + size - least)
            (to, low + size - to)
          }
          _ => (low, (size + by).max(least))
        }
      }

      let (x0, across) = stretch(f.x, f.width, a, dx)
      let (y0, down) = stretch(f.y, f.height, b, dy)
      let ratio = self.ratio()
      let to = if ratio == 0.0 {
        // Each side goes as far as it can.
        let wide = { ..f, x: x0, width: across, }
        let to = g.reach(f, wide, w, h)
        g.reach(to, { ..to, y: y0, height: down, }, w, h)
      } else {
        // The dragged side that asks for more decides.
        let across = if b == 0 {
          across
        } else if a == 0 {
          down * ratio
        } else {
          across.max(down * ratio)
        }
        let down = across / ratio
        let x0 = match a {
          -1 => f.x + f.width - across
          1 => f.x
          _ => f.x + (f.width - across) / 2.0
        }
        let y0 = match b {
          -1 => f.y + f.height - down
          1 => f.y
          _ => f.y + (f.height - down) / 2.0
        }
        g.reach(f, { x: x0, y: y0, width: across, height: down, }, w, h)
      }
      write_geometry(g.with_frame(to, w, h), true)
    }
  }
}

///|
fn CropFrame::release(self : CropFrame) -> Unit {
  self.grab = Nothing
  settle()
  self.draw()
}

///|
fn write_geometry(geometry : @edit.Geometry, moving : Bool) -> Unit {
  change({ ..edits(), geometry, }, moving~)
}

///|
/// Put the frame where the crop is.
fn CropFrame::draw(self : CropFrame) -> Unit {
  let on = app.tool == Crop && view.ready
  for part in [self.shade, self.grid, self.border, self.grips] {
    part.attr("visibility", if on { "visible" } else { "hidden" })
  }
  if !on {
    return
  }
  let f = frame_now()
  let (x0, y0) = view.on_screen(f.x, f.y)
  let (x1, y1) = view.on_screen(f.x + f.width, f.y + f.height)
  let hole = "M\{x0} \{y0}H\{x1}V\{y1}H\{x0}Z"
  self.shade.attr(
    "d",
    "M0 0H\{view.box.box_width()}V\{view.box.box_height()}H0Z\{hole}",
  )
  self.border.attr("d", hole)
  // Thirds, or a fine grid while turning.
  let parts = if self.grab == Turn || app.turning { 9 } else { 3 }
  let grid = StringBuilder()
  for i in 1..<parts {
    let t = i.to_double() / parts.to_double()
    let x = x0 + t * (x1 - x0)
    let y = y0 + t * (y1 - y0)
    grid.write_string("M\{x} \{y0}V\{y1}M\{x0} \{y}H\{x1}")
  }
  self.grid.attr("d", grid.to_string())
  let size = 18.0.min((x1 - x0) / 3.0).min((y1 - y0) / 3.0)
  let grips = StringBuilder()
  for
    corner in [
      (x0, y0, 1.0, 1.0),
      (x1, y0, -1.0, 1.0),
      (x0, y1, 1.0, -1.0),
      (x1, y1, -1.0, -1.0),
    ] {
    let (x, y, a, b) = corner
    grips.write_string("M\{x} \{y + b * size}V\{y}H\{x + a * size}")
  }
  let mx = (x0 + x1) / 2.0
  let my = (y0 + y1) / 2.0
  let half = size / 2.0
  grips.write_string("M\{mx - half} \{y0}h\{size}M\{mx - half} \{y1}h\{size}")
  grips.write_string("M\{x0} \{my - half}v\{size}M\{x1} \{my - half}v\{size}")
  self.grips.attr("d", grips.to_string())
}

///|
fn crop_panel() -> Array[Js] {
  let overlay = by_id("overlay")
  for
    part in [
      (crop_frame.shade, "shade"),
      (crop_frame.grid, "grid"),
      (crop_frame.border, "border"),
      (crop_frame.grips, "grips"),
    ] {
    part.0.attr("class", part.1)
    overlay.add(part.0)
  }
  view.placed.push(() => crop_frame.draw())
  app.sync.push(() => {
    crop_frame.note()
    crop_frame.draw()
  })
  fn apply_shape() {
    let ratio = crop_frame.ratio()
    if ratio > 0.0 {
      let (w, h) = photo_size()
      write_geometry(edits().geometry.with_ratio(ratio, w, h), false)
    }
  }

  let shape = choice(shapes.map(s => (s.0, s.1)), () => crop_frame.shape, i => {
    crop_frame.shape = i
    apply_shape()
  })
  let swap = button("", "", "", () => {
    crop_frame.upright = !crop_frame.upright
    apply_shape()
    refresh()
  })
  app.sync.push(() => {
    swap.say(
      if crop_frame.upright {
        say("竖向 ⇄", "Tall ⇄")
      } else {
        say("横向 ⇄", "Wide ⇄")
      },
    )
    let action = if crop_frame.upright {
      say("切换到横向", "Switch to landscape")
    } else {
      say("切换到竖向", "Switch to portrait")
    }
    swap.attr("title", action)
    swap.attr("aria-label", action)
  })
  shape.mark("ratios", true)
  shape.add(swap)
  let angle = slider(
    amount(
      "拉直",
      "Straighten",
      e => e.geometry.angle,
      (e, v) => {
        let (w, h) = photo_size()
        // Start from the crop before the movement, so it can grow again.
        let start = app.grabbed.unwrap_or(e).geometry
        { ..e, geometry: start.straighten(v, w, h), }
      },
      low=-45.0,
      high=45.0,
      step=0.1,
      digits=1,
    ),
  )
  angle.on("pointerdown", _ => {
    app.turning = true
    crop_frame.draw()
  })
  for event in ["pointerup", "pointercancel"] {
    angle.on(event, _ => {
      app.turning = false
      crop_frame.draw()
    })
  }
  fn turn(quarters : Int32) {
    write_geometry(edits().geometry.rotate(quarters), false)
    crop_frame.upright = !crop_frame.upright
    refresh()
  }

  [
    section("shape", "比例", "Shape", [shape]),
    section("turn", "方向", "Direction", [
      angle,
      row("cards", [
        symbol(
          "M9 11h11v9H9zM4 10a8 8 0 0 1 8-6M4 4.5V10h5.5",
          "左转",
          "Turn left",
          "",
          () => turn(-1),
        ),
        symbol(
          "M4 11h11v9H4zM20 10a8 8 0 0 0-8-6M20 4.5V10h-5.5",
          "右转",
          "Turn right",
          "",
          () => turn(1),
        ),
        symbol("M12 3v18M9 7v10H3zM15 7v10h6z", "翻转", "Mirror", "", () => {
          write_geometry(edits().geometry.flip(), false)
        }),
      ]),
    ]),
    row("buttons done", [
      button("复位", "Reset", "", () => {
        crop_frame.shape = 0
        crop_frame.upright = false
        write_geometry(@edit.Geometry::whole(), false)
      }),
      button("完成", "Done", "primary", () => use_tool(Look)),
    ]),
  ]
}

///|
/// Switch between adjusting, cropping and local adjustments.
fn use_tool(tool : Tool) -> Unit {
  if app.tool == tool || app.current is None {
    return
  }
  if app.grabbed is Some(_) {
    // A shortcut may arrive while the pointer still holds something.
    crop_frame.grab = Nothing
    settle()
  }
  let plane = app.tool == Crop || tool == Crop
  let before = view.fitting()
  app.tool = tool
  app.picking = false
  view.box.style("cursor", "")
  if plane {
    // The canvases show another plane now.
    view.base_area = None
    view.fit = true
    view.moved()
  } else if view.fit && view.fitting() != before {
    // Handles need more space around the photograph than sliders do.
    view.arrange()
  }
  refresh()
  view.redraw()
}
