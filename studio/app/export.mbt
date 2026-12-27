// SPDX-License-Identifier: Apache-2.0

///|
/// Settings survive closing the dialog, including the last export size.
priv struct Export {
  mut edge : Int32
  mut quality : Double
  mut format : Int32
  mut bits : Int32
  mut scope : Int32
  mut running : Bool
  mut cancel : (() -> Unit)?
}

///|
/// While a batch runs, only the original selection needs its preview.
priv struct PendingExport {
  selected : Bool
  run : () -> Unit
}

///|
let exporter : Export = {
  edge: 0,
  quality: 92.0,
  format: 0,
  bits: 8,
  scope: 0,
  running: false,
  cancel: None,
}

///|
fn export_frames(current : Frame) -> Array[Frame] {
  if app.frames.length() == 1 || exporter.scope == 0 {
    return [current]
  }
  if exporter.scope == 1 {
    return app.frames.filter(f => f.edits != starting())
  }
  app.frames.copy()
}

///|
/// One line of the export dialog.
fn export_line(zh : String, en : String, control : Js) -> Js {
  row("line", [caption(zh, en, "name"), control])
}

///|
fn start_export() -> Unit {
  register_recipe(save_recipe)
  let box = by_id("saver")
  label("export", "导出", "Export")
  hint("export", "导出 (Ctrl+E)", "Export (Ctrl+E)")
  by_id("export").on("click", _ => open_export())
  let parts = by_id("saver-body")
  parts.add(caption("导出照片", "Export photos", "title"))
  let format = export_line(
    "格式",
    "Format",
    choice(
      [
        ("JPEG", "JPEG"),
        ("PNG", "PNG"),
        ("PPM", "PPM"),
        ("RAW 原值", "RAW data"),
      ],
      () => exporter.format,
      i => exporter.format = i,
    ),
  )
  let sizes = [0, 4096, 2560, 1600]
  let size = export_line(
    "长边",
    "Long edge",
    choice(
      [
        ("原尺寸", "Full size"),
        ("4096", "4096"),
        ("2560", "2560"),
        ("1600", "1600"),
      ],
      () => sizes.search(exporter.edge).unwrap_or(0),
      i => exporter.edge = sizes[i],
    ),
  )
  let quality = slider(
    brush_amount(
      "质量",
      "Quality",
      () => exporter.quality,
      v => exporter.quality = v,
      low=60.0,
      high=100.0,
    ),
  )
  let depth = export_line(
    "位深",
    "Bit depth",
    choice(
      [("8 位", "8-bit"), ("16 位", "16-bit")],
      () => if exporter.bits == 8 { 0 } else { 1 },
      i => exporter.bits = if i == 0 { 8 } else { 16 },
    ),
  )
  let scope = export_line(
    "范围",
    "Photos",
    choice(
      [("这一张", "This one"), ("改过的", "Edited"), ("全部", "All")],
      () => exporter.scope,
      i => exporter.scope = i,
    ),
  )
  let settings = row("settings", [format, size, quality, depth, scope])
  parts.add(settings)
  let about = create("p", "help")
  about.attr("id", "export-status")
  about.attr("aria-live", "polite")
  parts.add(about)
  let bar = by_id("saver-bar")
  fn cancel() {
    match exporter.cancel {
      Some(f) => f()
      None => box.call("close")
    }
  }
  box.on("cancel", e => {
    stop(e)
    cancel()
  })
  let save = button("导出", "Export", "primary", run_export)
  parts.add(row("buttons done", [button("取消", "Cancel", "", cancel), save]))
  app.sync.push(() => {
    scope.show(app.frames.length() > 1)
    settings.set_flag("inert", exporter.running)
    settings.mark("running", exporter.running)
    bar.show(exporter.running)
    if exporter.running {
      save.set_flag("disabled", true)
      return
    }
    quality.show(exporter.format == 0)
    depth.show(exporter.format == 1 || exporter.format == 2)
    size.show(exporter.format != 3)
    guard app.current is Some({ info: Some(info), .. } as frame) else { return }
    let count = export_frames(frame).length()
    save.set_flag("disabled", count == 0)
    if count == 0 {
      about.say(say("还没有调整过的照片。", "No edited photos yet."))
      return
    }
    let detail = if exporter.format == 3 {
      let size = "\{info.raw_width} × \{info.raw_height} × \{info.channels}"
      let kind = match info.sample_type {
        "f32" => "float32"
        "u32" => "uint32"
        _ => "uint16"
      }
      say(
        "\{size}，小端 \{kind}，无文件头。按原始顺序保存，不应用调整。",
        "\{size}, little-endian \{kind}. Headerless, in sensor order, without edits.",
      )
    } else {
      let (w, h) = export_size(frame.edits, info)
      say("\{w} × \{h} 像素，sRGB。", "\{w} × \{h} pixels, sRGB.")
    }
    about.say(
      if count > 1 {
        say(
          "共 \{count} 张。请允许浏览器下载多个文件。",
          "\{count} photos. Allow multiple downloads in your browser.",
        )
      } else {
        detail
      },
    )
  })
}

///|
fn open_export() -> Unit {
  if view.ready && !exporter.running {
    use_tool(Look)
    refresh()
    by_id("saver").open_dialog()
  }
}

///|
fn export_size(edits : @edit.Edits, info : Info) -> (Int32, Int32) {
  let (w, h) = edits.geometry.output_size(info.width, info.height)
  let edge = w.max(h)
  if exporter.edge == 0 || exporter.edge >= edge {
    return (w, h)
  }
  let k = exporter.edge.to_double() / edge.to_double()
  (
    (w.to_double() * k).round().to_int().max(1),
    (h.to_double() * k).round().to_int().max(1),
  )
}

///|
/// Write one photograph at a time, then return to the original selection.
/// Invalidating the session on cancel also discards any pending block,
/// preview or strip, including the final strip of the last photograph.
fn run_export() -> Unit {
  guard app.current is Some(current) && !exporter.running else { return }
  let list = export_frames(current)
  if list.is_empty() {
    return
  }
  exporter.running = true
  by_id("saver-done").style("width", "0%")
  refresh()
  let start = now()
  let mut count = 0
  let mut saved : Js? = None
  fn save(parts : FixedArray[Js], name : String, mime : String) {
    let file = download_file(parts, name, mime)
    if list.length() == 1 {
      saved = Some(file)
    }
  }
  fn finish(message : String) {
    exporter.running = false
    exporter.cancel = None
    let interrupted = view.idle is Some(_)
    view.idle = None
    view.busy = false
    by_id("saver").call("close")
    if app.current is Some(frame) &&
      physical_equal(frame, current) &&
      view.ready {
      view.session += 1
      view.tiles = ""
      refresh()
      // Canceling while the export waits for a preview invalidates that
      // preview. Otherwise the canvas is still current. Do not retry failed
      // edits and overwrite the export notice with the same preview error.
      if interrupted {
        view.redraw()
      } else {
        view.pump()
        // Changing sessions also invalidated the preset thumbnails.
        draw_looks()
      }
    } else {
      view.open(current)
    }
    notice(message, file?=saved)
  }
  exporter.cancel = Some(() => {
    finish(
      say("已取消，导出 \{count} 张", "Canceled after \{count} photos"),
    )
  })

  fn next() {
    if count == list.length() {
      if saved is Some(file) {
        let name = file.str("name")
        let size = file_size(file.num("size"))
        let message = say("已保存到“下载”", "Saved to Downloads")
        finish("\{message}\n\{name} · \{size}")
        return
      }
      let seconds = to_fixed((now() - start) / 1000.0, 1)
      finish(
        say(
          "已导出 \{count} 张，用时 \{seconds} 秒",
          "Exported \{count} in \{seconds} s",
        ),
      )
      return
    }
    let frame = list[count]
    by_id("export-status").say(
      "\{count + 1} / \{list.length()} · \{frame.name}",
    )
    let run = () => {
      view.busy = true
      export_photo(
        frame,
        save,
        share => {
          let done = (count.to_double() + share) / list.length().to_double()
          by_id("saver-done").style("width", "\{done * 100.0}%")
        },
        error => {
          if !error.is_empty() {
            finish("\{frame.name}: \{engine_message(error)}")
          } else {
            view.busy = false
            count += 1
            next()
          }
        },
      )
    }
    let act : PendingExport = { selected: physical_equal(frame, current), run, }
    if app.current is Some(now) && physical_equal(now, frame) && view.ready {
      view.idle = Some(act)
      view.pump()
    } else {
      view.open(frame, act~, on_error=error => finish("\{frame.name}: \{error}"))
    }
  }
  next()
}

///|
fn file_stem(name : String) -> String {
  match name.rev_find(".") {
    Some(at) if at > 0 => name[:at].to_owned()
    _ => name
  }
}

///|
fn export_name(name : String, suffix : String) -> String {
  "\{file_stem(name)}.\{suffix}"
}

///|
fn export_format() -> (String, String) {
  match exporter.format {
    1 => ("png", "image/png")
    2 => ("ppm", "image/x-portable-pixmap")
    _ => ("jpg", "image/jpeg")
  }
}

///|
/// A download action for the export dialog. Raw samples ignore edits.
fn save_recipe() -> Bool {
  guard view.ready &&
    !exporter.running &&
    exporter.format != 3 &&
    app.current is Some(frame) else {
    return false
  }
  let settings : @recipe.Settings = {
    version: 1,
    edits: @edit.Edits::parse(frame.edits.to_json()).to_json(),
    format: export_format().0,
    edge: exporter.edge,
    quality: exporter.quality.to_int(),
    bits: exporter.bits,
    sampling: view.sampling,
  }
  save_parts(
    [text_part(ToJson::to_json(settings).stringify())],
    export_name(frame.name, "moondng.json"),
    "application/json",
  )
  true
}

///|
fn export_samples(
  frame : Frame,
  info : Info,
  save : (FixedArray[Js], String, String) -> Unit,
  progress : (Double) -> Unit,
  done : (String) -> Unit,
) -> Unit {
  let session = view.session
  let length = info.raw_width * info.raw_height * info.channels
  let chunk = 1048576
  let parts = FixedArray::make((length + chunk - 1) / chunk, nothing())
  fn read(i : Int32) {
    let first = i * chunk
    let fields = {
      "first": int(first),
      "count": int(chunk.min(length - first)),
    }
    pool.ask(pool.hands[0], "samples", fields, reply => {
      if session != view.session {
        return
      }
      if !reply.str("error").is_empty() {
        done(reply.str("error"))
        return
      }
      parts[i] = reply.get("buffer")
      progress((i + 1).to_double() / parts.length().to_double())
      if i + 1 == parts.length() {
        save(
          parts,
          export_name(frame.name, "\{info.sample_type}le"),
          "application/octet-stream",
        )
        done("")
      } else {
        read(i + 1)
      }
    })
  }
  read(0)
}

///|
/// JPEG restart markers and uncompressed PPM allow independent strips.
/// PNG needs one zlib stream, so it uses a single hand in row order.
fn export_photo(
  frame : Frame,
  save : (FixedArray[Js], String, String) -> Unit,
  progress : (Double) -> Unit,
  done : (String) -> Unit,
) -> Unit {
  guard frame.info is Some(info) else {
    done(say("找不到照片信息", "Missing photo details"))
    return
  }
  if exporter.format == 3 {
    export_samples(frame, info, save, progress, done)
    return
  }
  let session = view.session
  let edits = frame.edits
  let (width, height) = export_size(edits, info)
  let (full, _) = edits.geometry.output_size(info.width, info.height)
  let scale = width.to_double() / full.to_double()
  let text = edits.to_json().stringify()
  let m = edits.geometry.mapping(info.width, info.height)
  let step = if scale > 0.5 { 1 } else { (1.0 / scale + 0.001).to_int() }
  // tile_for already allows for interpolation. Only sharpening and noise
  // reduction need additional rows outside the output strip.
  let margin = if edits.sharpen > 0.0 ||
    edits.noise > 0.0 ||
    edits.color_noise > 0.0 {
    edits.margin(scale).to_double() / scale
  } else {
    0.0
  }
  let quality = exporter.quality.to_int()
  let (format, mime) = export_format()
  // Each hand needs the source, linear and output pixels of a strip at
  // once. Keep them small on phones, even for panoramas.
  let rows = if touch_screen() {
    (393216 / width / 16).clamp(min=1, max=8) * 16
  } else {
    256
  }
  let strip = if format == "jpg" {
    if width.max(height) > 65535 {
      done(
        say(
          "JPEG 最长边不能超过 65535 像素", "JPEG is limited to 65,535 pixels per side",
        ),
      )
      return
    }
    @edit.JpegWriter::new(
      width,
      height,
      quality~,
      subsampled=quality < 90,
      strip=rows,
    ).strip
  } else {
    rows
  }
  let count = (height + strip - 1) / strip
  // With one large LinearRaw, leave the original on the first worker.
  // It prepares the next strip while the other workers render and encode.
  let has_samples = view.replicas > 1 ||
    pool.hands.length() < 3 ||
    format == "png"
  let first = if has_samples { 0 } else { 1 }
  let hands = if format == "png" {
    1
  } else if has_samples {
    view.replicas.min(count)
  } else {
    (pool.hands.length() - first).min(count)
  }
  let parts = FixedArray::make(count + 1, nothing())
  view.tiles = ""
  let plan = Json::string(
    "{\"edits\":\{text},\"width\":\{width},\"height\":\{height},\"format\":\"\{format}\",\"bits\":\{exporter.bits},\"quality\":\{quality},\"strip\":\{strip}}",
  )
  let mut next = 0
  let mut waiting = count
  fn work(hand : Int32) {
    if next >= count {
      return
    }
    let index = next
    next += 1
    let top = index * strip
    let rows = strip.min(height - top)
    let part = tile_for(
      m,
      {
        x: -margin,
        y: top.to_double() / scale - margin,
        width: width.to_double() / scale + 2.0 * margin,
        height: rows.to_double() / scale + 2.0 * margin,
      },
      step,
    )
    fn encode(region : String) {
      pool.ask(
        pool.hands[hand],
        "strip",
        {
          "request": request(
            text,
            0.0,
            top.to_double() / scale,
            width,
            rows,
            scale,
            ",\"slot\":1,\"cache\":1\{region}",
          ),
          "index": int(index),
        },
        reply => {
          if session != view.session {
            return
          }
          if !reply.str("error").is_empty() {
            done(reply.str("error"))
            return
          }
          parts[index + 1] = reply.get("buffer")
          waiting -= 1
          progress(1.0 - waiting.to_double() / count.to_double())
          if waiting == 0 {
            save(parts, export_name(frame.name, format), mime)
            done("")
          } else {
            work(hand)
          }
        },
      )
    }
    if has_samples {
      let (x, y, w, h) = part
      encode(
        ",\"raw_x\":\{x},\"raw_y\":\{y},\"raw_width\":\{w},\"raw_height\":\{h},\"raw_step\":\{step}",
      )
    } else {
      fetch_tiles(
        [part],
        step,
        ahd=scale > 0.5,
        tiles => {
          if session != view.session {
            return
          }
          give_scene(pool.hands[hand], tiles[0], 1, scene => {
            if session != view.session {
              return
            }
            if !scene.str("error").is_empty() {
              done(scene.str("error"))
              return
            }
            encode("")
          })
        },
        error => if session == view.session { done(error) },
      )
    }
  }
  gather(
    hands,
    (i, receive) => {
      pool.ask(pool.hands[first + i], "output", { "request": plan }, receive)
    },
    replies => {
      if session != view.session {
        return
      }
      let error = failed(replies)
      if !error.is_empty() {
        done(error)
        return
      }
      parts[0] = replies[0].get("buffer")
      for i in 0..<hands {
        work(first + i)
      }
    },
  )
}
