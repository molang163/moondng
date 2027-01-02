// SPDX-License-Identifier: Apache-2.0

///|
/// Add files to the film strip and open the first new one.
fn add_files(files : Js) -> Unit {
  if pool.ready.is_empty() {
    // The button on the start page says how far the engine is.
    page().mark("held", true)
    pool.when_ready(() => add_files(files))
    return
  }
  let count = files.num("length").to_int()
  if count == 1 && files.at(0).str("name").to_lower().has_suffix(".json") {
    load_recipe(files.at(0))
    return
  }
  let mut first : Frame? = None
  let mut skipped = 0
  let mut oversized = 0
  for i in 0..<count {
    let file = files.at(i)
    let name = file.str("name")
    let kind = name.to_lower()
    if !kind.has_suffix(".dng") &&
      !kind.has_suffix(".tif") &&
      !kind.has_suffix(".tiff") {
      skipped += 1
      continue
    }
    // Each decoder needs the complete file for header validation. Keep
    // the browser's input limit ahead of thumbnail and worker allocation.
    if file.num("size") > 256.0 * 1024.0 * 1024.0 {
      oversized += 1
      continue
    }
    let frame = Frame::new(name, file)
    if first is None {
      first = Some(frame)
    }
    // Recovery uses only the main worker. keep_thumb fills this cell
    // when the photographer opens the picture.
    if !low_memory {
      previews.push(frame)
    }
  }
  let messages = []
  if oversized > 0 {
    messages.push(
      say(
        "跳过了 \{oversized} 个超过浏览器版 256 MiB 上限的文件。请用命令行打开大文件。",
        "\{oversized} skipped · Use the CLI for files larger than 256 MiB.",
      ),
    )
  }
  if skipped > 0 {
    messages.push(
      say(
        "跳过了 \{skipped} 个文件。这里只处理 DNG，其他相机格式可以先用 Adobe DNG Converter 免费转换。",
        "\{skipped} skipped · Only DNG is supported. Adobe DNG Converter turns other camera formats into DNG for free.",
      ),
    )
  }
  if !messages.is_empty() {
    notice(messages.join("\n"))
  }
  if first is Some(frame) {
    cancel_sample()
    // A drop can land on a modal that still refers to the previous photo.
    for id in ["inspector", "layer", "guide", "howto", "saver", "merge"] {
      let dialog = by_id(id)
      if dialog.flag("open") {
        dialog.call("close")
      }
    }
    view.open(frame)
  }
}

///|
/// Take over a saved recipe, its crop and local adjustments included.
fn load_recipe(file : Js) -> Unit {
  let name = file.str("name")
  guard app.current is Some(frame) && view.ready else {
    notice(
      say(
        "先打开一张照片，再把配方拖进来。", "Open a photo first, then drop the recipe on it.",
      ),
    )
    return
  }
  read_text(file, text => {
    guard app.current is Some(now) && physical_equal(now, frame) else { return }
    let (edits, _) = @recipe.adjustments(@json.parse(text)) catch {
      _ => {
        notice(
          say(
            "“\{name}”不是这个版本能用的配方。",
            "“\{name}” is not a recipe for this version.",
          ),
        )
        return
      }
    }
    settle()
    frame.undo.push(frame.edits)
    frame.redo.clear()
    frame.restore(for_photo(edits))
    let placed = edits.geometry != @edit.Geometry::whole() ||
      !edits.locals.is_empty()
    notice(
      if placed {
        say(
          "已套用配方，含裁剪和局部调整，可以撤销。", "Recipe applied, with its crop and local adjustments. Undo takes it back.",
        )
      } else {
        say(
          "已套用配方，可以撤销。", "Recipe applied. Undo takes it back.",
        )
      },
      photo_only=true,
    )
  })
}

///|
let thumbnail_worker : Ref[Js?] = Ref(None)

///|
let previews : Array[Frame] = []

///|
let thumbnails : Array[Frame] = []

///|
/// A new selection takes priority over any background decode. Leave the
/// unfinished file at the front of its queue for the next idle period.
fn pause_strip() -> Unit {
  if thumbnail_worker.val is Some(worker) {
    worker.end()
    thumbnail_worker.val = None
  }
}

///|
/// Read embedded images first. Develop the remaining thumbnails one at
/// a time on a separate worker, after the selected photo is on screen.
fn fill_strip() -> Unit {
  if thumbnail_worker.val is Some(_) ||
    exporter.running ||
    app.grabbed is Some(_) ||
    (previews.is_empty() && thumbnails.is_empty()) {
    return
  }
  fn pending() -> Bool {
    for queue in [previews, thumbnails] {
      while !queue.is_empty() {
        let frame = queue[0]
        if !frame.has_thumb && frame.error is None {
          return true
        }
        ignore(queue.remove(0))
      }
    }
    false
  }
  if !pending() {
    return
  }
  let worker = spawn()
  thumbnail_worker.val = Some(worker)
  fn active() -> Bool {
    thumbnail_worker.val is Some(current) && physical_equal(worker, current)
  }
  fn next(loaded : Frame?) {
    if !pending() {
      pause_strip()
      return
    }
    let develop = previews.is_empty()
    let queue = if develop { thumbnails } else { previews }
    let frame = queue[0]
    let reuse = loaded is Some(last) && physical_equal(last, frame)
    pool.ask(
      worker,
      if develop {
        "thumbnail"
      } else {
        "peek"
      },
      { "edge": 200 },
      reply => {
        guard active() else { return }
        ignore(queue.remove(0))
        frame.show_picture(reply, (picture, turn) => {
          if !frame.has_thumb {
            frame.thumb.paint_turned(picture, turn, 128)
            frame.has_thumb = true
            for pick in merge.picks {
              if physical_equal(pick.frame, frame) {
                pick.draw()
                break
              }
            }
          }
        })
        if !develop && !reply.flag("buffer") && reply.str("error").is_empty() {
          thumbnails.push(frame)
          next(Some(frame))
        } else {
          next(None)
        }
      },
      key="file",
      value=if reuse { nothing() } else { frame.file },
    )
  }
  pool.ask(
    worker,
    "start",
    {},
    reply => {
      guard active() else { return }
      if !reply.str("error").is_empty() {
        previews.clear()
        thumbnails.clear()
      }
      next(None)
    },
    key="module",
    value=pool.engine,
  )
}

///|
/// Close the filmstrip without navigating away from the offline page.
fn close_photos() -> Unit {
  finish_control()
  processing("")
  view.session += 1
  view.ready = false
  view.late_overview = None
  view.replicas = []
  view.busy = false
  view.base_area = None
  view.detail_area = None
  view.base.resize(0, 0)
  view.detail.resize(0, 0)
  app.frames.clear()
  app.current = None
  camera.leave()
  app.copied = None
  app.grabbed = None
  first_click.val = None
  app.trying = None
  app.picking = false
  app.comparing = false
  app.tool = Look
  app.mask = -1
  previews.clear()
  thumbnails.clear()
  pause_strip()
  by_id("strip").clear()
  by_id("notice").show(false)
  by_id("original").show(false)
  page().mark("open", false)
  page().mark("many", false)
  page().mark("waiting", false)
  view.place()
  refresh()
  pool.start()
  by_id("choose").call("focus")
}

///|
/// A frame at the end of the film strip.
fn Frame::new(name : String, file : Js, sample~ : Bool = false) -> Frame {
  let number = app.frames.length() + 1
  let cell = create("button", "frame")
  let thumb = canvas(192, 128)
  cell.attr("type", "button")
  cell.attr("title", name)
  cell.add(thumb)
  let edge = create("span", "edge")
  edge.say("\{number}")
  cell.add(edge)
  let label = create("span", "file")
  label.say(name)
  cell.add(label)
  let stem = file_stem(name)
  let dated_label = if !sample &&
    !stem.is_empty() &&
    stem.iter().all(c => c.is_ascii_digit()) {
    Some(label)
  } else {
    None
  }
  let frame = {
    number,
    name,
    dated_label,
    file,
    cell,
    thumb,
    has_thumb: false,
    saved_thumb: None,
    kind: "",
    taken: 0.0,
    float_mosaic: false,
    info: None,
    error: None,
    edits: starting(),
    recipe_geometry: None,
    recipe_checked: false,
    recalled: false,
    sampling: None,
    undo: [],
    redo: [],
  }
  frame.recall()
  cell.on("click", _ => {
    if app.current is Some(now) && physical_equal(now, frame) && view.ready {
      return
    }
    view.open(frame)
  })
  app.frames.push(frame)
  page().mark("many", app.frames.length() > 1)
  by_id("strip").add(cell)
  frame
}

///|
// Android's photo picker can replace the camera's name with a numeric ID.
// Keep the original suffix, and the photographer's local time without any
// timezone conversion. Gallery samples keep their public reference number.
fn Frame::use_date(self : Frame, date : String) -> Unit {
  guard self.dated_label is Some(label) && date.length() == 19 else { return }
  for i, c in date {
    let ok = match i {
      4 | 7 | 13 | 16 => c == ':'
      10 => c == ' '
      _ => c.is_ascii_digit()
    }
    if !ok {
      return
    }
  }
  let stamp = date.replace_all(old=":", new="").replace_all(old=" ", new="_")
  let suffix = self.name[file_stem(self.name).length():]
  self.name = "\{stamp}\{suffix}"
  label.say("\{date[5:7]}-\{date[8:16]}")
  label.mark("dated", true)
  self.cell.attr("title", self.name)
}

///|
fn thumb_width(area : Area) -> Int32 {
  (128.0 * area.width / area.height).clamp(min=64.0, max=256.0).round().to_int()
}

///|
/// Keep a small copy of the finished picture in the film strip.
fn keep_thumb() -> Unit {
  guard app.current is Some(frame) && view.base_area is Some(area) else {
    return
  }
  // Skip pictures that show more or less than the finished photograph.
  if app.tool != Look || app.comparing || app.clipping || app.trying is Some(_) {
    return
  }
  let width = thumb_width(area)
  frame.thumb.resize(width, 128)
  frame.thumb.paint(view.base, 0.0, 0.0, width.to_double(), 128.0, true)
  frame.has_thumb = true
  // A developed thumbnail, unlike a file preview, may include edits.
  // Never read back a canvas on the slider's draft path.
  if !view.draft {
    frame.saved_thumb = Some(frame.thumb.save_swatch())
  }
}

///|
fn recover_strip() -> Unit {
  let mut queued = false
  for frame in app.frames {
    if frame.has_thumb && frame.thumb.lost_picture() {
      if frame.saved_thumb is Some(restore) {
        restore()
      } else if !low_memory {
        frame.has_thumb = false
        previews.push(frame)
        queued = true
      }
    }
  }
  for pick in merge.picks {
    if pick.painted && pick.picture.lost_picture() {
      pick.painted = false
      pick.draw()
    }
  }
  if queued {
    fill_strip()
  }
}

///|
/// Remember the adjustments of this photograph for others.
fn copy_edits() -> Unit {
  if app.current is Some(frame) {
    app.copied = Some(frame.edits)
    notice(
      say(
        "已复制调整。打开另一张照片后粘贴，裁剪和局部调整不会带过去。",
        "Adjustments copied. Paste them into another photo. The crop and local adjustments stay here.",
      ),
    )
    refresh()
  }
}

///|
fn paste_edits() -> Unit {
  guard app.copied is Some(from) else { return }
  let now = edits()
  change(for_photo({ ..from, geometry: now.geometry, locals: now.locals, }))
}

///|
/// Open the photograph before or after the current one.
fn step_frame(step : Int32) -> Unit {
  guard app.current is Some(frame) else { return }
  let index = frame.number - 1 + step
  if app.frames.get(index) is Some(next) {
    view.open(next)
  }
}

///|
let downloading : Ref[(Js, Js)?] = Ref(None)

///|
fn cancel_sample() -> Unit {
  if downloading.val is Some((card, request)) {
    request.call("abort")
    card.mark("loading", false)
    downloading.val = None
  }
}

///|
fn start_library() -> Unit {
  let input = by_id("file")
  let choose = () => input.call("click")
  hint("home", "关闭照片，返回首页", "Close photos and return home")
  by_id("home").on("click", _ => close_photos())
  by_id("choose").on("click", _ => choose())
  label("retry", "选择其他照片", "Choose another photo")
  by_id("retry").on("click", _ => choose())
  by_id("open").on("click", _ => choose())
  by_id("more").on("click", _ => choose())
  input.on("change", e => {
    add_files(files_of(e))
    input.set_str("value", "")
  })
  hint("copy", "复制调整 (Ctrl+C)", "Copy adjustments (Ctrl+C)")
  hint("paste", "粘贴调整 (Ctrl+V)", "Paste adjustments (Ctrl+V)")
  by_id("copy").on("click", _ => copy_edits())
  by_id("paste").on("click", _ => paste_edits())
  let body = page()
  let depth = Ref(0)
  body.on("dragenter", e => {
    stop(e)
    depth.val += 1
    body.mark("dropping", true)
  })
  body.on("dragover", stop)
  body.on("dragleave", e => {
    stop(e)
    depth.val -= 1
    if depth.val <= 0 {
      depth.val = 0
      body.mark("dropping", false)
    }
  })
  body.on("drop", e => {
    stop(e)
    depth.val = 0
    body.mark("dropping", false)
    if !exporter.running {
      add_files(files_of(e))
    }
  })
  let cards = by_id("samples").get("children")
  let count = cards.num("length").to_int()
  for i in 0..<count {
    let card = cards.at(i)
    let id = card.get("dataset").str("sample")
    let name = "\{id}.dng"
    let percent = Ref(0)
    let waiting = Ref(false)
    let inspect = Ref(false)
    fn caption() {
      let done = if percent.val == 0 { "" } else { " \{percent.val}%" }
      card.attr(
        "data-cancel",
        if waiting.val {
          say("重新连接\{done} · 取消", "Reconnecting\{done} · Cancel")
        } else if percent.val == 0 {
          say("下载中 · 取消", "Cancel download")
        } else {
          say("下载中\{done} · 取消", "\{percent.val}% · Cancel")
        },
      )
    }

    app.sync.push(caption)
    fn start() {
      let loading = card.matches(".loading")
      cancel_sample()
      if loading {
        return
      }
      percent.val = 0
      waiting.val = false
      caption()
      card.mark("loading", true)
      let session = view.session
      let request = sample_file(
        id,
        name,
        (share, stuck) => {
          let now = (share * 100.0).to_int()
          if now != percent.val || stuck != waiting.val {
            percent.val = now
            waiting.val = stuck
            caption()
          }
        },
        file => {
          downloading.val = None
          card.mark("loading", false)
          pool.when_ready(() => {
            guard view.session == session else { return }
            let act : PendingExport? = if inspect.val {
              Some({
                selected: true,
                run: () => {
                  inspect_next.val = true
                  use_tool(Details)
                },
              })
            } else {
              None
            }
            view.open(Frame::new(name, file, sample=true), act?)
          })
        },
        () => {
          downloading.val = None
          card.mark("loading", false)
          if view.session != session {
            return
          }
          let done = percent.val
          notice(
            if done == 0 {
              say(
                "样片下载失败。请联网重试，或打开设备里的照片。",
                "Could not download this sample. Reconnect or open a local photo.",
              )
            } else {
              say(
                "样片下到 \{done}% 断了。再点一次接着下，或打开设备里的照片。",
                "The download stopped at \{done}%. Select the sample again to continue, or open a local photo.",
              )
            },
          )
        },
      )
      downloading.val = Some((card, request))
    }

    card.on("click", _ => {
      inspect.val = false
      start()
    })
    // This small one also shows what a sensor records, step by step.
    if id == "7280" {
      by_id("sensor").on("click", _ => {
        inspect.val = true
        if !card.matches(".loading") {
          card.reveal()
          start()
        }
      })
    }
  }
  watch_samples(by_id("samples"))
  app.sync.push(() => {
    by_id("paste").set_flag("disabled", app.copied is None)
    for frame in app.frames {
      let on = app.current is Some(now) && physical_equal(now, frame)
      frame.cell.mark("on", on)
      frame.cell.mark("failed", frame.error is Some(_))
      frame.cell.mark("edited", frame.edits != starting())
    }
  })
  view.drawn.push(() => {
    if app.grabbed is None {
      keep_thumb()
      fill_strip()
    }
  })
}
