// SPDX-License-Identifier: Apache-2.0

///|
/// Looks to start from. Each one only names what it changes.
let presets : Array[(String, String, String)] = [
  (
    "通透",
    "Clear",
    (
      #|{"contrast":14,"highlights":-35,"shadows":22,"whites":14,"blacks":-8,"clarity":14,"dehaze":10,"vibrance":18}
    ),
  ),
  (
    "柔和",
    "Soft",
    (
      #|{"contrast":-14,"highlights":-28,"shadows":26,"blacks":14,"clarity":-18,"vibrance":6,"saturation":-6}
    ),
  ),
  (
    "胶片",
    "Film",
    (
      #|{"contrast":8,"highlights":-30,"shadows":14,"curve":[[0,0.055],[0.25,0.235],[0.75,0.785],[1,0.965]],"saturation":-8,"shadow_tint":{"hue":215,"strength":22},"highlight_tint":{"hue":75,"strength":20},"grain":22}
    ),
  ),
  (
    "金色时刻",
    "Golden",
    (
      #|{"highlights":-25,"shadows":16,"vibrance":14,"midtone_tint":{"hue":70,"strength":16},"highlight_tint":{"hue":75,"strength":34},"mixer":[{},{"saturation":12,"luminance":6},{"hue":-14,"saturation":8},{"hue":-22,"saturation":-14},{},{"saturation":-10},{},{}]}
    ),
  ),
  (
    "冷夜",
    "Blue night",
    (
      #|{"contrast":12,"highlights":-20,"blacks":-6,"shadow_tint":{"hue":250,"strength":34},"midtone_tint":{"hue":245,"strength":12},"highlight_tint":{"hue":70,"strength":14},"saturation":-10,"vignette":-18}
    ),
  ),
  (
    "褪色",
    "Faded",
    (
      #|{"contrast":-10,"blacks":46,"highlights":-24,"saturation":-24,"curve":[[0,0.08],[0.5,0.52],[1,0.94]],"grain":14}
    ),
  ),
  (
    "黑白",
    "Black & white",
    (
      #|{"monochrome":true,"contrast":12,"highlights":-18,"shadows":10,"clarity":12}
    ),
  ),
  (
    "黑白·浓",
    "Dramatic B&W",
    (
      #|{"monochrome":true,"contrast":38,"highlights":-34,"shadows":-8,"whites":18,"blacks":-22,"clarity":34,"dehaze":12,"vignette":-24,"grain":18}
    ),
  ),
]

///|
/// Put a look on top of the current white balance, crop, detail and local
/// adjustments.
fn with_preset(now : @edit.Edits, text : String) -> @edit.Edits {
  for_photo({
    ..parse_edits(text),
    temperature: now.temperature,
    tint: now.tint,
    exposure: now.exposure,
    sharpen: now.sharpen,
    sharpen_radius: now.sharpen_radius,
    sharpen_masking: now.sharpen_masking,
    noise: now.noise,
    color_noise: now.color_noise,
    geometry: now.geometry,
    locals: now.locals,
  })
}

///|
/// Resting the pointer on a look shows it on the photograph.
fn preset_shelf() -> Js {
  let box = create("div", "presets")
  for preset in presets {
    let (zh, en, text) = preset
    let b = button(zh, en, "", () => {
      app.trying = None
      change(with_preset(edits(), text))
    })
    b.on("pointerenter", e => {
      if e.str("pointerType") == "mouse" && view.ready {
        app.trying = Some(with_preset(edits(), text))
        view.redraw(draft=true)
      }
    })
    b.on("pointerleave", _ => {
      if app.trying is Some(_) {
        app.trying = None
        view.redraw()
      }
    })
    app.sync.push(() => {
      let now = edits()
      b.mark(
        "on",
        app.current is Some(_) &&
        now != starting() &&
        with_preset(now, text) == now,
      )
    })
    // Color grading is the defining feature of these looks.
    box.add(
      if en == "Golden" || en == "Blue night" || en == "Film" {
        color_only(b)
      } else {
        b
      },
    )
  }
  box
}
