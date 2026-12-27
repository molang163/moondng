// SPDX-License-Identifier: Apache-2.0

///|
/// An OKLab color as a CSS color.
fn css_color(light : Double, a : Double, b : Double) -> String {
  let l = light + 0.3963377774 * a + 0.2158037573 * b
  let m = light - 0.1055613458 * a - 0.0638541728 * b
  let s = light - 0.0894841775 * a - 1.2914855480 * b
  let l = l * l * l
  let m = m * m * m
  let s = s * s * s
  fn code(v : Double) -> String {
    let v = v.clamp(min=0.0, max=1.0)
    let v = if v <= 0.0031308 {
      v * 12.92
    } else {
      1.055 * @math.pow(v, 1.0 / 2.4) - 0.055
    }
    to_fixed(v * 255.0, 0)
  }

  let red = code(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s)
  let green = code(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s)
  let blue = code(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
  "rgb(\{red},\{green},\{blue})"
}

///|
/// Colors around the wheel at the hue angles the engine uses.
let wheel_paint : String = {
  let stops = []
  for i in 0..<=36 {
    // CSS turns clockwise from the top, the engine counterclockwise from the
    // right.
    let hue = (90.0 - 10.0 * i.to_double()) * @math.PI / 180.0
    stops.push(css_color(0.68, 0.13 * @math.cos(hue), 0.13 * @math.sin(hue)))
  }
  "radial-gradient(closest-side,#7d7d7d 4%,transparent),conic-gradient(\{stops.join(",")})"
}

///|
/// A color wheel: the angle is the hue and the distance the strength.
fn wheel(
  zh : String,
  en : String,
  read : (@edit.Edits) -> @edit.Tint,
  write : (@edit.Edits, @edit.Tint) -> @edit.Edits,
) -> Js {
  let box = create("div", "wheel")
  let disc = create("div", "disc")
  let knob = create("b", "")
  disc.style("background", wheel_paint)
  disc.add(knob)
  let held = Ref(false)
  fn put(e : Js) {
    let half = disc.box_width() / 2.0
    let x = (e.num("clientX") - disc.box_left() - half) / half
    let y = (disc.box_top() + half - e.num("clientY")) / half
    let strength = ((x * x + y * y).sqrt() * 100.0).round().min(100.0)
    let hue = @math.atan2(y, x) * 180.0 / @math.PI
    let hue = (if hue < 0.0 { hue + 360.0 } else { hue }).round()
    let now = edits()
    change(write(now, { ..read(now), hue, strength, }), moving=true)
  }

  disc.on("pointerdown", e => {
    if app.current is None {
      return
    }
    stop(e)
    disc.capture(e)
    held.val = true
    put(e)
  })
  disc.on("pointermove", e => if held.val { put(e) })
  fn release(_ : Js) {
    if held.val {
      held.val = false
      settle()
    }
  }

  disc.on("pointerup", release)
  disc.on("pointercancel", release)
  disc.on("dblclick", e => {
    stop(e)
    let now = edits()
    change(write(now, { hue: 0.0, strength: 0.0, luminance: 0.0, }))
  })
  let sync = () => {
    let tint = read(edits())
    let angle = tint.hue * @math.PI / 180.0
    let r = tint.strength / 100.0 * 50.0
    knob.style("left", "\{50.0 + r * @math.cos(angle)}%")
    knob.style("top", "\{50.0 - r * @math.sin(angle)}%")
    box.mark("changed", tint.strength > 0.0)
  }
  app.sync.push(sync)
  sync()
  box.add(caption(zh, en, "name"))
  box.add(disc)
  box
}

///|
fn grading_panel() -> Js {
  let parts : Array[
    (
      String,
      String,
      String,
      String,
      (@edit.Edits) -> @edit.Tint,
      (@edit.Edits, @edit.Tint) -> @edit.Edits,
    ),
  ] = [
    (
      "阴影",
      "Shadows",
      "阴影亮度",
      "Shadow level",
      e => e.shadow_tint,
      (e, t) => { ..e, shadow_tint: t, },
    ),
    (
      "中间调",
      "Midtones",
      "中间调亮度",
      "Midtone level",
      e => e.midtone_tint,
      (e, t) => { ..e, midtone_tint: t, },
    ),
    (
      "高光",
      "Highlights",
      "高光亮度",
      "Highlight level",
      e => e.highlight_tint,
      (e, t) => { ..e, highlight_tint: t, },
    ),
  ]
  let wheels = create("div", "wheels")
  let box = create("div", "")
  box.add(wheels)
  for part in parts {
    let (zh, en, level_zh, level_en, read, write) = part
    wheels.add(wheel(zh, en, read, write))
    box.add(
      slider(
        amount(level_zh, level_en, e => read(e).luminance, (e, v) => {
          write(e, { ..read(e), luminance: v, })
        }),
      ),
    )
  }
  box
}
