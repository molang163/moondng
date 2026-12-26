// SPDX-License-Identifier: Apache-2.0

///|
let notice_timer : Ref[Int32] = Ref(0)

///|
/// Show a short message above the picture.
fn notice(text : String) -> Unit {
  let box = by_id("notice")
  box.say(text)
  box.show(true)
  cancel(notice_timer.val)
  notice_timer.val = after(7000.0, () => box.show(false))
}

///|
/// Text of a fixed element in both languages.
fn label(id : String, zh : String, en : String) -> Unit {
  let e = by_id(id)
  let sync = () => e.say(say(zh, en))
  app.sync.push(sync)
  sync()
}

///|
/// Tooltip and spoken name of a button that shows only a symbol.
fn hint(id : String, zh : String, en : String) -> Unit {
  let e = by_id(id)
  let sync = () => {
    e.attr("title", say(zh, en))
    e.attr("aria-label", say(zh, en))
  }
  app.sync.push(sync)
  sync()
}

///|
fn start_bar() -> Unit {
  label("choose", "选择照片", "Choose photos")
  label("lead", "把 DNG 拖进来", "Drop a DNG here")
  label(
    "promise", "照片只在这台电脑上处理，不会上传。断网也能用。",
    "Photos stay on this computer and are never uploaded. Works offline.",
  )
  label("try", "没有 DNG？试试样片", "No DNG at hand? Try a sample")
  hint("open", "打开照片 (O)", "Open photos (O)")
  hint("more", "添加照片", "Add photos")
  hint("undo", "撤销 (Ctrl+Z)", "Undo (Ctrl+Z)")
  hint("redo", "重做 (Ctrl+Shift+Z)", "Redo (Ctrl+Shift+Z)")
  hint("compare", "按住看原片 (\\)", "Hold to see the original (\\)")
  hint("language", "Switch to English", "切换到中文")
  by_id("undo").on("click", _ => undo())
  by_id("redo").on("click", _ => redo())
  by_id("language").on("click", _ => {
    app.chinese = !app.chinese
    store("moondng-language", if app.chinese { "zh" } else { "en" })
    refresh()
  })
  let compare = by_id("compare")
  let show = (on : Bool) => {
    if app.comparing != on {
      app.comparing = on
      compare.mark("on", on)
      view.redraw()
    }
  }
  compare.on("pointerdown", e => {
    stop(e)
    compare.capture(e)
    show(true)
  })
  compare.on("pointerup", _ => show(false))
  compare.on("pointercancel", _ => show(false))
  by_id("fit").on("click", _ => view.show_all())
  by_id("full").on("click", _ => view.zoom_to(1.0, view.center_x, view.center_y))
  app.sync.push(() => {
    page().attr("lang", if app.chinese { "zh-CN" } else { "en" })
    by_id("language").say(if app.chinese { "EN" } else { "中" })
    by_id("fit").say(say("适应", "Fit"))
    let (undos, redos) = match app.current {
      Some(frame) => (!frame.undo.is_empty(), !frame.redo.is_empty())
      None => (false, false)
    }
    by_id("undo").set_flag("disabled", !undos)
    by_id("redo").set_flag("disabled", !redos)
    page().mark("picking", app.picking)
    match app.current {
      Some({ info: Some(info), .. } as frame) => {
        by_id("name").say(frame.name)
        let (w, h) = frame.edits.geometry.output_size(info.width, info.height)
        by_id("about").say(
          [info.camera, info.shot, "\{w} × \{h}"]
          .filter(v => !v.is_empty())
          .join("  ·  "),
        )
      }
      Some(frame) => {
        by_id("name").say(frame.name)
        by_id("about").say(say("正在解码…", "Decoding…"))
      }
      None => ()
    }
  })
  view.placed.push(() => {
    by_id("fit").mark("on", view.fit)
    by_id("full").mark("on", !view.fit && view.zoom == 1.0)
    by_id("zoom").say("\{to_fixed(view.zoom * 100.0, 0)}%")
  })
}

///|
fn start_panel() -> Unit {
  let panel = by_id("adjust")
  panel.add(preset_shelf())
  for part in adjust_panel() {
    panel.add(part)
  }
  let crop = by_id("crop")
  for part in crop_panel() {
    crop.add(part)
  }
  let masks = by_id("masks")
  for part in mask_panel() {
    masks.add(part)
  }
  let tools = [Look, Crop, Mask]
  let tabs = choice(
    [("调整", "Adjust"), ("裁剪", "Crop"), ("局部", "Local")],
    () => tools.search(app.tool).unwrap_or(0),
    i => use_tool(tools[i]),
  )
  by_id("tabs").add(tabs)
  app.sync.push(() => {
    panel.show(app.tool == Look)
    crop.show(app.tool == Crop)
    masks.show(app.tool == Mask)
    by_id("overlay").show(app.tool != Look)
  })
  let chart = by_id("histogram")
  hint(
    "clipping", "标出过曝（红）和死黑（蓝）的地方 (J)", "Mark clipped highlights (red) and shadows (blue) (J)",
  )
  by_id("clipping").on("click", _ => mark_clipping())
  app.sync.push(() => by_id("clipping").mark("on", app.clipping))
  let dark = by_id("clip-dark")
  let bright = by_id("clip-bright")
  view.drawn.push(() => {
    draw_histogram(chart)
    dark.mark("on", clipped(false) > 0.002)
    bright.mark("on", clipped(true) > 0.002)
  })
}

///|
fn mark_clipping() -> Unit {
  app.clipping = !app.clipping
  refresh()
  view.redraw()
}

///|
fn start_keys() -> Unit {
  window().on("keydown", e => {
    if e.get("target").matches("input,select,textarea") {
      return
    }
    let key = e.str("key").to_lower()
    let command = e.flag("ctrlKey") || e.flag("metaKey")
    match (command, key) {
      (true, "z") => {
        stop(e)
        if e.flag("shiftKey") {
          redo()
        } else {
          undo()
        }
      }
      (true, "y") => {
        stop(e)
        redo()
      }
      (true, "c") => copy_edits()
      (true, "v") => paste_edits()
      (true, "e") => {
        stop(e)
        open_export()
      }
      (true, "o") | (false, "o") => {
        stop(e)
        by_id("file").call("click")
      }
      (false, "\\") =>
        if !app.comparing {
          app.comparing = true
          by_id("compare").mark("on", true)
          view.redraw()
        }
      (false, "0") => view.show_all()
      (false, "1") => view.zoom_to(1.0, view.center_x, view.center_y)
      (false, "pageup") => {
        stop(e)
        step_frame(-1)
      }
      (false, "pagedown") => {
        stop(e)
        step_frame(1)
      }
      (false, "c") => use_tool(if app.tool == Crop { Look } else { Crop })
      (false, "m") => use_tool(if app.tool == Mask { Look } else { Mask })
      (false, "j") => mark_clipping()
      (false, "[") => {
        mask_view.radius = (mask_view.radius / 1.15).max(0.004)
        refresh()
      }
      (false, "]") => {
        mask_view.radius = (mask_view.radius * 1.15).min(0.3)
        refresh()
      }
      (false, "delete") | (false, "backspace") =>
        if app.tool == Mask {
          remove_local(app.mask)
        }
      (false, "enter") => use_tool(Look)
      (false, "escape") =>
        if app.picking || mask_view.adding != Nothing {
          app.picking = false
          mask_view.adding = Nothing
          refresh()
        } else {
          use_tool(Look)
        }
      _ => ()
    }
  })
  window().on("keyup", e => {
    if e.str("key") == "\\" && app.comparing {
      app.comparing = false
      by_id("compare").mark("on", false)
      view.redraw()
    }
  })
}

///|
fn main {
  app.chinese = match stored("moondng-language") {
    "zh" => true
    "en" => false
    _ => prefers_chinese()
  }
  start_bar()
  start_panel()
  start_export()
  start_library()
  start_gestures()
  start_keys()
  on_resize(view.box, () => {
    if view.ready {
      view.arrange()
      view.redraw()
    }
  })
  refresh()
  pool.start(() => page().mark("started", true))
}
