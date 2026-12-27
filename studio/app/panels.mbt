// SPDX-License-Identifier: Apache-2.0

///|
/// White balance chosen by the camera, or daylight without a photograph.
fn shot_white() -> (Double, Double) {
  match app.current {
    Some({ info: Some(info), .. }) if info.temperature > 0.0 =>
      (info.temperature, info.tint)
    _ => (5500.0, 0.0)
  }
}

///|
fn white(e : @edit.Edits) -> (Double, Double) {
  match e.temperature {
    Some(v) => (v, e.tint)
    None => {
      let (temperature, tint) = shot_white()
      (temperature, tint + e.tint)
    }
  }
}

///|
/// Going back to the camera's values removes the adjustment.
fn with_white(
  e : @edit.Edits,
  temperature : Double,
  tint : Double,
) -> @edit.Edits {
  let (t, g) = shot_white()
  if (t - temperature).abs() < 0.5 && (g - tint).abs() < 0.05 {
    { ..e, temperature: None, tint: 0.0, }
  } else {
    {
      ..e,
      temperature: Some(temperature.clamp(min=2000.0, max=15000.0)),
      tint: tint.clamp(min=-150.0, max=150.0),
    }
  }
}

///|
let ratio_warm = "linear-gradient(90deg,#4a78c4,#8f98a3 45%,#d9a441)"

///|
let ratio_tint = "linear-gradient(90deg,#4f9a57,#8d8d8d 50%,#b05aa8)"

///|
fn white_controls() -> Array[Control] {
  [
    {
      ..amount(
        "色温",
        "Temperature",
        e => white(e).0,
        (e, v) => with_white(e, v, white(e).1),
        low=2000.0,
        high=15000.0,
        step=50.0,
        paint=ratio_warm,
      ),
      zero: () => shot_white().0,
    },
    {
      ..amount(
        "色调",
        "Tint",
        e => white(e).1,
        (e, v) => with_white(e, white(e).0, v),
        low=-150.0,
        high=150.0,
        paint=ratio_tint,
      ),
      zero: () => shot_white().1,
    },
  ]
}

///|
fn light_controls() -> Array[Control] {
  [
    amount(
      "曝光",
      "Exposure",
      e => e.exposure,
      (e, v) => { ..e, exposure: v, },
      low=-5.0,
      high=5.0,
      step=0.05,
      digits=2,
    ),
    amount("亮度", "Brightness", e => e.brightness, (e, v) => {
      ..e,
      brightness: v,
    }),
    amount("对比度", "Contrast", e => e.contrast, (e, v) => {
      ..e,
      contrast: v,
    }),
    amount("高光", "Highlights", e => e.highlights, (e, v) => {
      ..e,
      highlights: v,
    }),
    amount("阴影", "Shadows", e => e.shadows, (e, v) => { ..e, shadows: v, }),
    amount("白色", "Whites", e => e.whites, (e, v) => { ..e, whites: v, }),
    amount("黑色", "Blacks", e => e.blacks, (e, v) => { ..e, blacks: v, }),
  ]
}

///|
fn presence_controls() -> Array[Control] {
  [
    amount("清晰度", "Clarity", e => e.clarity, (e, v) => {
      ..e,
      clarity: v,
    }),
    amount("去雾", "Dehaze", e => e.dehaze, (e, v) => { ..e, dehaze: v, }),
    amount(
      "自然饱和度",
      "Vibrance",
      e => e.vibrance,
      (e, v) => { ..e, vibrance: v, },
      color=true,
      paint="linear-gradient(90deg,#777,#8d7f86 40%,#6f8fa8 60%,#c47a4a)",
    ),
    amount(
      "饱和度",
      "Saturation",
      e => e.saturation,
      (e, v) => { ..e, saturation: v, },
      color=true,
      paint="linear-gradient(90deg,#777,#a36a6a 40%,#5a86c0 65%,#d9772f)",
    ),
  ]
}

///|
fn detail_controls() -> Array[Control] {
  [
    amount(
      "锐化",
      "Sharpening",
      e => e.sharpen,
      (e, v) => { ..e, sharpen: v, },
      low=0.0,
      high=150.0,
      zero=starting().sharpen,
    ),
    amount(
      "半径",
      "Radius",
      e => e.sharpen_radius,
      (e, v) => { ..e, sharpen_radius: v, },
      low=0.5,
      high=3.0,
      zero=1.0,
      step=0.1,
      digits=1,
    ),
    amount(
      "只锐化边缘",
      "Edges only",
      e => e.sharpen_masking,
      (e, v) => { ..e, sharpen_masking: v, },
      low=0.0,
      zero=starting().sharpen_masking,
    ),
    amount(
      "降噪",
      "Noise",
      e => e.noise,
      (e, v) => { ..e, noise: v, },
      low=0.0,
    ),
    amount(
      "彩色噪点",
      "Color noise",
      e => e.color_noise,
      (e, v) => { ..e, color_noise: v, },
      color=true,
      low=0.0,
      zero=starting().color_noise,
    ),
  ]
}

///|
fn effect_controls() -> Array[Control] {
  [
    amount("暗角", "Vignette", e => e.vignette, (e, v) => {
      ..e,
      vignette: v,
    }),
    amount(
      "颗粒",
      "Grain",
      e => e.grain,
      (e, v) => { ..e, grain: v, },
      low=0.0,
    ),
  ]
}

///|
fn toggle(
  zh : String,
  en : String,
  read : () -> Bool,
  write : (Bool) -> Unit,
) -> Js {
  let b = button(zh, en, "toggle", () => {
    write(!read())
    refresh()
  })
  let sync = () => {
    b.mark("on", read())
    b.attr("aria-pressed", read().to_string())
  }
  app.sync.push(sync)
  sync()
  b
}

///|
fn row(css : String, parts : Array[Js]) -> Js {
  let box = create("div", css)
  for part in parts {
    box.add(part)
  }
  box
}

///|
/// The names and colors of the mixer, from red to magenta.
let band_names : Array[(String, String, String)] = [
  ("红", "Red", "#d8504c"),
  ("橙", "Orange", "#e08a3c"),
  ("黄", "Yellow", "#d8c241"),
  ("绿", "Green", "#5fae57"),
  ("浅绿", "Aqua", "#3fb0a8"),
  ("蓝", "Blue", "#4a83d8"),
  ("紫", "Purple", "#8b67d1"),
  ("洋红", "Magenta", "#cf5aa6"),
]

///|
/// Hue, saturation or lightness of the eight colors.
fn mixer_panel() -> Js {
  let page = Ref(0)
  let pages = Array::makei(3, kind => {
    let box = create("div", "")
    for i, name in band_names {
      let before = band_names[(i + 7) % 8].2
      let after = band_names[(i + 1) % 8].2
      let paint = match kind {
        0 => "linear-gradient(90deg,\{before},\{name.2} 50%,\{after})"
        1 => "linear-gradient(90deg,#808080,\{name.2})"
        _ => "linear-gradient(90deg,#1d1d1d,\{name.2} 60%,#eee)"
      }
      box.add(
        slider(
          amount(
            name.0,
            name.1,
            e => {
              let band = e.mixer[i]
              match kind {
                0 => band.hue
                1 => band.saturation
                _ => band.luminance
              }
            },
            (e, v) => {
              let mixer = e.mixer.copy()
              mixer[i] = match kind {
                0 => { ..mixer[i], hue: v, }
                1 => { ..mixer[i], saturation: v, }
                _ => { ..mixer[i], luminance: v, }
              }
              { ..e, mixer, }
            },
            paint~,
          ),
        ),
      )
    }
    box
  })
  let tabs = choice(
    [("色相", "Hue"), ("饱和度", "Saturation"), ("明亮度", "Lightness")],
    () => page.val,
    i => page.val = i,
  )
  let sync = () => {
    for i, box in pages {
      box.show(i == page.val)
    }
  }
  app.sync.push(sync)
  sync()
  row("", [tabs, ..pages])
}

///|
fn sliders(controls : Array[Control]) -> Array[Js] {
  controls.map(slider)
}

///|
/// Hide a group for photographs without color.
fn color_only(box : Js) -> Js {
  app.sync.push(() => box.show(!grayscale()))
  box
}

///|
fn adjust_panel() -> Array[Js] {
  let pick = toggle("吸管取灰", "Pick gray", () => app.picking, on => {
    app.picking = on
  })
  let shot = button("恢复拍摄值", "Reset to as shot", "", () => {
    change({ ..edits(), temperature: None, tint: 0.0, })
  })
  let auto = button("自动", "Auto", "", suggest)
  let balance = section(
    "white",
    "白平衡",
    "White balance",
    [..sliders(white_controls()), row("buttons", [pick, shot])],
  )
  app.sync.push(() => balance.show(white_available()))
  [
    section(
      "light",
      "影调",
      "Light",
      [..sliders(light_controls()), row("buttons", [auto])],
    ),
    balance,
    section(
      "presence",
      "质感",
      "Presence",
      [
        ..sliders(presence_controls()),
        color_only(
          row("buttons", [
            toggle("黑白", "Black & white", () => edits().monochrome, on => {
              change({ ..edits(), monochrome: on, })
            }),
          ]),
        ),
      ],
    ),
    section("curve", "曲线", "Curve", [curve_editor()], open=false),
    color_only(
      section("mixer", "颜色", "Color mixer", [mixer_panel()], open=false),
    ),
    color_only(
      section(
        "grade",
        "色调分离",
        "Color grading",
        [grading_panel()],
        open=false,
      ),
    ),
    section(
      "detail",
      "细节",
      "Detail",
      [
        ..sliders(detail_controls()),
        row("buttons", [
          button("增强细节", "Enhance detail", "", () => {
            change(
              for_photo({
                ..edits(),
                sharpen: 40.0,
                sharpen_masking: 20.0,
                color_noise: 50.0,
              }),
            )
          }),
        ]),
      ],
      open=false,
    ),
    section(
      "effects",
      "效果",
      "Effects",
      sliders(effect_controls()),
      open=false,
    ),
  ]
}

///|
/// Let the engine choose exposure and tones.
fn suggest() -> Unit {
  let session = view.session
  if !view.ready {
    return
  }
  pool.ask(
    pool.hands[0],
    "suggest",
    { "request": Json::string("{\"edits\":\{edits().to_json().stringify()}}") },
    reply => {
      if session == view.session && reply.str("error").is_empty() {
        change(parse_edits(reply.str("edits")))
      }
    },
  )
}

// Histogram

///|
/// Red, green and blue counts of the finished picture, drawn over each
/// other.
fn draw_histogram(target : Js) -> Unit {
  let counts = view.counts
  // Ignore the few highest peaks, so a plain sky does not flatten the rest.
  let inner = []
  for c in 0..<3 {
    for i in 1..<255 {
      inner.push(counts[c * 256 + i])
    }
  }
  inner.sort()
  let top = inner[inner.length() * 97 / 100] * 1.25 + 1.0
  let width = target.num("width")
  let height = target.num("height")
  target.wipe()
  target.blend("lighter")
  for c, color in ["#7d3431", "#2d6a3a", "#33508f"] {
    let path = StringBuilder()
    path.write_string("M0 \{height}")
    for i in 0..<256 {
      let v = (counts[c * 256 + i] / top).min(1.0)
      let x = to_fixed(i.to_double() / 255.0 * width, 1)
      let y = to_fixed(height - v * (height - 2.0), 1)
      path.write_string("L\{x} \{y}")
    }
    path.write_string("L\{width} \{height}Z")
    target.path(path.to_string(), color, "", 0.0)
  }
  target.blend("source-over")
}

///|
/// Share of pixels at one end of the scale, for the clipping lamps.
fn clipped(high : Bool) -> Double {
  let counts = view.counts
  let mut sum = 0.0
  let mut most = 0.0
  for c in 0..<3 {
    most = most.max(counts[c * 256 + (if high { 255 } else { 0 })])
  }
  for i in 0..<256 {
    sum += counts[i]
  }
  if sum > 0.0 {
    most / sum
  } else {
    0.0
  }
}
