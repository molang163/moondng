// SPDX-License-Identifier: Apache-2.0

///|
/// Pointers on the picture: one moves it or works with the active tool, two
/// zoom.
priv struct Gesture {
  points : Map[Int32, (Double, Double)]
  /// A tool took the pointer.
  mut tool : Bool
  mut selected : Int32
  mut adding : Adding
  /// Waits for a finger that rests on the picture.
  mut rest : Int32
  /// The finger has moved far enough to mean it.
  mut moving : Bool
}

///|
let gesture : Gesture = {
  points: {},
  tool: false,
  selected: -1,
  adding: Nothing,
  rest: 0,
  moving: false,
}

///|
fn Gesture::center(self : Gesture) -> (Double, Double, Double) {
  let list = self.points.values().to_array()
  let (ax, ay) = list[0]
  let (bx, by) = list[1]
  let dx = ax - bx
  let dy = ay - by
  ((ax + bx) / 2.0, (ay + by) / 2.0, (dx * dx + dy * dy).sqrt())
}

///|
fn start_gestures() -> Unit {
  let box = view.box
  let points = gesture.points
  fn end_rest() {
    cancel(gesture.rest)
    compare_original(false)
  }

  box.on("pointerdown", e => {
    // The middle button moves the picture with any tool.
    if !view.ready ||
      e.num("button") > 1.0 ||
      e.get("target").matches("button, button *") {
      return
    }
    stop(e)
    if points.is_empty() {
      finish_control()
      active_control.val = Some(() => {
        end_rest()
        for id in points.keys() {
          box.release_pointer(id)
        }
        points.clear()
        if gesture.tool {
          gesture.tool = false
          release_tool()
        }
      })
    }
    box.capture(e)
    points[e.num("pointerId").to_int()] = (e.num("clientX"), e.num("clientY"))
    if points.length() == 1 {
      gesture.selected = app.mask
      gesture.adding = mask_view.adding
      gesture.tool = e.num("button") == 0.0 && press_tool(e)
      gesture.moving = gesture.tool || e.str("pointerType") != "touch"
      if !gesture.moving {
        gesture.rest = after(380.0, () => compare_original(true))
      }
    } else {
      end_rest()
      gesture.moving = true
      if gesture.tool {
        cancel_tool()
      }
    }
  })
  box.on("pointermove", e => {
    let id = e.num("pointerId").to_int()
    guard points.get(id) is Some((x, y)) else {
      if view.ready {
        hover_tool(e)
      }
      return
    }
    let nx = e.num("clientX")
    let ny = e.num("clientY")
    if points.length() == 1 {
      if !gesture.moving {
        // A resting finger trembles.
        if app.comparing || (nx - x).abs() + (ny - y).abs() < 9.0 {
          return
        }
        end_rest()
        gesture.moving = true
        points[id] = (nx, ny)
        return
      }
      points[id] = (nx, ny)
      if gesture.tool {
        drag_tool(e)
      } else if !view.fit {
        let k = pixel_ratio() / view.zoom
        view.center_x -= (nx - x) * k
        view.center_y -= (ny - y) * k
        view.arrange()
        view.want_detail = true
        view.pump()
      }
    } else if points.length() == 2 {
      let (cx, cy, before) = gesture.center()
      points[id] = (nx, ny)
      let (mx, my, after) = gesture.center()
      let k = pixel_ratio() / view.zoom
      view.center_x -= (mx - cx) * k
      view.center_y -= (my - cy) * k
      let x = view.center_x + (mx - box.box_left() - box.box_width() / 2.0) * k
      let y = view.center_y + (my - box.box_top() - box.box_height() / 2.0) * k
      view.zoom_to(view.zoom * after.max(1.0) / before.max(1.0), x, y)
    }
  })
  fn release(e : Js) {
    let id = e.num("pointerId").to_int()
    guard points.contains(id) else { return }
    points.remove(id)
    if points.is_empty() {
      if gesture.tool && e.str("type") == "pointercancel" {
        cancel_tool()
      }
      finish_control()
    }
  }

  box.on("pointerup", release)
  box.on("pointercancel", release)
  box.on("lostpointercapture", release)
  box.on("contextmenu", e => if touch_screen() { stop(e) })
  box.on("dblclick", e => {
    stop(e)
    if !view.ready ||
      app.tool is (Crop | Mask) ||
      e.get("target").matches("button, button *") {
      return
    }
    if view.fit {
      let (x, y) = view.pointed(e)
      view.zoom_to(1.0, x, y)
    } else {
      view.show_all()
    }
  })
  box.on("wheel", e => {
    if !view.ready {
      return
    }
    stop(e)
    let lines = if e.num("deltaMode") == 1.0 { 16.0 } else { 1.0 }
    let speed = if e.flag("ctrlKey") { 0.01 } else { 0.0016 }
    let (x, y) = view.pointed(e)
    let delta = (e.num("deltaY") * lines).clamp(min=-240.0, max=240.0)
    view.zoom_to(view.zoom * @math.exp(-delta * speed), x, y)
  })
}

///|
/// A second finger turns a possible stroke into a pinch. Restore the
/// unfinished edit without adding an undo step or losing the redo list.
fn cancel_tool() -> Unit {
  gesture.tool = false
  app.mask = gesture.selected
  mask_view.adding = gesture.adding
  if app.grabbed is Some(before) && app.current is Some(frame) {
    app.grabbed = None
    let geometry = frame.edits.geometry != before.geometry
    discard_adjustment()
    frame.edits = before
    if geometry {
      view.moved()
    }
  }
  release_tool()
}

///|
fn press_tool(e : Js) -> Bool {
  if app.picking {
    pick_white(e)
    return true
  }
  match app.tool {
    Look | Details => false
    Crop => crop_frame.press(e)
    Mask => mask_view.press(e)
  }
}

///|
fn drag_tool(e : Js) -> Unit {
  match app.tool {
    Look | Details => ()
    Crop => crop_frame.drag(e)
    Mask => mask_view.drag(e)
  }
}

///|
fn release_tool() -> Unit {
  match app.tool {
    Look | Details => ()
    Crop => crop_frame.release()
    Mask => mask_view.release()
  }
}

///|
fn hover_tool(e : Js) -> Unit {
  match app.tool {
    Look | Details => ()
    Crop => crop_frame.hover(e)
    Mask => mask_view.hover(e)
  }
}

///|
/// Choose the white balance that makes the clicked spot gray.
fn pick_white(e : Js) -> Unit {
  let (x, y) = view.pointed(e)
  let (px, py) = to_photo(mapping(), x, y)
  app.picking = false
  ask_adjustment("neutral", { "x": Json::number(px), "y": Json::number(py) }, reply => {
    let white = @json.parse(reply.str("white")) catch { _ => Json::null() }
    let temperature = number_of(white, "temperature")
    if temperature == 0.0 {
      notice(
        say(
          "这里没法当作灰色，请换一个不过曝的中性位置", "This spot cannot be gray. Choose a neutral area that is not clipped",
        ),
        photo_only=true,
      )
      refresh()
      return false
    }
    change(with_white(edits(), temperature, number_of(white, "tint")))
    true
  })
}
