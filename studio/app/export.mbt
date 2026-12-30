// SPDX-License-Identifier: Apache-2.0

///|
/// What the export dialog can save.
#derive(Eq)
priv enum Format {
  Jpeg
  Png
  Dng
  Ppm
  /// Bare sensor samples without a header.
  Samples
}

///|
/// The order of the buttons.
let formats : Array[Format] = [Jpeg, Png, Dng, Ppm, Samples]

///|
/// Settings survive closing the dialog, including the last export size.
priv struct Export {
  mut edge : Int32
  mut quality : Double
  mut format : Format
  /// Add a gain map to a JPEG, for highlights brighter than white.
  mut hdr : Bool
  /// Write the adjustments into a DNG.
  mut keep : Bool
  /// Compress a DNG with JPEG XL at a distance that the eye cannot see.
  mut lossy : Bool
  mut bits : Int32
  mut scope : Int32
  /// Shown next to the finished file.
  mut remark : String
  /// Smaller requests saved losslessly, by reason, across the current batch.
  mut unavailable : Int32
  mut smaller_lossless : Int32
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
  format: Jpeg,
  hdr: false,
  keep: true,
  lossy: false,
  bits: 8,
  scope: 0,
  remark: "",
  unavailable: 0,
  smaller_lossless: 0,
  running: false,
  cancel: None,
}

///|
fn export_frames(current : Frame) -> Array[Frame] {
  if app.frames.length() == 1 || exporter.scope == 0 {
    return [current]
  }
  if exporter.scope == 1 {
    return app.frames.filter(f => {
      f.edits != starting() ||
      (physical_equal(f, current) && app.adjustment is Some(_))
    })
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
  window().on("pagehide", _ => discard_adjustment())
  let box = by_id("saver")
  label("export", "导出", "Export")
  hint("export", "导出 (Ctrl+E)", "Export (Ctrl+E)")
  by_id("export").on("click", _ => open_export())
  let parts = by_id("saver-body")
  let recipe = button("存配方", "Save recipe", "quiet", save_recipe)
  parts.add(
    row("heading", [caption("导出照片", "Export photos", "title"), recipe]),
  )
  let format = export_line(
    "格式",
    "Format",
    choice(
      [
        ("JPEG", "JPEG"),
        ("PNG", "PNG"),
        ("DNG", "DNG"),
        ("PPM", "PPM"),
        ("原值", "Data"),
      ],
      () => formats.search(exporter.format).unwrap_or(0),
      i => exporter.format = formats[i],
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
  let hdr = export_line(
    "高光",
    "Highlights",
    choice(
      [("普通", "Standard"), ("HDR", "HDR")],
      () => if exporter.hdr { 1 } else { 0 },
      i => exporter.hdr = i == 1,
    ),
  )
  let keep = export_line(
    "调整",
    "Edits",
    choice(
      [("带上", "Include"), ("不带", "Leave out")],
      () => if exporter.keep { 0 } else { 1 },
      i => exporter.keep = i == 0,
    ),
  )
  let pack = export_line(
    "体积",
    "Size",
    choice(
      [("无损", "Lossless"), ("瘦身", "Smaller")],
      () => if exporter.lossy { 1 } else { 0 },
      i => exporter.lossy = i == 1,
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
  let settings = row("settings", [
    format, size, quality, hdr, depth, pack, keep, scope,
  ])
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
  let checking = Ref(-1)
  parts.add(row("buttons done", [button("取消", "Cancel", "", cancel), save]))
  app.sync.push(() => {
    scope.show(app.frames.length() > 1)
    settings.set_flag("inert", exporter.running)
    settings.mark("running", exporter.running)
    bar.show(exporter.running)
    recipe.show(can_save_recipe())
    recipe.set_flag("disabled", app.adjustment is Some(_))
    if exporter.running {
      save.set_flag("disabled", true)
      return
    }
    let kind = exporter.format
    quality.show(kind is Jpeg)
    hdr.show(kind is Jpeg)
    depth.show(kind is (Png | Ppm))
    size.show(kind is (Jpeg | Png | Ppm))
    pack.show(kind is Dng)
    guard app.current is Some({ info: Some(_), .. } as frame) else {
      keep.show(false)
      return
    }
    // The filmstrip may still be loading or disabled during recovery. Read
    // just the missing recipes, serially, before offering a batch selection.
    if box.flag("open") &&
      app.frames.length() > 1 &&
      (exporter.scope == 1 || (exporter.scope == 2 && kind is Dng)) &&
      app.frames.iter().filter(f => !f.recipe_checked).next() is Some(next) {
      keep.show(false)
      save.set_flag("disabled", true)
      about.say(say("正在读取照片…", "Reading the photo…"))
      let session = view.session
      if checking.val != session {
        checking.val = session
        pool.ask(
          pool.hands[0],
          "peek",
          { "edge": 0 },
          reply => {
            guard session == view.session else { return }
            checking.val = -1
            next.show_picture(reply, (_, _) => ())
            refresh()
          },
          key="file",
          value=next.file,
        )
      }
      return
    }
    let list = export_frames(frame)
    let count = list.length()
    keep.show(
      kind is Dng &&
      (app.adjustment is Some(_) || list.iter().any(f => f.edits != starting())),
    )
    save.set_flag("disabled", count == 0)
    if count == 0 {
      about.say(say("还没有调整过的照片。", "No edited photos yet."))
      return
    }
    let detail = match list {
      // The only edited photo can be another one than the one on screen.
      [{ info: Some(info), .. } as frame] => export_detail(frame, info)
      [frame] => frame.name
      _ =>
        say(
          "共 \{count} 张。请允许浏览器下载多个文件。",
          "\{count} photos. Allow multiple downloads in your browser.",
        )
    }
    // A merged bracket can be the only floating-point mosaic in the batch.
    // Check the actual selection, including any unopened photographs.
    if kind is Dng && !exporter.lossy && list.any(f => f.float_mosaic) {
      about.say(
        detail +
        say(
          "苹果软件可能打不开。", " Apple Photos or Preview may not open it.",
        ),
      )
    } else {
      about.say(detail)
    }
  })
}

///|
/// What one photograph will be saved as.
fn export_detail(frame : Frame, info : Info) -> String {
  match exporter.format {
    Samples => {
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
    }
    Dng if exporter.lossy && info.sample_type != "u16" => lossless_detail()
    Dng => {
      let pack = if exporter.lossy {
        say(
          "体积小很多，画质有极细微的损失，请留着原片。旧软件可能打不开。",
          "Much smaller with a tiny loss of quality, so keep the original. Older software may not open it.",
        )
      } else {
        lossless_detail()
      }
      let rest = if frame.edits == starting() {
        ""
      } else if exporter.keep {
        say(
          "Lightroom 能读到曝光、白平衡这些基本调整，在这里打开能接着改全部。",
          " Lightroom reads the basic edits such as exposure and white balance. Open it here to continue with all of them.",
        )
      } else {
        say("不写入调整。", " Your edits are left out.")
      }
      let samples = info.raw_width.to_double() *
        info.raw_height.to_double() *
        info.channels.to_double()
      let wait = if touch_screen() && samples >= 4.0e7 {
        say(
          "这张很大，手机上可能要等半分钟。", " This photo is large and may take half a minute on a phone.",
        )
      } else {
        ""
      }
      "\{pack}\{rest}\{wait}"
    }
    Jpeg | Png | Ppm => {
      let (w, h) = @recipe.output_size(
        frame.edits.geometry,
        (info.width, info.height),
        exporter.edge,
      )
      let size = say(
        "\{w} × \{h} 像素，sRGB。",
        "\{w} × \{h} pixels, sRGB.",
      )
      if exporter.format is Jpeg && exporter.hdr {
        let more = say(
          "在支持 HDR 的屏幕上高光更亮，别的屏幕照常显示。",
          " Highlights glow on HDR screens. Other screens show the usual photo.",
        )
        "\{size}\{more}"
      } else {
        size
      }
    }
  }
}

///|
fn open_export() -> Unit {
  if view.ready && !exporter.running {
    finish_control()
    use_tool(Look)
    by_id("saver").open_dialog()
    refresh()
  }
}

///|
fn batch_message(
  count : Int32,
  seconds : String,
  failures : Array[(Frame, String)],
) -> String {
  let summary = say(
    "已导出 \{count} 张，用时 \{seconds} 秒",
    "Exported \{count} in \{seconds} s",
  )
  let n = failures.length()
  if n == 0 {
    return summary
  }
  let items = []
  for i in 0..<n.min(3) {
    let (frame, error) = failures[i]
    let name = frame.name
    if n > 3 {
      items.push(name)
    } else {
      // Chinese diagnostics can have an English decoder detail on line two.
      let first = match error.split_once("\n") {
        Some((line, _)) => line
        // A browser read failure can have only a raw OS error.
        None if app.chinese &&
          frame.error is Some(problem) &&
          problem.reason == error => "无法打开"
        None => error[:]
      }
      let reason = first.trim_end(chars="。.!！?？ \r")
      items.push(say("\{name}（\{reason}）", "\{name} (\{reason})"))
    }
  }
  let names = items.join(say("、", ", "))
  let detail = if n > 3 {
    say("\{names} 等", "\{names} and \{n - 3} more")
  } else {
    names
  }
  if count == 0 {
    say(
      "\{n} 张都没能导出：\{detail}",
      "None of the \{n} photos could be exported: \{detail}",
    )
  } else {
    say(
      "\{summary}。\{n} 张没能导出：\{detail}",
      "\{summary}. \{n} could not be exported: \{detail}",
    )
  }
}

///|
/// Write one photograph at a time, then return to the original selection.
/// Invalidating the session on cancel also discards any pending block,
/// preview or strip, including the final strip of the last photograph.
fn run_export() -> Unit {
  guard app.current is Some(current) && !exporter.running else { return }
  // The answer can change both the edits and the set of edited photos.
  if app.adjustment is Some(job) {
    exporter.running = true
    exporter.cancel = Some(discard_adjustment)
    by_id("saver-done").style("width", "0%")
    job.done = applied => {
      exporter.running = false
      exporter.cancel = None
      refresh()
      if applied {
        run_export()
      } else {
        by_id("saver").call("close")
      }
      // An actual export resumes painting in finish(). Otherwise resume
      // here, even if applying the adjustment left no edited photos.
      if !exporter.running {
        if view.joining == 0 {
          processing("")
        }
        recover_screen()
        view.pump()
        draw_looks()
        fill_strip()
      }
    }
    refresh()
    return
  }
  let list = export_frames(current)
  if list.is_empty() {
    return
  }
  pause_strip()
  exporter.running = true
  processing(current.processing_size())
  exporter.reset_report()
  by_id("saver-done").style("width", "0%")
  refresh()
  let start = now()
  let mut count = 0
  let failures : Array[(Frame, String)] = []
  let mut saved : Js? = None
  fn save(parts : FixedArray[Js], name : String, mime : String) {
    let file = download_file(parts, name, mime)
    if list.length() == 1 {
      saved = Some(file)
    }
  }
  fn finish(message : String) {
    if view.joining == 0 {
      processing("")
    }
    exporter.running = false
    exporter.cancel = None
    let interrupted = view.idle is Some(_)
    view.idle = None
    view.busy = false
    by_id("saver").call("close")
    recover_strip()
    if app.current is Some(frame) &&
      physical_equal(frame, current) &&
      view.ready {
      view.session += 1
      view.tiles = ""
      camera.forget_request()
      refresh()
      // Canceling while waiting for a preview invalidates that preview.
      // Leave intact pictures alone: retrying an invalid edit hides the notice.
      recover_view(interrupted~)
      view.pump()
      draw_looks()
      fill_strip()
    } else if failures.any(item => physical_equal(item.0, current)) {
      // A failed edit can also fail while restoring its preview. Report
      // the whole batch after that warning, even if reopening fails.
      let report = () => notice(message)
      view.open(current, act={ selected: true, run: report, }, on_error=_ => {
        report()
      })
      return
    } else {
      view.open(current)
    }
    notice(message, file?=saved)
  }
  exporter.cancel = Some(() => {
    // A DNG writer can spend seconds in a synchronous Wasm call.
    // Stop it now so the filmstrip can use the helper slot again.
    pause_strip()
    finish(
      say("已取消，导出 \{count} 张", "Canceled after \{count} photos"),
    )
  })

  fn next() {
    let index = count + failures.length()
    if index == list.length() {
      if saved is Some(file) {
        let name = file.str("name")
        let size = file_size(file.num("size"))
        let message = say("已保存到“下载”", "Saved to Downloads")
        finish("\{message}\n\{name} · \{size}\{exporter.saved_detail()}")
        return
      }
      let seconds = to_fixed((now() - start) / 1000.0, 1)
      finish(batch_message(count, seconds, failures))
      return
    }
    let frame = list[index]
    by_id("export-status").say(
      "\{index + 1} / \{list.length()} · \{frame.name}",
    )
    fn progress(share : Double) {
      let done = (index.to_double() + share) / list.length().to_double()
      by_id("saver-done").style("width", "\{done * 100.0}%")
    }
    fn complete(error : String) {
      if error.is_empty() {
        count += 1
      } else if list.length() == 1 {
        finish("\{frame.name}: \{error}")
        return
      } else {
        failures.push((frame, error))
      }
      progress(1.0)
      view.busy = false
      next()
    }
    let run = () => {
      view.busy = true
      export_photo(frame, save, progress, complete)
    }
    let act : PendingExport = { selected: physical_equal(frame, current), run, }
    if app.current is Some(now) && physical_equal(now, frame) && view.ready {
      view.idle = Some(act)
      view.pump()
    } else {
      view.open(frame, act~, on_error=complete)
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
    Png => ("png", "image/png")
    Ppm => ("ppm", "image/x-portable-pixmap")
    Jpeg | Dng | Samples => ("jpg", "image/jpeg")
  }
}

///|
fn export_settings(frame : Frame) -> @recipe.Settings {
  {
    version: 1,
    edits: @edit.Edits::parse(frame.edits.to_json()).to_json(),
    format: export_format().0,
    edge: exporter.edge,
    quality: exporter.quality.to_int(),
    bits: exporter.bits,
    sampling: view.sampling,
  }
}

///|
/// A recipe can describe only a standard JPEG, PNG or PPM.
fn can_save_recipe() -> Bool {
  guard view.ready && !exporter.running && app.current is Some(_) else {
    return false
  }
  match exporter.format {
    Jpeg => !exporter.hdr
    Png | Ppm => true
    Dng | Samples => false
  }
}

///|
/// The settings of the export dialog, for another photograph or for the
/// command line.
fn save_recipe() -> Unit {
  guard app.current is Some(frame) && can_save_recipe() else { return }
  let name = export_name(frame.name, "moondng.json")
  save_parts(
    [text_part(ToJson::to_json(export_settings(frame)).stringify())],
    name,
    "application/json",
  )
  // The file picker of a phone offers photographs only.
  let text = if touch_screen() {
    say(
      "已存为 \{name}。在电脑上拖到照片上就能套用，命令行也能批量处理。",
      "Saved as \{name}. On a computer, drop it on a photo or give it to the batch command.",
    )
  } else {
    say(
      "已存为 \{name}。打开别的照片后拖进来就能套用，也可以交给命令行批量处理。",
      "Saved as \{name}. Drop it on another photo, or give it to the batch command for a whole folder.",
    )
  }
  by_id("export-status").say(text)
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
  let chunk = if low_memory { 262144 } else { 1048576 }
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
      if reply.problem() is Some(problem) {
        done(problem.message())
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
fn lossless_detail() -> String {
  say(
    "原始数据不变，无损压缩。", "Untouched sensor data, compressed without loss.",
  )
}

///|
fn Export::reset_report(self : Export) -> Unit {
  self.remark = ""
  self.unavailable = 0
  self.smaller_lossless = 0
}

///|
/// Only count completed conversions. The last single-file remark cannot
/// describe a batch containing a mix of storage types.
fn Export::record_dng(
  self : Export,
  unavailable~ : Bool,
  fallback~ : Bool,
  kept~ : Bool,
) -> Unit {
  guard self.lossy else { return }
  if unavailable {
    self.unavailable += 1
  } else if fallback {
    self.smaller_lossless += 1
  } else if kept {
    self.remark = say(
      "\n原片已经是有损压缩，没有再压一遍。", "\nThe original already uses lossy compression, so it was not compressed again.",
    )
  }
}

///|
/// The remark alongside a single download.
fn Export::saved_detail(self : Export) -> String {
  if self.unavailable > 0 {
    "\n" + lossless_detail()
  } else if self.smaller_lossless > 0 {
    say(
      "\n这张照片用无损更小，已按无损保存。", "\nLossless came out smaller for this photo, so it was saved that way.",
    )
  } else {
    self.remark
  }
}

///|
/// Pack the original again and add the adjustments. The file stays out of
/// the open photograph's workers, which only hold its decoded samples.
fn export_dng(
  frame : Frame,
  save : (FixedArray[Js], String, String) -> Unit,
  progress : (Double) -> Unit,
  done : (String) -> Unit,
) -> Unit {
  let session = view.session
  let edits = if exporter.keep && frame.edits != starting() {
    @edit.Edits::parse(frame.edits.to_json()).to_json()
  } else {
    Json::null()
  }
  // Only an edit needs the view's sampling. A newly rendered default
  // preview should match the command line on every screen.
  let sampling = if edits is Null {
    @edit.Sampling::default()
  } else {
    view.sampling
  }
  fn finish(error : String) {
    if session == view.session {
      pause_strip()
      done(error)
    }
  }
  start_helper((worker, error) => {
    if !error.is_empty() {
      finish(error)
      return
    }
    pool.ask(
      worker,
      "convert",
      {
        "edits": edits,
        "remove_edits": Json::boolean(
          frame.recipe_geometry is Some(_) && edits is Null,
        ),
        "lossy": Json::boolean(exporter.lossy),
        "sampling": ToJson::to_json(sampling),
      },
      reply => {
        if session != view.session {
          return
        }
        if reply.str("kind") == "progress" {
          progress(reply.num("percent") / 100.0)
          return
        }
        if reply.problem() is Some(problem) {
          finish(problem.message())
        } else {
          // The original usually lies in the same folder.
          let name = "\{file_stem(frame.name)}-moondng.dng"
          exporter.record_dng(
            unavailable=reply.flag("lossy_unavailable"),
            fallback=reply.flag("fallback"),
            kept=reply.flag("kept"),
          )
          save([reply.get("buffer")], name, "image/x-adobe-dng")
          finish("")
        }
      },
      key="file",
      value=frame.file,
    )
  })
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
  match exporter.format {
    Samples => {
      export_samples(frame, info, save, progress, done)
      return
    }
    Dng => {
      export_dng(frame, save, progress, done)
      return
    }
    Jpeg | Png | Ppm => ()
  }
  let session = view.session
  let settings = export_settings(frame)
  guard settings.plan((info.width, info.height), small_bands=low_memory)
    is Some(layout) else {
    done(
      say(
        "JPEG 最长边不能超过 65,500 像素，请缩小尺寸或改用 PNG。",
        @recipe.JPEG_SIZE_ERROR,
      ),
    )
    return
  }
  let { width, height, step, strip, count, scale, .. } = layout
  let text = settings.edits.stringify()
  let quality = settings.quality
  let (format, mime) = export_format()
  let hdr = exporter.format is Jpeg && exporter.hdr
  // With one copy of the RAW, the first worker cuts tiles for the others.
  // On a two-worker phone it can also encode while the helper is busy.
  let single = view.replicas.length() == 1
  let paired = single &&
    pool.hands.length() == 2 &&
    count > 1 &&
    touch_screen() &&
    info.channels > 1 &&
    format == "jpg" &&
    !hdr
  let source_only = single && pool.hands.length() >= 3 && format != "png"
  let workers = if source_only || paired { pool.hands } else { view.replicas }
  let first = if source_only { 1 } else { 0 }
  let hands = if format == "png" {
    1
  } else {
    (workers.length() - first).min(count)
  }
  // The header comes first, the gain map last.
  let length = if hdr { count + 2 } else { count + 1 }
  let parts = FixedArray::make(length, nothing())
  let gains = FixedArray::make(if hdr { count } else { 0 }, nothing())
  view.tiles = ""
  // Phones of 2023 and 2024 drop a gain map with a single channel.
  let kind = if hdr {
    "\"format\":\"ultra-hdr\",\"rgb_gain_map\":true"
  } else {
    "\"format\":\"\{format}\""
  }
  let plan = Json::string(
    "{\"edits\":\{text},\"width\":\{width},\"height\":\{height},\{kind},\"bits\":\{settings.bits},\"quality\":\{quality},\"strip\":\{strip}}",
  )
  fn finish() {
    let name = export_name(frame.name, format)
    if !hdr {
      save(parts, name, mime)
      done("")
      return
    }
    // The header names the length of the picture before the gain map.
    let mut size = 0.0
    for i in 1..<=count {
      size += parts[i].num("byteLength")
    }
    let gain = join_buffers(gains)
    if !any_gain(gain) {
      exporter.remark = say(
        "\n这张照片没有比白色更亮的高光，HDR 看不出区别。",
        "\nNothing here is brighter than white, so HDR looks the same.",
      )
    }
    pool.ask(
      workers[first],
      "finish",
      { "scanSize": Json::number(size) },
      reply => {
        if session != view.session {
          return
        }
        if reply.problem() is Some(problem) {
          done(problem.message())
          return
        }
        parts[0] = reply.get("buffer")
        parts[count + 1] = reply.get("gain")
        save(parts, name, mime)
        done("")
      },
      key="buffer",
      value=gain,
      give=true,
    )
  }

  let mut next = 0
  let mut waiting = count
  let mut spare = nothing()
  fn work(hand : Int32) {
    if next >= count {
      return
    }
    let index = next
    next += 1
    let (y, rows, part) = layout.part(index)
    let noise = match layout.noise_window(index) {
      Some((start, height)) =>
        ",\"noise_y\":\{start},\"noise_height\":\{height}"
      None => ""
    }
    fn encode(region : String) {
      pool.ask(
        workers[hand],
        "strip",
        {
          "request": request(
            text,
            0.0,
            y,
            width,
            rows,
            scale,
            ",\"slot\":1,\"cache\":1\{region}\{noise}",
          ),
          "index": int(index * layout.band / strip),
        },
        reply => {
          if session != view.session {
            return
          }
          if reply.problem() is Some(problem) {
            done(problem.message())
            return
          }
          parts[index + 1] = reply.get("buffer")
          if hdr {
            gains[index] = reply.get("gain")
          }
          waiting -= 1
          progress(1.0 - waiting.to_double() / count.to_double())
          if waiting == 0 {
            finish()
          } else {
            work(hand)
          }
        },
      )
    }
    if !single || hand == 0 {
      let (x, y, w, h) = part
      encode(
        ",\"raw_x\":\{x},\"raw_y\":\{y},\"raw_width\":\{w},\"raw_height\":\{h},\"raw_step\":\{step}",
      )
    } else {
      fetch_tiles(
        [part],
        step,
        buffer=spare,
        ahd=scale > 0.5,
        hdr~,
        tiles => {
          if session != view.session {
            return
          }
          give_scene(workers[hand], tiles[0], 1, recycle=paired, scene => {
            if session != view.session {
              return
            }
            if scene.problem() is Some(problem) {
              done(problem.message())
              return
            }
            if paired {
              spare = scene.get("buffer")
            }
            encode("")
          })
        },
        error => if session == view.session { done(error.message()) },
      )
    }
  }
  gather(
    hands,
    (i, receive) => {
      pool.ask(workers[first + i], "output", { "request": plan }, receive)
    },
    replies => {
      if session != view.session {
        return
      }
      if failed(replies) is Some(error) {
        done(error.message())
        return
      }
      parts[0] = replies[0].get("buffer")
      for i in 0..<hands {
        // Queue the helper's tile before the source starts its own strip.
        work(if paired { hands - 1 - i } else { first + i })
      }
    },
  )
}
