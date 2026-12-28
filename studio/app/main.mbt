// SPDX-License-Identifier: Apache-2.0

///|
let notice_timer : Ref[Int32] = Ref(0)

///|
let low_memory : Bool = interrupted()

///|
/// Give a useful next step for common failures. Keep the decoder's
/// explanation when a specific feature or tile failed.
fn engine_message(reason : String, burst~ : Bool = false) -> String {
  let lower = reason.to_lower()
  if lower.contains("out of memory") ||
    lower.contains("memory limit") ||
    lower.contains("allocation failed") ||
    lower.contains("array buffer allocation") {
    if burst {
      return say(
        "这些照片太大，内存放不下。请少选几张再试。", "These photos need more memory. Select fewer photos and try again.",
      )
    }
    say(
      "解码这张照片需要更多内存。请关闭其他标签页后重试，或使用原生命令行工具。",
      "Not enough memory to decode this photo. Close other tabs and try again, or use the native command line.",
    )
  } else if burst && lower.contains("unreachable") {
    // A failed Wasm allocation may only surface as a trap.
    say(
      "合成中断，可能是内存不够。请少选几张再试。", "Merging stopped. There may not be enough memory. Select fewer photos and try again.",
    )
  } else if reason.contains("burst requires matching camera") {
    say(
      "请选同一台相机拍摄、尺寸和方向相同的照片。", "Choose photos from the same camera with the same size and orientation.",
    )
  } else if burst &&
    (reason.contains("Bayer") || reason.contains("OpcodeList1")) {
    say(
      "暂不支持合成这类原片。请选择普通拜耳排列的 8 至 16 位 DNG。",
      "Merging requires 8- to 16-bit DNG photos with a supported Bayer sensor pattern.",
    )
  } else if reason.contains("bracket needs consistent exposure metadata") {
    say(
      "这些照片的曝光信息不完整，无法合成。请换一组连拍。",
      "Exposure details are missing. Choose a different burst.",
    )
  } else if reason.contains("no usable signal from a longer exposure") {
    say(
      "较亮的照片没有可用细节，无法合成。请换一组连拍。",
      "The brighter shots have no usable detail. Choose a different burst.",
    )
  } else if reason.contains("truncated TIFF header") {
    say(
      "文件不完整，无法读取 TIFF 头。", "The file is incomplete. Its TIFF header is cut short.",
    )
  } else if reason.contains("TIFF byte order") || reason.contains("TIFF magic") {
    say(
      "无法识别文件格式，请选择 DNG 原片。", "Unrecognized file format. Choose a DNG photo.",
    )
  } else if reason.contains("temperature") || reason.contains("tint") {
    say(
      "这组色温和色偏超出了相机的可用范围。请调低偏移或重置。",
      "This white balance is outside the camera's range. Reduce the adjustment or reset it.",
    )
  } else if app.chinese &&
    (reason.contains("outside file") || reason.contains("truncated")) {
    "文件不完整或数据位置有误。\n" + reason
  } else if app.chinese && reason.has_prefix("unsupported DNG") {
    "暂不支持这份 DNG。\n" + reason
  } else if app.chinese && reason.has_prefix("invalid DNG") {
    "这份 DNG 的数据有误。\n" + reason
  } else {
    reason
  }
}

///|
/// Show a short message above the picture.
fn notice(text : String, file? : Js) -> Unit {
  let box = by_id("notice")
  box.clear()
  box.add(item("span", text))
  // A full-size export can outlast activation from the Export tap. Sharing
  // the finished File from a new tap avoids encoding or downloading twice.
  let share = if file is Some(f) && touch_screen() && can_share(f) {
    let action = item("button", say("分享", "Share"))
    action.on("click", _ => {
      share_file(f, () => {
        notice(
          say(
            "无法分享，请从浏览器的下载记录打开照片。", "Can't share this file. Open it in your browser's downloads.",
          ),
        )
      })
    })
    box.add(action)
    true
  } else {
    false
  }
  box.show(true)
  cancel(notice_timer.val)
  notice_timer.val = after(if share { 15000.0 } else { 7000.0 }, () => {
    box.show(false)
    box.clear()
  })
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
/// Most people have never saved a RAW file, and need one to begin.
fn start_howto() -> Unit {
  label("ask", "手机怎么拍 RAW？", "How do I shoot RAW?")
  label("howto-title", "怎么拍 RAW", "How to shoot RAW")
  label("howto-close", "知道了", "Done")
  let body = by_id("howto-body")
  for
    entry in [
      (
        "安卓手机", "Android", "相机切到「专业」模式，打开 RAW。有的手机要在专业模式的设置里找。",
        "Switch the camera to Pro mode and turn on RAW. Some phones keep it in the settings of that mode.",
      ),
      (
        "iPhone Pro", "iPhone Pro", "在「设置 → 相机 → 格式」里打开 Apple ProRAW，拍照时点亮 RAW。",
        "Turn on Apple ProRAW in Settings → Camera → Formats, then tap RAW when taking the photo.",
      ),
      (
        "相机", "Camera", "把画质设成 DNG。其他 RAW 格式可以先用免费的 Adobe DNG Converter 转换。",
        "Set the image format to DNG. Adobe DNG Converter turns other RAW formats into DNG for free.",
      ),
    ] {
    body.add(caption_of("dt", entry.0, entry.1))
    body.add(caption_of("dd", entry.2, entry.3))
  }
  by_id("ask").on("click", _ => by_id("howto").open_dialog())
}

///|
fn start_bar() -> Unit {
  start_hero()
  start_howto()
  label("choose-label", "选择照片", "Choose photos")
  if touch_screen() {
    label("lead", "打开 DNG 照片", "Open a DNG photo")
  } else {
    label("lead", "把 DNG 拖到这里", "Drop a DNG here")
  }
  label(
    "promise", "离线显影，照片始终留在你的设备上。", "Develop offline. Your photos stay on this device.",
  )
  if by_id("samples").get("children").num("length") > 1.0 {
    label(
      "try", "没有 DNG？点一张试试", "No DNG at hand? Try one of these",
    )
  } else {
    label("try", "没有 DNG？试试这张", "No DNG at hand? Try this one")
  }
  label("made", "用 MoonBit 编写", "Built with MoonBit")
  label("source", "源码", "Source")
  label("original", "原片", "Original")
  hint("open", "打开照片 (O)", "Open photos (O)")
  hint("more", "添加照片", "Add photos")
  hint("undo", "撤销 (Ctrl+Z)", "Undo (Ctrl+Z)")
  hint("redo", "重做 (Ctrl+Shift+Z)", "Redo (Ctrl+Shift+Z)")
  hint("compare", "按住看原片 (\\)", "Hold to see the original (\\)")
  hint("language", "Switch to English", "切换到中文")
  hint("reset", "全部还原，可撤销", "Reset all edits (undoable)")
  hint("fit", "适合窗口 (0)", "Fit to window (0)")
  hint("full", "实际像素 (1)", "Actual pixels (1)")
  by_id("reset").on("click", _ => reset_all())
  by_id("undo").on("click", _ => undo())
  by_id("redo").on("click", _ => redo())
  by_id("language").on("click", _ => {
    app.chinese = !app.chinese
    store("moondng-language", if app.chinese { "zh" } else { "en" })
    refresh()
  })
  let compare = by_id("compare")
  compare.on("pointerdown", e => {
    stop(e)
    compare.capture(e)
    compare_original(true)
  })
  compare.on("pointerup", _ => compare_original(false))
  compare.on("lostpointercapture", _ => compare_original(false))
  compare.on("keydown", e => {
    if e.str("key") == " " || e.str("key") == "Enter" {
      stop(e)
      compare_original(true)
    }
  })
  compare.on("keyup", e => {
    if e.str("key") == " " || e.str("key") == "Enter" {
      compare_original(false)
    }
  })
  compare.on("blur", _ => compare_original(false))
  window().on("blur", _ => compare_original(false))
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
    by_id("undo").set_flag("disabled", !view.ready || !undos)
    by_id("redo").set_flag("disabled", !view.ready || !redos)
    by_id("reset").set_flag("disabled", !view.ready || edits() == starting())
    by_id("compare").set_flag("disabled", !view.ready)
    by_id("export").set_flag("disabled", !view.ready)
    by_id("tools").set_flag("inert", !view.ready)
    page().mark("picking", app.picking)
    let failure = by_id("load-error")
    failure.show(false)
    match app.current {
      Some(frame) if !frame.error.is_empty() => {
        by_id("name").say(frame.name)
        by_id("about").say(say("无法打开", "Could not open photo"))
        by_id("load-message").say(
          frame.name + "\n" + engine_message(frame.error),
        )
        failure.show(true)
      }
      Some({ info: Some(info), .. } as frame) => {
        by_id("name").say(frame.name)
        let (w, h) = frame.edits.geometry.output_size(info.width, info.height)
        by_id("about").say(
          [info.camera, info.shot, "\{w} × \{h}"]
          .filter(v => !v.is_empty())
          .join(" · "),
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
/// Say how far a slow photograph has come, on top of whatever is shown.
fn show_progress(share : Double) -> Unit {
  let text = if share >= 1.0 {
    say("正在显影…", "Developing…")
  } else if share > 0.0 {
    say("正在解码 ", "Decoding ") + "\{(share * 100.0).to_int()}%"
  } else {
    say("正在读取照片…", "Reading the photo…")
  }
  by_id("busy").say(text)
}

///|
fn compare_original(on : Bool) -> Unit {
  if app.comparing != on && (!on || view.ready) {
    app.comparing = on
    by_id("compare").mark("on", on)
    by_id("original").show(on)
    view.redraw()
  }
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
  start_details()
  let tabs = create("div", "choice")
  for
    entry in [
      (
        Look,
        "调整",
        "Adjust",
        "M4 7h8M18 7h2M4 17h2M12 17h8M15 4.5a2.5 2.5 0 1 0 0 5 2.5 2.5 0 0 0 0-5M9 14.5a2.5 2.5 0 1 0 0 5 2.5 2.5 0 0 0 0-5",
      ),
      (Crop, "裁剪", "Crop", "M7 2.5V17h14.5M2.5 7H17v14.5"),
      (
        Mask,
        "局部",
        "Local",
        "m20 4-9.5 9.5M10 13a3.6 3.6 0 0 0-4 3.5c0 2-1.5 2.5-3 2.5 1.2 1.5 3 2 4.7 2A4.2 4.2 0 0 0 12 17c0-2-.8-3.3-2-4Z",
      ),
      (
        Details,
        "信息",
        "Info",
        "M12 3.5a8.5 8.5 0 1 0 0 17 8.5 8.5 0 0 0 0-17M12 11v5.5M12 7.6v.1",
      ),
    ] {
    let (tool, zh, en, paths) = entry
    let b = symbol(paths, zh, en, "", () => use_tool(tool))
    app.sync.push(() => {
      b.mark("on", app.tool == tool)
      b.attr("aria-pressed", (app.tool == tool).to_string())
    })
    tabs.add(b)
  }
  by_id("tabs").add(tabs)
  app.sync.push(() => {
    panel.show(app.tool == Look)
    crop.show(app.tool == Crop)
    masks.show(app.tool == Mask)
    by_id("overlay").show(app.tool is (Crop | Mask))
  })
  let chart = by_id("histogram")
  hint(
    "clipping", "标出过曝（红）和死黑（蓝）的地方 (J)", "Mark clipped highlights (red) and shadows (blue) (J)",
  )
  by_id("clipping").on("click", _ => mark_clipping())
  app.sync.push(() => by_id("clipping").mark("on", app.clipping))
  let dark = by_id("clip-dark")
  let bright = by_id("clip-bright")
  view.drawn.push(
    calmly(() => {
      draw_histogram(chart)
      dark.mark("on", clipped(false) > 0.002)
      bright.mark("on", clipped(true) > 0.002)
    }),
  )
}

///|
/// Charts follow a moving control ten times a second, which saves time for
/// the photograph. The last state is always drawn.
fn calmly(act : () -> Unit) -> () -> Unit {
  let drawn = Ref(0.0)
  let timer = Ref(0)
  let draw = () => {
    drawn.val = now()
    act()
  }
  () => {
    cancel(timer.val)
    let wait = drawn.val + 100.0 - now()
    if app.grabbed is None || wait <= 0.0 {
      draw()
    } else {
      timer.val = after(wait, draw)
    }
  }
}

///|
/// Gestures leave no trace on the screen, so mention them once.
fn mention_gestures() -> Unit {
  if touch_screen() && stored("moondng-gestures").is_empty() {
    store("moondng-gestures", "1")
    notice(
      say(
        "按住照片看原片，双指缩放", "Hold to see the original, pinch to zoom",
      ),
    )
  }
}

///|
fn mark_clipping() -> Unit {
  app.clipping = !app.clipping
  refresh()
  view.redraw()
}

///|
fn start_keys() -> Unit {
  hint("shortcuts", "使用帮助 (?)", "Help (?)")
  label("guide-title", "使用帮助", "Help")
  label("process-title", "显影过程", "Development steps")
  label(
    "licenses-title", "许可与样片来源", "Licenses and sample credits",
  )
  label("guide-close", "知道了", "Done")
  let hand = if touch_screen() {
    [
      ("按住照片", "Hold the photo", "看原片", "See the original"),
      ("双指", "Two fingers", "缩放和移动", "Zoom and move"),
      (
        "双击照片", "Double-tap the photo", "实际像素 / 适合屏幕", "Actual pixels / Fit",
      ),
      ("双击滑杆", "Double-tap a slider", "还原这一项", "Reset it"),
      ("点数字", "Tap a number", "直接输入", "Type a value"),
    ]
  } else {
    [
      ("滚轮", "Scroll", "缩放", "Zoom"),
      ("拖动照片", "Drag the photo", "平移", "Move around"),
      (
        "双击照片", "Double-click the photo", "实际像素 / 适合窗口",
        "Actual pixels / Fit",
      ),
      ("双击滑杆", "Double-click a slider", "还原这一项", "Reset it"),
      ("点数字", "Click a number", "直接输入", "Type a value"),
    ]
  }
  let moves = by_id("moves")
  for entry in hand {
    moves.add(caption_of("dt", entry.2, entry.3))
    moves.add(caption_of("dd", entry.0, entry.1))
  }
  let steps = by_id("process-guide")
  for
    entry in [
      ("1 – 4", "切换步骤", "Choose a step"),
      ("C", "分屏对比", "Split view"),
      ("Z", "实际像素 / 适合窗口", "Actual pixels / Fit"),
      ("R", "还原", "Reset"),
    ] {
    steps.add(caption_of("dt", entry.1, entry.2))
    steps.add(caption_of("dd", entry.0, entry.0))
  }
  let keys = by_id("keys")
  for
    entry in [
      ("O", "打开照片", "Open photos"),
      ("0 / 1", "适合窗口 / 实际像素", "Fit / Actual pixels"),
      ("\\", "按住看原片", "Hold for original"),
      ("J", "标出过曝和死黑", "Show clipping"),
      ("W", "吸管取灰", "Pick gray"),
      (
        "C / M / I", "裁剪 / 局部调整 / 照片信息", "Crop / Local adjustments / Photo info",
      ),
      ("[ / ]", "缩小 / 放大画笔", "Smaller / Larger brush"),
      ("Alt", "按住切换擦除", "Hold to toggle eraser"),
      ("Del", "删除所选局部调整", "Delete adjustment"),
      ("Enter / Esc", "完成 / 退出工具", "Finish / Leave tool"),
      ("PgUp / PgDn", "上一张 / 下一张", "Previous / Next photo"),
      ("Ctrl Z / Ctrl ⇧ Z", "撤销 / 重做", "Undo / Redo"),
      ("Ctrl C / Ctrl V", "复制 / 粘贴调整", "Copy / Paste edits"),
      ("Ctrl E", "导出", "Export"),
    ] {
    keys.add(caption_of("dt", entry.1, entry.2))
    keys.add(caption_of("dd", entry.0, entry.0))
  }
  let help = () => by_id("guide").open_dialog()
  by_id("shortcuts").on("click", _ => help())
  window().on("keydown", e => {
    if page().matches(":has(dialog[open])") ||
      e.get("target").matches("input,select,textarea") {
      return
    }
    let key = e.str("key").to_lower()
    let command = e.flag("ctrlKey") || e.flag("metaKey")
    if key == "?" {
      help()
      return
    }
    if key == "o" {
      stop(e)
      by_id("file").call("click")
      return
    }
    if !view.ready || (key == "enter" && e.get("target").matches("button")) {
      return
    }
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
      (false, "\\") => compare_original(true)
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
      (false, "i") => use_tool(if app.tool == Details { Look } else { Details })
      (false, "j") => mark_clipping()
      (false, "w") if !e.flag("repeat") && white_available() => {
        use_tool(Look)
        app.picking = !app.picking
        refresh()
      }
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
        } else if !crop_frame.cancel() {
          use_tool(Look)
        }
      _ => ()
    }
  })
  window().on("keyup", e => if e.str("key") == "\\" { compare_original(false) })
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
  start_merge()
  start_library()
  start_gestures()
  start_keys()
  on_resize(view.box, () => {
    if view.ready {
      view.reduction = 0
      view.arrange()
      view.redraw()
    }
  })
  refresh()
  if low_memory {
    notice(
      say(
        "上次处理照片时页面中断了，这次改用省内存的方式，会慢一些。请重新选择照片。",
        "The page stopped while working on a photo. This time it uses less memory and takes a little longer. Please choose the photo again.",
      ),
    )
  }
  pool.start()
}
