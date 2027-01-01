// SPDX-License-Identifier: Apache-2.0

///|
/// Looks to start from. Each one only names what it changes.
let presets : Array[(String, String, String)] = [
  ("原图", "Original", "{}"),
  (
    "通透",
    "Clear",
    (
      #|{"contrast":14,"highlights":-35,"shadows":22,"whites":14,"blacks":-8,"clarity":14,"dehaze":10,"vibrance":18}
    ),
  ),
  (
    "鲜艳",
    "Vivid",
    (
      #|{"contrast":10,"highlights":-22,"shadows":14,"blacks":-6,"clarity":8,"vibrance":42,"saturation":10}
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
    "Night",
    (
      #|{"contrast":12,"highlights":-20,"blacks":-6,"shadow_tint":{"hue":250,"strength":34},"midtone_tint":{"hue":245,"strength":12},"highlight_tint":{"hue":70,"strength":14},"saturation":-10,"vignette":-18}
    ),
  ),
  (
    "黑白",
    "B&W",
    (
      #|{"monochrome":true,"contrast":12,"highlights":-18,"shadows":10,"clarity":12}
    ),
  ),
  (
    "黑白·浓",
    "Noir",
    (
      #|{"monochrome":true,"contrast":38,"highlights":-34,"shadows":-8,"whites":18,"blacks":-22,"clarity":34,"dehaze":12,"vignette":-24,"grain":18}
    ),
  ),
]

///|
/// Put a look on top of the current crop, detail and local adjustments.
fn with_look(now : @edit.Edits, look : @edit.Edits) -> @edit.Edits {
  for_photo({
    ..look,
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
/// A preset also keeps the white balance and exposure, unless they came
/// with the camera's look and leave together with it.
fn with_preset(now : @edit.Edits, look : @edit.Edits) -> @edit.Edits {
  let light = if camera.answer is Found(e) &&
    now.temperature == e.temperature &&
    now.tint == e.tint &&
    now.exposure == e.exposure {
    starting()
  } else {
    now
  }
  with_look(now, {
    ..look,
    temperature: light.temperature,
    tint: light.tint,
    exposure: light.exposure,
  })
}

///|
/// The adjustments that come closest to the camera's own picture.
priv enum Match {
  Unasked
  Asking
  Found(@edit.Edits)
  Missing
}

///|
/// The camera's rendering among the looks. Its small picture is the preview
/// in the file. The adjustments are looked for on the first request.
priv struct Camera {
  mut cell : Js
  mut picture : Js
  mut restore : () -> Unit
  /// The file has a preview that can be compared with the sensor data.
  mut offered : Bool
  mut answer : Match
  /// The latest request decides what happens with the answer.
  mut wish : (Match) -> Unit
}

///|
let camera : Camera = {
  cell: nothing(),
  picture: nothing(),
  restore: () => (),
  offered: false,
  answer: Unasked,
  wish: _ => (),
}

///|
fn Camera::ask(self : Camera, wish : (Match) -> Unit) -> Unit {
  self.wish = wish
  check_picture.val = true
  match self.answer {
    Asking => ()
    Found(_) | Missing => wish(self.answer)
    Unasked => {
      guard app.current is Some(frame) else { return }
      let session = view.session
      self.answer = Asking
      self.cell.mark("busy", true)
      pool.ask(
        pool.hands[0],
        "cameraLook",
        {},
        reply => {
          guard session == view.session else { return }
          let text = reply.str("edits")
          self.answer = if text.is_empty() {
            Missing
          } else {
            Found(parse_edits(text))
          }
          self.cell.mark("busy", false)
          (self.wish)(self.answer)
          refresh()
          // A rejected match or a pointer that has already left the
          // button may not cause a redraw. Resume any paused thumbnails.
          schedule_looks()
        },
        // No hand keeps the file once its picture is decoded.
        key="file",
        value=frame.file,
      )
    }
  }
}

///|
/// Exporting starts a new session, which drops an answer on its way.
fn Camera::forget_request(self : Camera) -> Unit {
  if self.answer is Asking {
    self.answer = Unasked
    self.wish = _ => ()
    self.cell.mark("busy", false)
  }
}

///|
/// A new photograph has no preview until its file has been read.
fn Camera::leave(self : Camera) -> Unit {
  discard_adjustment()
  check_picture.val = true
  self.offered = false
  self.restore = () => ()
  self.answer = Unasked
  self.wish = _ => ()
  self.cell.mark("busy", false)
}

///|
fn end_trial() -> Unit {
  if app.trying is Some(_) {
    app.trying = None
    view.redraw()
  }
}

///|
fn camera_cell() -> Js {
  let b = create("button", "")
  b.attr("type", "button")
  camera.cell = b
  camera.picture = canvas(1, 1)
  b.add(camera.picture)
  b.add(caption("相机", "Camera", ""))
  fn chosen() -> Bool {
    view.ready &&
    camera.answer is Found(look) &&
    with_look(edits(), look) == edits()
  }

  b.on("click", _ => {
    guard view.ready else { return }
    app.trying = None
    let job = begin_adjustment()
    fn apply(answer : Match) -> Bool {
      if answer is Found(look) {
        change(with_look(edits(), look))
        b.reveal()
        if look == starting() {
          notice(
            say(
              "默认效果已经接近相机直出。", "The default look is already close to the camera's picture.",
            ),
            photo_only=true,
          )
        }
        true
      } else {
        notice(
          say(
            "没能调得更接近相机直出，照片没有改动。", "Nothing brought the photo closer to the camera's picture. It is unchanged.",
          ),
          photo_only=true,
        )
        false
      }
    }
    camera.ask(answer => job.finish(() => apply(answer)))
  })
  let resting = Ref(false)
  // A trackpad can stay over a preset when the user switches to touch.
  // A pending Camera match must not start a new trial after that touch.
  fn leave() {
    resting.val = false
    end_trial()
  }
  on_touch_start(leave)
  b.on("pointerenter", e => {
    resting.val = e.str("pointerType") == "mouse"
    // A click that still waits for its answer comes first.
    if resting.val && view.ready && !(camera.answer is Asking) && !chosen() {
      camera.ask(answer => {
        if resting.val && answer is Found(look) {
          app.trying = Some(with_look(edits(), look))
          view.redraw(draft=true)
        }
      })
    }
  })
  b.on("pointerleave", _ => leave())
  app.sync.push(() => {
    b.show(camera.offered && !grayscale())
    let missing = camera.answer is Missing
    b.mark("missing", missing)
    b.attr(
      "title",
      if missing {
        say(
          "这张照片没法照着相机直出调", "This photo cannot match the picture the camera made",
        )
      } else {
        say(
          "照着相机直出的样子调", "Match the picture the camera made",
        )
      },
    )
    let on = chosen()
    b.mark("on", on)
    b.attr("aria-pressed", on.to_string())
  })
  b
}

///|
/// A look and its small picture on the shelf.
priv struct Look {
  edits : @edit.Edits
  picture : Js
}

///|
let looks : Array[Look] = []

///|
/// The photograph and the edits that the small pictures show.
let looks_of : Ref[String] = Ref("")

///|
let looks_timer : Ref[Int32] = Ref(0)

///|
/// Safari can also lose the GPU process in the foreground, while opening a
/// photo or matching Camera. Check once at rest, never on the slider path.
let check_picture : Ref[Bool] = Ref(false)

///|
/// Every look on the current photograph, so they can be compared at a
/// glance. Resting the pointer on one also shows it in full size.
fn preset_shelf() -> Js {
  let box = create("div", "presets")
  for i, preset in presets {
    if i == 1 {
      box.add(camera_cell())
    }
    let (zh, en, text) = preset
    let look = parse_edits(text)
    let picture = create("i", "")
    let b = create("button", "")
    b.attr("type", "button")
    b.add(picture)
    b.add(caption(zh, en, ""))
    b.on("click", _ => {
      app.trying = None
      change(with_preset(edits(), look))
      b.reveal()
    })
    b.on("pointerenter", e => {
      if e.str("pointerType") == "mouse" && view.ready {
        app.trying = Some(with_preset(edits(), look))
        view.redraw(draft=true)
      }
    })
    b.on("pointerleave", _ => end_trial())
    app.sync.push(() => {
      let on = view.ready && with_preset(edits(), look) == edits()
      b.mark("on", on)
      b.attr("aria-pressed", on.to_string())
    })
    looks.push({ edits: look, picture, })
    // These are about color, or do nothing without it.
    box.add(
      if en is ("Vivid" | "Golden" | "Night" | "Film" | "B&W") {
        color_only(b)
      } else {
        b
      },
    )
  }
  let shown = Ref(0)
  app.sync.push(() => {
    if shown.val != view.session {
      shown.val = view.session
      looks_of.val = ""
      for look in looks {
        look.picture.style("background-image", "none")
      }
    }
  })
  view.drawn.push(schedule_looks)
  box
}

///|
fn schedule_looks() -> Unit {
  cancel(looks_timer.val)
  looks_timer.val = after(120.0, draw_looks)
}

///|
/// Render the small pictures one after another on every hand, and stop as
/// soon as the hands are needed for the photograph itself.
fn draw_looks() -> Unit {
  fn quiet() -> Bool {
    view.ready &&
    !(camera.answer is Asking) &&
    app.tool == Look &&
    app.grabbed is None &&
    app.trying is None &&
    !app.comparing &&
    !exporter.running
  }

  guard quiet() && !view.busy else { return }
  if check_picture.val {
    check_picture.val = false
    recover_screen()
    if view.busy {
      return
    }
  } else {
    // The photograph was repainted by the edit. Camera is the only
    // persistent canvas on the shelf and can still be blank after a GPU reset.
    recover_camera()
  }
  let k = pixel_ratio()
  let across = looks[0].picture.box_width() * k
  let down = looks[0].picture.box_height() * k
  guard across >= 8.0 && down >= 8.0 else { return }
  // Sharpness and grain cannot be seen at this size.
  fn small(look : @edit.Edits) -> String {
    let e = with_preset(edits(), look)
    { ..e, sharpen: 0.0, noise: 0.0, color_noise: 0.0, grain: 0.0, }
    .to_json()
    .stringify()
  }

  let session = view.session
  let now = "\{session} \{across} \{small(parse_edits("{}"))}"
  if now == looks_of.val {
    return
  }
  looks_of.val = now
  let (width, height) = photo_size()
  let (w, h) = edits().geometry.output_size(width, height)
  let w = w.to_double()
  let h = h.to_double()
  let scale = (across / w).max(down / h).min(1.0)
  let columns = across.min(w * scale).to_int().max(1)
  let rows = down.min(h * scale).to_int().max(1)
  let x = (w - columns.to_double() / scale) / 2.0
  // The subject of an upright photograph is rarely below its middle.
  let y = (h - rows.to_double() / scale) * 0.4
  let list = looks.map(look => small(look.edits))
  // The photograph has been idle for 120 ms. Prepare the first drag at
  // the same time as the preset thumbnails, without painting the draft.
  if view.reduction == 0 &&
    view.fit &&
    !view.busy &&
    edits().noise == 0.0 &&
    edits().color_noise == 0.0 {
    view.render_base(warm=true)
  }
  let mut next = 0
  fn work(hand : Js) {
    guard next < list.length() && looks_of.val == now else { return }
    if !quiet() {
      looks_of.val = ""
      return
    }
    let i = next
    next += 1
    pool.ask(
      hand,
      "render",
      {
        "request": request(
          list[i],
          x,
          y,
          columns,
          rows,
          scale,
          ",\"slot\":0,\"cache\":2",
        ),
        "histogram": false,
      },
      reply => {
        if looks_of.val == now && reply.str("error").is_empty() {
          if looks[i].picture.backdrop(reply.get("buffer"), columns, rows) {
            // A reset during thumbnail encoding can also erase the photo.
            check_picture.val = true
            schedule_looks()
          }
        }
        work(hand)
      },
    )
  }
  for hand in pool.hands {
    work(hand)
  }
}
