// SPDX-License-Identifier: Apache-2.0

///|
/// A number of the edits with its slider.
priv struct Control {
  zh : String
  en : String
  low : Double
  high : Double
  /// Position of an untouched photograph. The bar grows from here.
  zero : () -> Double
  step : Double
  digits : Int32
  /// CSS background of the track, empty for the plain one.
  paint : String
  color : Bool
  read : (@edit.Edits) -> Double
  write : (@edit.Edits, Double) -> @edit.Edits
}

///|
fn amount(
  zh : String,
  en : String,
  read : (@edit.Edits) -> Double,
  write : (@edit.Edits, Double) -> @edit.Edits,
  low~ : Double = -100.0,
  high~ : Double = 100.0,
  zero~ : Double = 0.0,
  step~ : Double = 1.0,
  digits~ : Int32 = 0,
  paint~ : String = "",
  color~ : Bool = false,
) -> Control {
  {
    zh,
    en,
    low,
    high,
    zero: () => zero,
    step,
    digits,
    paint,
    color,
    read,
    write,
  }
}

///|
fn Control::format(self : Control, value : Double) -> String {
  if value.abs() < 0.5 * self.step {
    to_fixed(0.0, self.digits)
  } else if self.low < 0.0 && value > 0.0 {
    "+\{to_fixed(value, self.digits)}"
  } else {
    to_fixed(value, self.digits)
  }
}

///|
fn parse_number(text : String) -> Double? {
  Some(@string.parse_double(text.trim())) catch {
    _ => None
  }
}

///|
/// Position on the track from 0 to 1. Temperatures are spread evenly in
/// mireds, which is how color shifts look evenly spaced.
fn Control::place(self : Control, value : Double) -> Double {
  if self.high > 10000.0 {
    (1.0 / self.low - 1.0 / value) / (1.0 / self.low - 1.0 / self.high)
  } else {
    (value - self.low) / (self.high - self.low)
  }
}

///|
fn Control::value_at(self : Control, place : Double) -> Double {
  let place = place.clamp(min=0.0, max=1.0)
  let value = if self.high > 10000.0 {
    1.0 / (1.0 / self.low - place * (1.0 / self.low - 1.0 / self.high))
  } else {
    self.low + place * (self.high - self.low)
  }
  self.snap(value)
}

///|
fn Control::snap(self : Control, value : Double) -> Double {
  ((value / self.step).round() * self.step).clamp(min=self.low, max=self.high)
}

///|
/// The first click can move the knob before the browser recognizes a
/// double click. Keep one snapshot for all tracks, including any redo branch.
let first_click : Ref[(@edit.Edits, Array[@edit.Edits], Array[@edit.Edits])?] = Ref(
  None,
)

///|
/// Finish the old drag or number field before switching the active photo.
let active_control : Ref[(() -> Unit)?] = Ref(None)

///|
fn finish_control() -> Unit {
  if active_control.val is Some(finish) {
    active_control.val = None
    finish()
  }
}

///|
/// A curve or color wheel owns one pointer until release or a keyboard
/// switch. Late events must not address points on a different photograph.
fn drag_pad(
  pad : Js,
  press : (Js) -> Unit,
  drag : (Js) -> Unit,
  finish : () -> Unit,
) -> Unit {
  let held : Ref[Int32?] = Ref(None)
  fn owns(e : Js) -> Bool {
    held.val == Some(e.num("pointerId").to_int())
  }

  pad.on("pointerdown", e => {
    if !view.ready || !e.flag("isPrimary") || e.num("button") != 0.0 {
      return
    }
    stop(e)
    finish_control()
    let id = e.num("pointerId").to_int()
    held.val = Some(id)
    pad.capture(e)
    active_control.val = Some(() => {
      held.val = None
      pad.release_pointer(id)
      finish()
    })
    press(e)
  })
  pad.on("pointermove", e => if owns(e) { drag(e) })
  for event in ["pointerup", "pointercancel", "lostpointercapture"] {
    pad.on(event, e => if owns(e) { finish_control() })
  }
}

///|
/// Label, track and number of one control. Drag anywhere on the track, hold
/// Shift for small steps, double-click to reset, type a number, or use the
/// arrow keys. A short line marks the untouched value of a two-way control.
fn slider(control : Control) -> Js {
  let row = create("div", "slider")
  let label = create("span", "name")
  let input = create("input", "value")
  let track = create("div", "track")
  let fill = create("i", "")
  let knob = create("b", "")
  input.attr("inputmode", "decimal")
  input.attr("spellcheck", "false")
  track.attr("role", "slider")
  track.attr("tabindex", "0")
  track.attr("aria-valuemin", control.low.to_string())
  track.attr("aria-valuemax", control.high.to_string())
  if !control.paint.is_empty() {
    track.style("--paint", control.paint)
    track.mark("painted", true)
  }
  track.add(fill)
  track.add(knob)
  row.add(label)
  row.add(input)
  row.add(track)
  let shown : Ref[(Double, Double)?] = Ref(None)
  fn sync() {
    let name = say(control.zh, control.en)
    label.say(name)
    input.attr("aria-label", name)
    track.attr("aria-label", name)
    let value = (control.read)(edits())
    let zero = (control.zero)()
    if shown.val == Some((value, zero)) {
      return
    }
    shown.val = Some((value, zero))
    let place = control.place(value) * 100.0
    let start = control.place(zero) * 100.0
    let from = if control.low >= 0.0 { 0.0 } else { start }
    track.style("--zero", "\{start}%")
    track.mark("two", start > 1.0 && start < 99.0)
    knob.style("left", "\{place}%")
    fill.style("left", "\{place.min(from)}%")
    fill.style("width", "\{(place - from).abs()}%")
    row.mark("changed", (value - zero).abs() > control.step * 0.5)
    input.set_str("value", control.format(value))
    // Steps of 0.05 do not add up exactly.
    track.attr("aria-valuenow", ((value * 100.0).round() / 100.0).to_string())
  }

  fn write(value : Double, moving : Bool) {
    change((control.write)(edits(), value), moving~)
  }

  let dragging : Ref[Int32?] = Ref(None)
  let session = Ref(-1)
  let touch_y : Ref[Double?] = Ref(None)
  let last = Ref(0.0)
  let place = Ref(0.0)
  let width = Ref(0.0)
  let left = Ref(0.0)
  fn press() {
    place.val = control.place((control.read)(edits()))
    let hit = (last.val - left.val) / width.val
    if (hit - place.val).abs() * width.val > 9.0 {
      place.val = hit
      write(control.value_at(hit), true)
    }
  }

  track.on("pointerdown", e => {
    if !view.ready || e.num("button") != 0.0 || !e.flag("isPrimary") {
      return
    }
    // Keep the native mouse click count (pointerdown.detail is always 0).
    if e.str("pointerType") == "mouse" {
      e.call("stopPropagation")
    } else {
      first_click.val = None
      stop(e)
    }
    finish_control()
    let id = e.num("pointerId").to_int()
    session.val = view.session
    track.capture(e)
    dragging.val = Some(id)
    active_control.val = Some(() => {
      dragging.val = None
      track.release_pointer(id)
      if app.grabbed is Some(_) {
        settle()
      }
    })
    last.val = e.num("clientX")
    // A queued touch move can arrive after rotation, in the old coordinates.
    width.val = track.box_width()
    left.val = track.box_left()
    // A vertical swipe must be able to scroll the panel without editing.
    if e.str("pointerType") == "touch" {
      touch_y.val = Some(e.num("clientY"))
    } else {
      touch_y.val = None
      track.call("focus")
      press()
    }
  })
  track.on("mousedown", e => {
    stop(e)
    if e.num("detail") == 1.0 && app.current is Some(frame) {
      first_click.val = Some(
        (
          app.grabbed.unwrap_or(frame.edits),
          frame.undo.copy(),
          frame.redo.copy(),
        ),
      )
    }
  })
  track.on("pointermove", e => {
    if session.val != view.session ||
      dragging.val != Some(e.num("pointerId").to_int()) {
      return
    }
    if touch_y.val is Some(y) {
      let dx = (e.num("clientX") - last.val).abs()
      let dy = (e.num("clientY") - y).abs()
      if dx.max(dy) < 6.0 {
        return
      }
      if dy > dx {
        dragging.val = None
        active_control.val = None
        return
      }
      touch_y.val = None
      press()
    }
    let step = (e.num("clientX") - last.val) / width.val
    last.val = e.num("clientX")
    place.val += if e.flag("shiftKey") { step * 0.2 } else { step }
    // A finger hides the line it should return to, so stop there.
    let zero = (control.zero)()
    let near = (place.val - control.place(zero)).abs() * width.val
    let caught = near < 4.0 && e.str("pointerType") == "touch"
    write(if caught { zero } else { control.value_at(place.val) }, true)
  })
  fn release(e : Js) {
    if dragging.val == Some(e.num("pointerId").to_int()) {
      dragging.val = None
      active_control.val = None
      guard session.val == view.session else { return }
      if touch_y.val is Some(_) {
        if e.str("type") != "pointerup" {
          return
        }
        press()
      }
      settle()
    }
  }

  track.on("pointerup", release)
  track.on("pointercancel", release)
  track.on("lostpointercapture", release)
  track.on("dblclick", e => {
    stop(e)
    if first_click.val is Some((before, undo, redo)) &&
      app.current is Some(frame) {
      first_click.val = None
      frame.undo.clear()
      frame.undo.append(undo)
      frame.redo.clear()
      frame.redo.append(redo)
      frame.restore(before)
    }
    write((control.zero)(), false)
  })
  label.on("dblclick", _ => write((control.zero)(), false))
  track.on("keydown", e => {
    let value = (control.read)(edits())
    let step = if e.flag("shiftKey") {
      control.step * 10.0
    } else {
      control.step
    }
    match e.str("key") {
      "ArrowLeft" | "ArrowDown" => {
        stop(e)
        write(control.snap(value - step), false)
      }
      "ArrowRight" | "ArrowUp" => {
        stop(e)
        write(control.snap(value + step), false)
      }
      "Home" => {
        stop(e)
        write((control.zero)(), false)
      }
      _ => ()
    }
  })
  input.on("focus", _ => {
    finish_control()
    session.val = view.session
    active_control.val = Some(() => input.call("blur"))
    input.call("select")
  })
  input.on("blur", _ => active_control.val = None)
  input.on("keydown", e => {
    e.call("stopPropagation")
    if e.str("key") == "Enter" {
      input.call("blur")
    }
  })
  input.on("change", _ => {
    guard session.val == view.session else { return }
    if parse_number(input.str("value")) is Some(value) && value.is_finite() {
      write(control.snap(value), false)
    }
    shown.val = None
    sync()
  })
  app.sync.push(sync)
  sync()
  if control.color {
    color_only(row)
  } else {
    row
  }
}

///|
/// A button with text in both languages.
fn button(zh : String, en : String, css : String, act : () -> Unit) -> Js {
  let b = create("button", css)
  b.attr("type", "button")
  b.on("click", _ => act())
  let sync = () => b.say(say(zh, en))
  app.sync.push(sync)
  sync()
  b
}

///|
/// A button with a symbol before its text. Narrow places hide the text.
fn symbol(
  paths : String,
  zh : String,
  en : String,
  css : String,
  act : () -> Unit,
) -> Js {
  let b = create("button", css)
  b.attr("type", "button")
  b.add(icon(paths))
  b.add(caption(zh, en, ""))
  b.on("click", _ => act())
  let sync = () => b.attr("title", say(zh, en))
  app.sync.push(sync)
  sync()
  b
}

///|
/// Lines on a grid of 24 units.
fn icon(paths : String) -> Js {
  let svg = create_svg("svg")
  svg.attr("viewBox", "0 0 24 24")
  svg.attr("aria-hidden", "true")
  let path = create_svg("path")
  path.attr("d", paths)
  svg.add(path)
  svg
}

///|
fn caption(zh : String, en : String, css : String) -> Js {
  let e = caption_of("span", zh, en)
  e.attr("class", css)
  e
}

///|
/// An element with text in both languages.
fn caption_of(tag : String, zh : String, en : String) -> Js {
  let e = create(tag, "")
  let sync = () => e.say(say(zh, en))
  app.sync.push(sync)
  sync()
  e
}

///|
/// A foldable group of controls. The state of each group is kept. `clear`
/// returns the edits without this group: a dot in the title tells that the
/// group is in use, even while it is folded, and a button resets it.
fn section(
  id : String,
  zh : String,
  en : String,
  parts : Array[Js],
  open~ : Bool = true,
  actions~ : Array[Js] = [],
  clear? : (@edit.Edits) -> @edit.Edits,
) -> Js {
  let box = create("section", "group")
  box.attr("id", "section-\{id}")
  let head = create("button", "head")
  head.attr("type", "button")
  let body = create("div", "body")
  head.add(caption(zh, en, ""))
  for part in parts {
    body.add(part)
  }
  let top = create("div", "top")
  let side = create("div", "actions")
  top.add(head)
  top.add(side)
  if clear is Some(clear) {
    let back = symbol(
      "M4 5v6h6M4 11a8 8 0 1 1 1.6 6",
      "还原\{zh}",
      "Reset \{en.to_lower()}",
      "icon back",
      () => change(clear(edits())),
    )
    side.add(back)
    app.sync.push(() => {
      let now = edits()
      let used = clear(now) != now
      box.mark("used", used)
      back.show(used)
    })
  }
  for action in actions {
    side.add(action)
  }
  box.add(top)
  box.add(body)
  let state = Ref(
    match stored("moondng-open:\{id}") {
      "1" => true
      "0" => false
      _ => open
    },
  )
  let sync = () => {
    body.show(state.val)
    box.mark("open", state.val)
    head.attr("aria-expanded", state.val.to_string())
  }
  head.on("click", _ => {
    state.val = !state.val
    store("moondng-open:\{id}", if state.val { "1" } else { "0" })
    sync()
  })
  sync()
  box
}

///|
/// Buttons of which one is active.
fn choice(
  names : Array[(String, String)],
  read : () -> Int32,
  write : (Int32) -> Unit,
) -> Js {
  let box = create("div", "choice")
  let buttons = names.mapi((i, name) => {
    let b = button(name.0, name.1, "", () => {
      write(i)
      refresh()
    })
    box.add(b)
    b
  })
  let sync = () => {
    for i, b in buttons {
      b.mark("on", read() == i)
      b.attr("aria-pressed", (read() == i).to_string())
    }
  }
  app.sync.push(sync)
  sync()
  box
}
