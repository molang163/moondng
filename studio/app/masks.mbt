// SPDX-License-Identifier: Apache-2.0

///|
/// Local adjustments on the picture: their handles, the brush and the list
/// in the panel.
priv struct MaskView {
  lines : Js
  dashes : Js
  dots : Js
  ring : Js
  /// Tint the area of the selected adjustment.
  mut shown : Bool
  mut adding : Adding
  /// The handle in use, counted from 1.
  mut grab : Int32
  /// Photograph position and shape when the pointer went down.
  mut from : (Double, Double)
  mut start : @edit.Shape?
  /// Brush size as a share of the longer side, and its soft part.
  mut radius : Double
  mut softness : Double
  mut erase : Bool
  mut listed : String
}

///|
/// What the next drag on the picture creates.
#derive(Eq)
priv enum Adding {
  Nothing
  Linear
  Radial
}

///|
let mask_view : MaskView = {
  lines: create_svg("path"),
  dashes: create_svg("path"),
  dots: create_svg("path"),
  ring: create_svg("path"),
  shown: true,
  adding: Nothing,
  grab: 0,
  from: (0.0, 0.0),
  start: None,
  radius: 0.06,
  softness: 0.6,
  erase: false,
  listed: "",
}

///|
fn selected() -> @edit.Local? {
  edits().locals.get(app.mask)
}

///|
fn write_local(local_edit : @edit.Local, moving : Bool) -> Unit {
  let locals = edits().locals.copy()
  if app.mask >= 0 && app.mask < locals.length() {
    locals[app.mask] = local_edit
    change({ ..edits(), locals, }, moving~)
  }
}

///|
fn write_shape(shape : @edit.Shape, moving : Bool) -> Unit {
  if selected() is Some(l) {
    write_local({ ..l, shape, }, moving)
  }
}

///|
fn add_local(shape : @edit.Shape, moving : Bool) -> Unit {
  let locals = edits().locals.copy()
  locals.push(@edit.Local::new(shape))
  app.mask = locals.length() - 1
  mask_view.shown = true
  change({ ..edits(), locals, }, moving~)
}

///|
fn remove_local(index : Int32) -> Unit {
  let locals = edits().locals.copy()
  if index >= 0 && index < locals.length() {
    ignore(locals.remove(index))
    if app.mask >= index {
      app.mask -= 1
    }
    if app.mask < 0 && !locals.is_empty() {
      app.mask = 0
    }
    change({ ..edits(), locals, })
  }
}

///|
/// Photograph position under the pointer as fractions of its size.
fn pointed_share(e : Js) -> (Double, Double) {
  let (x, y) = view.pointed(e)
  let (px, py) = to_photo(mapping(), x, y)
  let (w, h) = photo_size()
  (px / w.to_double(), py / h.to_double())
}

///|
/// Place of a photograph position on the stage.
fn share_on_screen(p : @edit.Point) -> (Double, Double) {
  let (w, h) = photo_size()
  let (x, y) = from_photo(mapping(), p.x * w.to_double(), p.y * h.to_double())
  view.on_screen(x, y)
}

///|
/// Handles of a shape. The first moves it.
fn handles(shape : @edit.Shape) -> Array[@edit.Point] {
  match shape {
    Linear(p, q) => [{ x: (p.x + q.x) / 2.0, y: (p.y + q.y) / 2.0, }, p, q]
    Radial(center, rx, ry, angle~, ..) => {
      let points = [center]
      for i in 0..<4 {
        points.push(on_ellipse(center, rx, ry, angle, i.to_double() * 90.0))
      }
      points
    }
    _ => []
  }
}

///|
fn on_ellipse(
  center : @edit.Point,
  rx : Double,
  ry : Double,
  angle : Double,
  at : Double,
) -> @edit.Point {
  let (w, h) = photo_size()
  let w = w.to_double()
  let h = h.to_double()
  let t = at * @math.PI / 180.0
  let u = rx * w * @math.cos(t)
  let v = ry * h * @math.sin(t)
  let a = angle * @math.PI / 180.0
  {
    x: center.x + (u * @math.cos(a) - v * @math.sin(a)) / w,
    y: center.y + (u * @math.sin(a) + v * @math.cos(a)) / h,
  }
}

///|
fn MaskView::target(_ : MaskView, e : Js) -> Int32 {
  guard selected() is Some(l) else { return 0 }
  let x = e.num("clientX") - view.box.box_left()
  let y = e.num("clientY") - view.box.box_top()
  let mut best = 0
  let mut distance = if touch_screen() { 28.0 } else { 14.0 }
  for i, p in handles(l.shape) {
    let (hx, hy) = share_on_screen(p)
    let d = ((hx - x) * (hx - x) + (hy - y) * (hy - y)).sqrt()
    if d < distance {
      best = i + 1
      distance = d
    }
  }
  best
}

///|
fn MaskView::press(self : MaskView, e : Js) -> Bool {
  let (x, y) = pointed_share(e)
  self.from = (x, y)
  match self.adding {
    Linear => {
      add_local(Linear({ x, y, }, { x, y: y + 0.001, }), true)
      self.adding = Nothing
      self.grab = 3
      self.start = selected().map(l => l.shape)
      return true
    }
    Radial => {
      add_local(Radial({ x, y, }, 0.02, 0.02, angle=0.0, feather=0.6), true)
      self.adding = Nothing
      self.grab = 10
      self.start = selected().map(l => l.shape)
      return true
    }
    Nothing => ()
  }
  guard selected() is Some(l) else { return false }
  self.start = Some(l.shape)
  if l.shape is Brush(strokes) {
    self.shown = true
    let list = strokes.copy()
    list.push({
      points: [{ x, y, }],
      radius: self.radius,
      softness: self.softness,
      erase: self.erase != e.flag("altKey"),
    })
    write_shape(Brush(list), true)
    return true
  }
  self.grab = self.target(e)
  self.grab > 0
}

///|
fn MaskView::drag(self : MaskView, e : Js) -> Unit {
  let (x, y) = pointed_share(e)
  let dx = x - self.from.0
  let dy = y - self.from.1
  let (w, h) = photo_size()
  let w = w.to_double()
  let h = h.to_double()
  fn moved(p : @edit.Point) -> @edit.Point {
    { x: p.x + dx, y: p.y + dy, }
  }

  self.draw_ring(Some(e))
  match self.start {
    Some(Linear(p, q)) =>
      write_shape(
        match self.grab {
          1 => Linear(moved(p), moved(q))
          2 => Linear(moved(p), q)
          _ => Linear(p, moved(q))
        },
        true,
      )
    Some(Radial(center, rx, ry, angle~, feather~)) =>
      if self.grab == 1 {
        write_shape(Radial(moved(center), rx, ry, angle~, feather~), true)
      } else if self.grab == 10 {
        write_shape(
          Radial(
            center,
            dx.abs().max(0.01),
            dy.abs().max(0.01),
            angle~,
            feather~,
          ),
          true,
        )
      } else {
        // The handle follows the pointer, which also turns the ellipse.
        let u = (x - center.x) * w
        let v = (y - center.y) * h
        let size = (u * u + v * v).sqrt().max(4.0)
        let quarter = (self.grab - 2).to_double() * 90.0
        let mut turn = @math.atan2(v, u) * 180.0 / @math.PI - quarter
        while turn < -180.0 {
          turn += 360.0
        }
        let change = turn - angle
        let change = change - 360.0 * (change / 360.0).round()
        let turn = if change.abs() < 5.0 { angle } else { angle + change }
        let turn = turn - 360.0 * (turn / 360.0).round()
        write_shape(
          if self.grab % 2 == 0 {
            Radial(center, size / w, ry, angle=turn, feather~)
          } else {
            Radial(center, rx, size / h, angle=turn, feather~)
          },
          true,
        )
      }
    Some(Brush(_)) =>
      if selected() is Some({ shape: Brush(strokes), .. }) &&
        strokes.last() is Some(stroke) {
        let points = stroke.points
        let last = points[points.length() - 1]
        let u = (x - last.x) * w
        let v = (y - last.y) * h
        let gap = stroke.radius * w.max(h) * 0.12
        if u * u + v * v >= gap * gap {
          let points = points.copy()
          points.push({ x, y, })
          let list = strokes.copy()
          list[list.length() - 1] = { ..stroke, points, }
          write_shape(Brush(list), true)
        }
      }
    _ => ()
  }
}

///|
fn MaskView::release(self : MaskView) -> Unit {
  self.grab = 0
  self.start = None
  settle()
}

///|
fn MaskView::hover(self : MaskView, e : Js) -> Unit {
  self.draw_ring(Some(e))
  let brush = selected() is Some({ shape: Brush(_), .. }) &&
    self.adding == Nothing
  view.box.style(
    "cursor",
    if brush {
      "none"
    } else if self.adding != Nothing {
      "crosshair"
    } else {
      match self.target(e) {
        0 => ""
        1 => "move"
        _ => "grab"
      }
    },
  )
}

///|
/// Outline of the brush at the pointer.
fn MaskView::draw_ring(self : MaskView, event : Js?) -> Unit {
  let on = app.tool == Mask &&
    self.adding == Nothing &&
    selected() is Some({ shape: Brush(_), .. })
  guard on && event is Some(e) else {
    self.ring.attr("d", "")
    return
  }
  let x = e.num("clientX") - view.box.box_left()
  let y = e.num("clientY") - view.box.box_top()
  let (w, h) = photo_size()
  let r = self.radius * w.max(h).to_double() * view.zoom / pixel_ratio()
  let inner = r * (1.0 - self.softness)
  let path = StringBuilder()
  for r in [r, inner] {
    if r > 1.0 {
      path.write_string(
        "M\{x - r} \{y}a\{r} \{r} 0 1 0 \{2.0 * r} 0a\{r} \{r} 0 1 0 \{-2.0 * r} 0",
      )
    }
  }
  let erase = self.erase != e.flag("altKey")
  let sign = if erase {
    "M\{x - 4.0} \{y}h8"
  } else {
    "M\{x - 4.0} \{y}h8M\{x} \{y - 4.0}v8"
  }
  path.write_string(sign)
  self.ring.attr("d", path.to_string())
}

///|
/// Draw the handles of the selected adjustment.
fn MaskView::draw(self : MaskView) -> Unit {
  let lines = StringBuilder()
  let dashes = StringBuilder()
  let dots = StringBuilder()
  if app.tool == Mask && view.ready && selected() is Some(l) {
    match l.shape {
      Linear(p, q) => {
        let (x0, y0) = share_on_screen(p)
        let (x1, y1) = share_on_screen(q)
        let dx = x1 - x0
        let dy = y1 - y0
        let size = (dx * dx + dy * dy).sqrt().max(0.001)
        // Long lines across the direction of the gradient.
        let u = -dy / size * 4000.0
        let v = dx / size * 4000.0
        lines.write_string("M\{x0 - u} \{y0 - v}L\{x0 + u} \{y0 + v}")
        lines.write_string("M\{x0} \{y0}L\{x1} \{y1}")
        dashes.write_string("M\{x1 - u} \{y1 - v}L\{x1 + u} \{y1 + v}")
      }
      Radial(center, rx, ry, angle~, feather~) =>
        for part in [(lines, 1.0), (dashes, (1.0 - feather).max(0.02))] {
          let (path, k) = part
          for i in 0..<72 {
            let p = on_ellipse(
              center,
              rx * k,
              ry * k,
              angle,
              i.to_double() * 5.0,
            )
            let (x, y) = share_on_screen(p)
            path.write_string(if i == 0 { "M" } else { "L" })
            path.write_string("\{to_fixed(x, 1)} \{to_fixed(y, 1)}")
          }
          path.write_string("Z")
        }
      _ => ()
    }
    for i, p in handles(l.shape) {
      let (x, y) = share_on_screen(p)
      let r = if i == 0 { 6.5 } else { 5.0 }
      dots.write_string(
        "M\{x - r} \{y}a\{r} \{r} 0 1 0 \{2.0 * r} 0a\{r} \{r} 0 1 0 \{-2.0 * r} 0Z",
      )
    }
  }
  self.lines.attr("d", lines.to_string())
  self.dashes.attr("d", dashes.to_string())
  self.dots.attr("d", dots.to_string())
  if app.tool != Mask {
    self.ring.attr("d", "")
  }
}

///|
/// A slider for the selected adjustment.
fn local_amount(
  zh : String,
  en : String,
  read : (@edit.Local) -> Double,
  write : (@edit.Local, Double) -> @edit.Local,
  low~ : Double = -100.0,
  high~ : Double = 100.0,
  step~ : Double = 1.0,
  digits~ : Int32 = 0,
  paint~ : String = "",
  color~ : Bool = false,
) -> Control {
  amount(
    zh,
    en,
    e => e.locals.get(app.mask).map(read).unwrap_or(0.0),
    (e, v) => {
      let locals = e.locals.copy()
      if app.mask >= 0 && app.mask < locals.length() {
        locals[app.mask] = write(locals[app.mask], v)
        // Show the effect instead of the area.
        mask_view.shown = false
      }
      { ..e, locals, }
    },
    low~,
    high~,
    step~,
    digits~,
    paint~,
    color~,
  )
}

///|
fn local_controls() -> Array[Control] {
  [
    local_amount(
      "曝光",
      "Exposure",
      l => l.exposure,
      (l, v) => { ..l, exposure: v, },
      low=-5.0,
      high=5.0,
      step=0.05,
      digits=2,
    ),
    local_amount("高光", "Highlights", l => l.highlights, (l, v) => {
      ..l,
      highlights: v,
    }),
    local_amount("阴影", "Shadows", l => l.shadows, (l, v) => {
      ..l,
      shadows: v,
    }),
    local_amount("清晰度", "Clarity", l => l.clarity, (l, v) => {
      ..l,
      clarity: v,
    }),
    local_amount(
      "冷暖",
      "Warmth",
      l => l.warmth,
      (l, v) => { ..l, warmth: v, },
      color=true,
      paint=ratio_warm,
    ),
    local_amount(
      "色调",
      "Tint",
      l => l.tint,
      (l, v) => { ..l, tint: v, },
      color=true,
      paint=ratio_tint,
    ),
    local_amount(
      "饱和度",
      "Saturation",
      l => l.saturation,
      (l, v) => { ..l, saturation: v, },
      color=true,
    ),
  ]
}

///|
/// A slider that belongs to the brush and not to the photograph.
fn brush_amount(
  zh : String,
  en : String,
  read : () -> Double,
  write : (Double) -> Unit,
  low~ : Double,
  high~ : Double,
) -> Control {
  amount(
    zh,
    en,
    _ => read(),
    (e, v) => {
      write(v)
      e
    },
    low~,
    high~,
    zero=read(),
  )
}

///|
fn shape_name(shape : @edit.Shape) -> String {
  match shape {
    Linear(_, _) => say("渐变", "Linear")
    Radial(_, _, _, ..) => say("径向", "Radial")
    Brush(_) => say("画笔", "Brush")
    Stored(name) => name
  }
}

///|
fn mask_panel() -> Array[Js] {
  let overlay = by_id("overlay")
  for
    part in [
      (mask_view.lines, "lines"),
      (mask_view.dashes, "dashes"),
      (mask_view.dots, "dots"),
      (mask_view.ring, "ring"),
    ] {
    part.0.attr("class", part.1)
    overlay.add(part.0)
  }
  view.placed.push(() => mask_view.draw())
  let start = (adding : Adding) => {
    mask_view.adding = adding
    app.mask = -1
    refresh()
    view.redraw()
  }
  fn shape(paths : String, zh : String, en : String, kind : Adding) -> Js {
    let b = symbol(paths, zh, en, "toggle", () => {
      start(if mask_view.adding == kind { Nothing } else { kind })
    })
    app.sync.push(() => {
      b.mark("on", mask_view.adding == kind)
      b.attr("aria-pressed", (mask_view.adding == kind).to_string())
    })
    b
  }

  let add = row("cards add", [
    shape("M4 4h16v16H4zM4 8h16M4 11h16M4 13.5h16", "渐变", "Linear", Linear),
    shape(
      "M12 5C7 5 3 8 3 12s4 7 9 7 9-3 9-7-4-7-9-7M12 9.5c-2.3 0-4 1-4 2.5s1.7 2.5 4 2.5 4-1 4-2.5-1.7-2.5-4-2.5",
      "径向",
      "Radial",
      Radial,
    ),
    symbol(
      "m20 4-9.5 9.5M10 13a3.6 3.6 0 0 0-4 3.5c0 2-1.5 2.5-3 2.5 1.2 1.5 3 2 4.7 2A4.2 4.2 0 0 0 12 17c0-2-.8-3.3-2-4Z",
      "画笔",
      "Brush",
      "",
      () => {
        mask_view.adding = Nothing
        mask_view.erase = false
        add_local(Brush([]), false)
      },
    ),
  ])
  let help = create("p", "help")
  let list = create("div", "locals")
  let brush = create("div", "")
  for
    control in [
      brush_amount(
        "画笔大小",
        "Brush size",
        () => (mask_view.radius * 1000.0).round(),
        v => mask_view.radius = v / 1000.0,
        low=4.0,
        high=300.0,
      ),
      brush_amount(
        "边缘柔和",
        "Softness",
        () => (mask_view.softness * 100.0).round(),
        v => mask_view.softness = v / 100.0,
        low=0.0,
        high=100.0,
      ),
    ] {
    brush.add(slider(control))
  }
  brush.add(
    choice(
      [("涂抹", "Paint"), ("擦除", "Erase")],
      () => if mask_view.erase { 1 } else { 0 },
      i => mask_view.erase = i == 1,
    ),
  )
  let feather = slider(
    local_amount(
      "羽化",
      "Feather",
      l => {
        if l.shape is Radial(_, _, _, feather~, ..) {
          feather * 100.0
        } else {
          0.0
        }
      },
      (l, v) => {
        match l.shape {
          Radial(c, rx, ry, angle~, ..) =>
            { ..l, shape: Radial(c, rx, ry, angle~, feather=v / 100.0), }
          _ => l
        }
      },
      low=0.0,
    ),
  )
  let amounts = section(
    "local",
    "这一块的调整",
    "Inside this area",
    [
      ..sliders(local_controls()),
      row("buttons", [
        toggle("显示范围", "Show area", () => mask_view.shown, on => {
          mask_view.shown = on
          view.redraw()
        }),
        toggle(
          "反选",
          "Invert",
          () => selected() is Some({ invert: true, .. }),
          on => {
            if selected() is Some(l) {
              mask_view.shown = true
              write_local({ ..l, invert: on, }, false)
            }
          },
        ),
      ]),
    ],
  )
  app.sync.push(() => {
    let e = edits()
    if app.mask >= e.locals.length() {
      app.mask = -1
    }
    help.say(
      match mask_view.adding {
        Linear =>
          say(
            "在照片上按住拖动：从要调整的一边拖向不动的一边。",
            "Drag on the photo, from the side to adjust towards the side to keep.",
          )
        Radial =>
          say(
            "在照片上从中心往外拖出一个椭圆。", "Drag an ellipse on the photo, starting from its center.",
          )
        Nothing =>
          if e.locals.is_empty() {
            say(
              "只改照片的一部分。渐变适合天空，径向适合人物，画笔想涂哪里涂哪里。",
              "Change only a part of the photo. Linear suits skies, radial suits people, and the brush goes anywhere.",
            )
          } else {
            ""
          }
      },
    )
    let brushing = selected() is Some({ shape: Brush(_), .. })
    brush.show(brushing)
    feather.show(selected() is Some({ shape: Radial(_, _, _, ..), .. }))
    amounts.show(selected() is Some(_))
    // The list changes rarely, so build it again only then.
    let text = StringBuilder()
    text.write_string("\{app.chinese} \{app.mask}")
    for l in e.locals {
      text.write_string(" \{shape_name(l.shape)} \{l.enabled}")
    }
    if text.to_string() != mask_view.listed {
      mask_view.listed = text.to_string()
      list.clear()
      for i, l in e.locals {
        list.add(local_entry(i, l))
      }
    }
    mask_view.draw()
  })
  [
    section("masks", "局部调整", "Local adjustments", [
      add, help, list, brush, feather,
    ]),
    amounts,
  ]
}

///|
/// One line of the list: select, switch off and remove.
fn local_entry(index : Int32, l : @edit.Local) -> Js {
  let entry = create("div", "local")
  let name = create("button", "")
  name.attr("type", "button")
  name.say("\{shape_name(l.shape)} \{index + 1}")
  name.on("click", _ => {
    app.mask = index
    mask_view.adding = Nothing
    mask_view.shown = true
    refresh()
    view.redraw()
  })
  let eye = create("button", "icon")
  eye.attr("type", "button")
  eye.attr("title", say("开关", "Switch on or off"))
  eye.add(
    icon(
      if l.enabled {
        "M2 12q10-15 20 0-10 15-20 0ZM12 9a3 3 0 1 0 0 6 3 3 0 0 0 0-6"
      } else {
        "M2 12q10-15 20 0-10 15-20 0ZM4 4l16 16"
      },
    ),
  )
  eye.on("click", _ => {
    let locals = edits().locals.copy()
    locals[index] = { ..locals[index], enabled: !locals[index].enabled, }
    change({ ..edits(), locals, })
  })
  let bin = create("button", "icon")
  bin.attr("type", "button")
  bin.attr("title", say("删除", "Delete"))
  bin.add(icon("M5 7h14M9 7V4h6v3M7 7l1 13h8l1-13"))
  bin.on("click", _ => remove_local(index))
  entry.add(name)
  entry.add(eye)
  entry.add(bin)
  entry.mark("on", index == app.mask)
  entry.mark("off", !l.enabled)
  entry
}
