// SPDX-License-Identifier: Apache-2.0

///|
/// Add files to the film strip and open the first new one.
fn add_files(files : Js) -> Unit {
  if !pool.available {
    pool.when_ready(() => add_files(files))
    return
  }
  let count = files.num("length").to_int()
  let mut first : Frame? = None
  let added = []
  let mut skipped = 0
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
    let frame = Frame::new(name, file)
    if first is None {
      first = Some(frame)
    } else {
      added.push(frame)
    }
  }
  if skipped > 0 {
    notice(
      say(
        "跳过了 \{skipped} 个文件。这里只处理 DNG，其他相机格式可以先用 Adobe DNG Converter 免费转换。",
        "Skipped \{skipped} files. Only DNG is supported. Adobe DNG Converter turns other camera formats into DNG for free.",
      ),
    )
  }
  if first is Some(frame) {
    view.open(frame)
  }
  fill_strip(added)
}

///|
let thumbnail_worker : Ref[Js?] = Ref(None)

///|
let thumbnails : Array[Frame] = []

///|
/// One helper reads embedded previews, even when more files are dropped
/// before it finishes. Keep just the active file in its queue.
fn fill_strip(frames : Array[Frame]) -> Unit {
  thumbnails.append(frames)
  if thumbnails.is_empty() || thumbnail_worker.val is Some(_) {
    return
  }
  let worker = spawn()
  thumbnail_worker.val = Some(worker)
  fn next() {
    if thumbnails.is_empty() {
      worker.end()
      thumbnail_worker.val = None
      return
    }
    let frame = thumbnails.remove(0)
    pool.ask(
      worker,
      "peek",
      { "edge": 200 },
      reply => {
        show_picture(reply, (picture, turn) => {
          if frame.info is None {
            frame.thumb.paint_turned(picture, turn, 128)
          }
        })
        next()
      },
      key="file",
      value=frame.file,
    )
  }
  pool.ask(
    worker,
    "start",
    {},
    reply => {
      if !reply.str("error").is_empty() {
        thumbnails.clear()
      }
      next()
    },
    key="module",
    value=pool.engine,
  )
}

///|
/// Close the filmstrip without navigating away from the offline page.
fn close_photos() -> Unit {
  view.session += 1
  view.ready = false
  view.busy = false
  view.base_area = None
  view.detail_area = None
  view.base.resize(0, 0)
  view.detail.resize(0, 0)
  app.frames.clear()
  app.current = None
  app.copied = None
  app.grabbed = None
  app.trying = None
  app.picking = false
  app.comparing = false
  app.tool = Look
  app.mask = -1
  thumbnails.clear()
  if thumbnail_worker.val is Some(worker) {
    worker.end()
    thumbnail_worker.val = None
  }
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
fn Frame::new(name : String, file : Js) -> Frame {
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
  let frame = {
    number,
    name,
    file,
    cell,
    thumb,
    info: None,
    edits: starting(),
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
/// Keep a small copy of the finished picture in the film strip.
fn keep_thumb() -> Unit {
  guard app.current is Some(frame) && view.base_area is Some(area) else {
    return
  }
  // Skip pictures that show more or less than the finished photograph.
  if app.tool != Look || app.comparing || app.clipping || app.trying is Some(_) {
    return
  }
  let height = 128.0
  let width = (height * area.width / area.height).clamp(min=64.0, max=256.0)
  frame.thumb.resize(width.round().to_int(), 128)
  frame.thumb.paint(view.base, 0.0, 0.0, width, height, true)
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
    next.cell.call("scrollIntoView")
  }
}

///|
fn start_library() -> Unit {
  let input = by_id("file")
  let choose = () => input.call("click")
  hint("home", "关闭照片，返回首页", "Close photos and return home")
  by_id("home").on("click", _ => close_photos())
  by_id("choose").on("click", _ => choose())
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
  by_id("try-samples").show(count > 0)
  for i in 0..<count {
    let card = cards.at(i)
    let id = card.get("dataset").str("sample")
    let name = "\{id}.dng"
    card.on("click", _ => {
      page().mark("waiting", true)
      let session = view.session
      sample_file(
        id,
        name,
        file => {
          pool.when_ready(() => {
            if view.session == session {
              view.open(Frame::new(name, file))
            }
          })
        },
        () => {
          if view.session != session {
            return
          }
          page().mark("waiting", false)
          notice(
            say("样片没有加载成功", "The sample could not be loaded"),
          )
        },
      )
    })
  }
  app.sync.push(() => {
    by_id("paste").set_flag("disabled", app.copied is None)
    for frame in app.frames {
      let on = app.current is Some(now) && physical_equal(now, frame)
      frame.cell.mark("on", on)
      frame.cell.mark("edited", frame.edits != starting())
    }
  })
  view.drawn.push(() => if app.grabbed is None { keep_thumb() })
}
