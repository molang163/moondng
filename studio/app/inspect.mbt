// SPDX-License-Identifier: Apache-2.0

///|
/// Keep the inspector independent of the editor's crop, masks and history.
/// Only settings survive a layer switch. The worker owns one full frame.
priv struct RawHistory {
  steps : Array[Map[String, Double]]
  mut cursor : Int32
}

///|
priv struct Inspection {
  frame : Frame
  meta : Json
  session : Int32
  canvas : Js
  histories : Map[Int32, RawHistory]
  mut index : Int32
  mut info : Json
  mut decode_ms : Int32
  mut settings : Map[String, Double]
  mut revision : Int32
  mut loading : Bool
  mut saving : Bool
  mut rendering : Bool
  mut check_on_ready : Bool
  mut ready : Bool
  mut closed : Bool
  /// The step on the screen. It stays when another layer or an earlier
  /// setting comes back, and the story starts at the sensor.
  mut step : Double
  /// Color filters in front of the first photosites as shown, a square with
  /// `repeat` of them on each side.
  mut filters : Array[Int32]
  mut repeat : Int32
  mut seen : Double
}

///|
let inspection : Ref[Inspection?] = Ref(None)

///|
extern "js" fn inspection_canvas(probe : (Int32, Int32, Js) -> Unit) -> Js =
  #|probe => inspectionCanvas(probe)

///|
extern "js" fn Js::show_raw(self : Js, data : Js, settings : String) -> Unit =
  #|(canvas, data, settings) => canvas.show(data, settings)

///|
let raw_canvas : Ref[Js] = Ref(nothing())

///|
fn Inspection::active(self : Inspection) -> Bool {
  !self.closed && self.session == view.session
}

///|
fn inspect_status(message : String, error~ : Bool = false) -> Unit {
  let status = by_id("raw-status")
  status.say(message)
  status.mark("error", error)
  status.show(!message.is_empty())
}

///|
fn Inspection::lock(self : Inspection) -> Unit {
  let busy = self.loading || self.saving
  let pending = busy || self.rendering
  let history = self.histories.get(self.index)
  let ready = self.ready && !pending
  by_id("raw-layer").set_flag("disabled", pending)
  by_id("raw-tools").set_flag("disabled", busy)
  by_id("raw-stage").set_flag("disabled", busy)
  by_id("raw-reset").set_flag("disabled", busy || history is None)
  by_id("raw-undo").set_flag(
    "disabled",
    busy || !history.map(h => h.cursor > 0).unwrap_or(false),
  )
  by_id("raw-redo").set_flag(
    "disabled",
    busy || !history.map(h => h.cursor + 1 < h.steps.length()).unwrap_or(false),
  )
  by_id("raw-png").set_flag("disabled", !ready)
  by_id("raw-compare").set_flag("disabled", !ready)
  if history is Some(_) && !self.loading && !self.settings.is_empty() {
    by_id("raw-samples").set_flag("disabled", pending)
  }
}

///|
fn Inspection::plain(self : Inspection) -> Bool {
  !text_of(self.info, "role").is_empty()
}

///|
fn Inspection::value(self : Inspection, key : String) -> Double {
  self.settings.get(key).unwrap_or(0.0)
}

///|
fn Inspection::profile(self : Inspection) -> Json {
  entries(self.info, "camera_profiles")
  .get(self.value("cameraProfile").to_int())
  .unwrap_or(Json::null())
}

///|
fn Inspection::default_look(self : Inspection) -> Unit {
  let p = self.profile()
  self.settings["look"] = if !(field_of(p, "hdr") is True) &&
    self.value("tone") != 2.0 &&
    (!entries(p, "look_dims").is_empty() || number_of(p, "tone_points") > 0.0) {
    1.0
  } else {
    0.0
  }
}

///|
fn Inspection::defaults(self : Inspection) -> Unit {
  self.settings = {
    "stage": 3.0,
    "orientation": 0.0,
    "tone": 0.0,
    "algorithm": 0.0,
    "single": 0.0,
    "lens": if field_of(self.info, "lens_optional") is True {
      1.0
    } else {
      0.0
    },
    "bits": 8.0,
    "hueSat": 1.0,
    "highlights": 0.0,
    "profileGain": 1.0,
    "sample": 0.0,
    "bestQuality": 0.0,
    "cameraProfile": number_of(self.info, "selected_profile"),
    "icc": 0.0,
    "align": 0.0,
    "mask": -1.0,
    "background": 0.0,
  }
  self.default_look()
}

///|
fn Inspection::request(self : Inspection) -> String {
  let fields : Map[String, Json] = Map([])
  for key, v in self.settings {
    fields[key] = Json::number(v)
  }
  if self.value("mask") < 0.0 {
    fields["background"] = int(0)
  }
  // ICC takes over the camera profile. Leave the inactive DNG settings
  // in the undo history for switching back.
  if self.value("stage") == 3.0 && self.value("icc") != 0.0 {
    for key in ["single", "highlights", "look"] {
      fields[key] = int(0)
    }
    fields["cameraProfile"] = int(-1)
  } else {
    fields["icc"] = int(0)
    if self.value("stage") != 3.0 {
      fields["look"] = int(0)
    }
  }
  fields["caption"] = self.caption()
  Json::object(fields).stringify()
}

///|
/// A long render cannot be interrupted. Retain just the latest request.
fn Inspection::pump(self : Inspection) -> Unit {
  guard !self.rendering else { return }
  self.rendering = true
  let revision = self.revision
  let settings = self.request()
  self.lock()
  pool.ask(
    pool.hands[0],
    "inspectRender",
    { "request": Json::string(settings) },
    reply => {
      guard self.active() else { return }
      self.rendering = false
      if revision != self.revision {
        self.pump()
        return
      }
      if reply.problem() is Some(problem) {
        inspect_status(problem.message(), error=true)
      } else {
        if self.value("stage") == 0.0 && !self.plain() {
          self.learn_filters()
        }
        self.ready = true
        self.canvas.show_raw(reply, settings)
        self.calibration(reply)
        inspect_status("")
        if self.check_on_ready {
          self.check_on_ready = false
          self.recover()
        }
      }
      self.lock()
    },
  )
}

///|
extern "js" fn Js::restore_reference(self : Js, data : Js) -> Unit =
  #|(canvas, data) => canvas.restoreReference(data)

///|
/// Keep the frozen settings, not a second full-size raster. Restore A first
/// and render B last, since the worker exports its most recent rendering.
fn Inspection::recover(self : Inspection) -> Unit {
  guard self.active() && !self.saving else { return }
  if self.rendering {
    // The pending update replaces B, but a pinned A may also be missing.
    self.check_on_ready = true
    return
  }
  guard self.ready else { return }
  let frozen = self.canvas.str("frozen")
  if !frozen.is_empty() && by_id("raw-reference").lost_picture() {
    self.ready = false
    self.rendering = true
    self.lock()
    pool.ask(
      pool.hands[0],
      "inspectRender",
      { "request": Json::string(frozen) },
      reply => {
        guard self.active() else { return }
        if self.canvas.str("frozen") == frozen && reply.problem() is None {
          self.canvas.restore_reference(reply)
        }
        self.rendering = false
        self.pump()
      },
    )
  } else if by_id("raw-photo").lost_picture() {
    self.pump()
  } else {
    if by_id("raw-histogram").empty_bitmap() {
      self.canvas.call("histogram")
    }
    let loupe = by_id("raw-loupe")
    if !loupe.flag("hidden") && loupe.lost_picture() {
      self.canvas.call("again")
    }
  }
}

///|
fn Inspection::change(self : Inspection) -> Unit {
  self.revision += 1
  self.ready = false
  let h = self.histories[self.index]
  // Looking at another step changes nothing, so it leaves no trace here.
  if !self.plain() {
    self.step = self.value("stage")
    if h.cursor >= 0 {
      h.steps[h.cursor]["stage"] = self.step
    }
  }
  if h.cursor < 0 || h.steps[h.cursor] != self.settings {
    while h.steps.length() > h.cursor + 1 {
      ignore(h.steps.pop())
    }
    h.steps.push(self.settings.copy())
    h.cursor += 1
  }
  inspect_status(say("正在显影…", "Rendering…"))
  self.pump()
}

///|
fn Inspection::recall(self : Inspection, delta : Int32) -> Unit {
  guard self.histories.get(self.index) is Some(h) else { return }
  let next = h.cursor + delta
  guard h.steps.get(next) is Some(settings) else { return }
  h.cursor = next
  let stage = self.value("stage")
  let before = self.probe_geometry()
  self.settings = settings.copy()
  self.settings["stage"] = stage
  self.apply_settings(before)
}

///|
fn raw_option(select : Js, value : Int32, label : String) -> Unit {
  let option = item("option", label)
  option.set_str("value", value.to_string())
  select.add(option)
}

///|
fn raw_layer_title(layer : Json) -> String {
  "\{value_of(layer, "index")} · \{layer_name(layer)}　\{dimensions(layer)}"
}

///|
fn Inspection::select(self : Inspection, index : Int32) -> Unit {
  self.index = index
  self.loading = true
  self.ready = false
  self.revision += 1
  self.settings = {}
  self.filters = []
  self.repeat = 0
  by_id("raw-process").show(false)
  self.canvas.call("reset")
  by_id("raw-tools").clear()
  self.lock()
  inspect_status(say("正在读取…", "Reading…"))
  let masks = entries(self.meta, "auxiliary").any(a => {
    text_of(a, "role") is ("semantic" | "transparency")
  })
  let started = now()
  pool.ask(
    pool.hands[0],
    "inspectOpen",
    { "index": int(index) },
    reply => {
      guard self.active() else { return }
      self.loading = false
      let info = @json.parse(reply.str("info")) catch { _ => Json::null() }
      let error = if reply.problem() is Some(problem) {
        problem.message()
      } else {
        EngineError::{
          reason: text_of(info, "error"),
          code: text_of(info, "errorCode"),
        }.message()
      }
      if !error.is_empty() || info is Null {
        inspect_status(
          say("无法读取图层", "Cannot open layer") +
          (if error.is_empty() { "" } else { " · " + error }),
          error=true,
        )
        self.lock()
        return
      }
      self.info = info
      self.decode_ms = (now() - started).round().to_int()
      if self.histories.get(index) is Some(h) {
        self.settings = h.steps[h.cursor].copy()
      } else {
        self.defaults()
        self.histories[index] = { steps: [], cursor: -1, }
      }
      if !self.plain() {
        self.settings["stage"] = if text_of(info, "bayer") != "NoCFA" {
          self.step
        } else if number_of(info, "color_planes") == 1.0 {
          // Nothing to fill in and nothing to balance.
          if self.step == 0.0 {
            0.0
          } else {
            3.0
          }
        } else {
          self.step.max(1.0)
        }
      }
      self.tools()
      self.change()
    },
    key="file",
    value=if index >= 0 || masks { self.frame.file } else { nothing() },
  )
}

///|
// Nine significant digits distinguish adjacent finite float32 samples.
extern "js" fn float_sample(v : Double) -> String =
  #|v => Object.is(v, -0) ? "-0" : String(Number(v.toPrecision(9)))

///|
fn raw_reading(site : Json, meta : Json, auxiliary~ : Bool) -> String {
  let xy = "(\{value_of(site, "x")}, \{value_of(site, "y")})"
  let format = (v : Json) => {
    match v {
      Number(n, ..) if number_of(meta, "sample_format") == 3.0 ||
        field_of(site, "codes") is Array(_) => float_sample(n)
      _ => v.stringify()
    }
  }
  let codes = (key : String) => entries(site, key).map(format).join(" / ")
  if field_of(site, "aligned") is Number(_, ..) {
    let bits = number_of(site, "bits").to_int()
    return say("输出 ", "Output ") +
      "\{xy} · " +
      say("对齐值", "Aligned") +
      " \{value_of(site, "aligned")} / \{(1L << bits) - 1L}"
  }
  if field_of(site, "codes") is Array(_) {
    let distance = match field_of(site, "distance") {
      Number(n, ..) => short_number(n)
      _ => value_of(site, "distance")
    }
    let unit = if number_of(field_of(meta, "depth"), "units") == 1.0 {
      " m"
    } else {
      say("（单位未知）", " (unit unknown)")
    }
    return say("图像 ", "Image ") +
      "\{xy} · " +
      say("解码值", "Decoded") +
      " " +
      codes("codes") +
      (if distance.is_empty() { "" } else { " · \{distance}\{unit}" })
  }
  let compression = number_of(meta, "compression").to_int()
  let decoded = compression == 34892 || compression == 52546 || cfa_dct(meta)
  if field_of(site, "rgb") is Array(values) {
    let name = if auxiliary {
      say("图像 ", "Image ")
    } else {
      say("主图 ", "Main ")
    }
    let label = if values.length() != 3 {
      say("通道 ", "Channels ")
    } else if decoded {
      say("解码 RGB ", "Decoded RGB ")
    } else {
      "RGB "
    }
    return name + "\{xy} · " + label + codes("rgb")
  }
  let xy = say("传感器 ", "Sensor ") + xy
  let label = if decoded {
    say("解码值", "Decoded")
  } else {
    say("原值", "Raw")
  }
  if field_of(site, "mono") is Number(_, ..) {
    return "\{xy} · " +
      say("单色", "Mono") +
      " · \{label} " +
      format(field_of(site, "mono"))
  }
  let c = ["R", "G", "B", "C", "M", "Y", "W"]
    .get(number_of(site, "channel").to_int())
    .unwrap_or(say("最近采样点", "Nearest sample"))
  let sample = if number_of(meta, "samples_per_pixel") > 1.0 {
    let n = number_of(site, "sample").to_int() + 1
    say(" 第 \{n} 路", " #\{n}")
  } else {
    ""
  }
  "\{xy} · \{c}\{sample} · \{label} " + format(field_of(site, "value"))
}

///|
fn Inspection::probe(
  self : Inspection,
  x : Int32,
  y : Int32,
  geometry : Js,
) -> Unit {
  guard self.ready && !self.saving else { return }
  let revision = self.revision
  self.magnify(x, y, geometry)
  pool.ask(
    pool.hands[0],
    "inspectProbe",
    {
      "x": int(x),
      "y": int(y),
      "stage": int(geometry.num("stage").to_int()),
      "lens": int(geometry.num("lens").to_int()),
      "sample": int(geometry.num("sample").to_int()),
    },
    reply => {
      guard self.active() && self.revision == revision && self.ready else {
        return
      }
      let site = @json.parse(reply.str("info")) catch { _ => return }
      guard field_of(site, "x") is Number(_, ..) else { return }
      let value = raw_reading(
        site,
        if self.plain() {
          self.meta
        } else {
          self.info
        },
        auxiliary=self.index >= 0,
      )
      by_id("raw-point").say(value)
      by_id("raw-point").attr("title", value)
    },
  )
}

///|
/// Ask which filter covers each of the first photosites. The answer already
/// includes the crop and the orientation of the picture.
fn Inspection::learn_filters(self : Inspection) -> Unit {
  let n = match text_of(self.info, "bayer") {
    "RGGB" | "GRBG" | "GBRG" | "BGGR" => 2
    "XTrans" => 6
    "NoCFA" => 0
    _ =>
      match entries(self.info, "cfa_repeat_dim") {
        [Number(h, ..), Number(w, ..)] if h.max(w) <= 8.0 => h.max(w).to_int()
        _ => 0
      }
  }
  let key = self.value("orientation")
  if n == 0 || (self.repeat == n && self.seen == key) {
    return
  }
  self.seen = key
  self.repeat = n
  self.filters = []
  let revision = self.revision
  gather(
    n * n,
    (i, receive) => {
      pool.ask(
        pool.hands[0],
        "inspectProbe",
        {
          "x": int(i % n),
          "y": int(i / n),
          "stage": int(0),
          "lens": int(-1),
          "sample": int(-1),
        },
        receive,
      )
    },
    replies => {
      guard self.active() && self.revision == revision else {
        self.repeat = 0
        return
      }
      self.filters = replies.map(reply => {
        let site = @json.parse(reply.str("info")) catch { _ => Json::null() }
        match field_of(site, "channel") {
          Number(c, ..) => c.to_int()
          _ => -1
        }
      })
      self.canvas.call("again")
    },
  )
}

///|
/// Show the neighborhood of a pixel. On the first step every photosite gets
/// the color of its filter, which the gray picture cannot show.
fn Inspection::magnify(
  self : Inspection,
  x : Int32,
  y : Int32,
  geometry : Js,
) -> Unit {
  let loupe = by_id("raw-loupe")
  let source = by_id(
    if geometry.flag("frozen") {
      "raw-reference"
    } else {
      "raw-photo"
    },
  )
  let across = 13
  let down = 9
  let cell = 24
  let left = x - across / 2
  let top = y - down / 2
  loupe.resize(across * cell, down * cell)
  loupe.wipe()
  loupe.enlarge(source, left, top, across, down)
  fn squares(keep : (Int32, Int32) -> Bool) -> String {
    let path = StringBuilder()
    for j in 0..<down {
      for i in 0..<across {
        if left + i >= 0 && top + j >= 0 && keep(left + i, top + j) {
          path.write_string(
            "M\{i * cell} \{j * cell}h\{cell}v\{cell}h-\{cell}z",
          )
        }
      }
    }
    path.to_string()
  }

  if geometry.num("stage") == 0.0 && !self.filters.is_empty() {
    let n = self.repeat
    loupe.blend("multiply")
    for
      c, color in [
        "#ff5247", "#4fdc6a", "#5490ff", "#3fd9d9", "#e45ad8", "#f0dc4a",
      ] {
      loupe.path(
        squares((i, j) => self.filters[j % n * n + i % n] == c),
        color,
        "",
        0.0,
      )
    }
    // Keep the filters apart in the shadows too.
    loupe.blend("lighter")
    for
      c, color in [
        "#3a0d0a", "#0b3012", "#0c1a3c", "#0a2c2c", "#300e2c", "#302a0a",
      ] {
      loupe.path(
        squares((i, j) => self.filters[j % n * n + i % n] == c),
        color,
        "",
        0.0,
      )
    }
    loupe.blend("source-over")
  }
  loupe.path(squares((_, _) => true), "", "rgba(0,0,0,.45)", 1.0)
  loupe.path(
    "M\{across / 2 * cell} \{down / 2 * cell}h\{cell}v\{cell}h-\{cell}z",
    "",
    "#fff",
    3.0,
  )
  loupe.show(true)
}

///|
fn Inspection::download(self : Inspection, raw : Bool) -> Unit {
  guard self.active() && !self.saving && (raw || self.ready) else { return }
  self.saving = true
  self.lock()
  inspect_status(say("正在导出…", "Exporting…"))
  pool.ask(pool.hands[0], "inspectSave", { "raw": Json::boolean(raw) }, reply => {
    guard self.active() else { return }
    self.saving = false
    self.lock()
    if reply.problem() is Some(problem) {
      inspect_status(problem.message(), error=true)
      return
    }
    let id = self.value("mask").to_int()
    let mask = if id < 0 || raw { "" } else { "-mask-\{id}" }
    let layer = if self.index < 0 { "" } else { "-layer-\{self.index}" }
    let suffix = if raw { ".raw" } else { ".png" }
    let name = file_stem(self.frame.name) + layer + mask + suffix
    let mime = if raw { "application/octet-stream" } else { "image/png" }
    save_parts([reply.get("buffer")], name, mime)
    inspect_status("")
    recover_screen()
  })
}

///|
fn Inspection::key(self : Inspection, e : Js) -> Unit {
  if e.flag("altKey") || e.flag("repeat") || by_id("guide").flag("open") {
    return
  }
  let key = e.str("key").to_lower()
  if key == "o" && !self.saving {
    stop(e)
    by_id("file").call("click")
    return
  }
  if key == "?" {
    by_id("guide").open_dialog()
    return
  }
  if e.flag("ctrlKey") || e.flag("metaKey") {
    if key == "z" || key == "y" {
      stop(e)
      by_id(
        if key == "y" || e.flag("shiftKey") {
          "raw-redo"
        } else {
          "raw-undo"
        },
      ).call("click")
    }
    return
  }
  if key == "escape" {
    if !by_id("raw-divider").flag("hidden") {
      stop(e)
      self.canvas.call("clearComparison")
    }
    return
  }
  guard !self.loading && !self.saving && !self.settings.is_empty() else {
    return
  }
  match key {
    "r" => by_id("raw-reset").call("click")
    "z" => if self.ready { self.canvas.call("toggle") }
    "c" => by_id("raw-compare").call("click")
    "j" => if self.ready { self.canvas.call("warnings") }
    "1" | "2" | "3" | "4" if !self.plain() => {
      let stage = parse_number(key).unwrap_or(4.0).to_int() - 1
      let button = by_id("raw-stage-\{stage}")
      if stage == 0 && button.flag("disabled") {
        // LinearRaw starts with the camera channels already present.
        by_id("raw-stage-1").call("click")
      } else {
        button.call("click")
      }
    }
    _ => ()
  }
}

///|
fn start_inspector() -> Unit {
  label("raw-title", "显影过程", "Development steps")
  hint("raw-close", "返回", "Back")
  hint("raw-png", "保存 PNG", "Save PNG")
  label("raw-png-label", "保存 PNG", "Save PNG")
  hint("raw-undo", "撤销", "Undo")
  hint("raw-redo", "重做", "Redo")
  hint("raw-reset", "还原", "Reset")
  hint("raw-stage", "显影阶段", "Development stage")
  for i in 0..<4 {
    by_id("raw-stage-\{i}").on("click", _ => {
      if inspection.val is Some(v) && v.value("stage") != i.to_double() {
        v.set("stage", i.to_double())
      }
    })
  }
  hint("raw-layer", "图层", "Layer")
  hint("raw-handle", "对比分界", "Split position")
  label("raw-fit", "适应", "Fit")
  hint("raw-full", "实际像素 (Z)", "Actual pixels (Z)")
  hint("raw-in", "放大", "Zoom in")
  hint("raw-out", "缩小", "Zoom out")
  raw_canvas.val = inspection_canvas((x, y, geometry) => {
    if inspection.val is Some(v) {
      v.probe(x, y, geometry)
    }
  })
  let box = by_id("inspector")
  let selector = by_id("raw-layer")
  selector.on("change", _ => {
    if inspection.val is Some(v) {
      v.select(parse_number(selector.str("value")).unwrap_or(-1.0).to_int())
    }
  })
  by_id("raw-undo").on("click", _ => {
    if inspection.val is Some(v) {
      v.recall(-1)
    }
  })
  by_id("raw-redo").on("click", _ => {
    if inspection.val is Some(v) {
      v.recall(1)
    }
  })
  by_id("raw-reset").on("click", _ => {
    if inspection.val is Some(v) {
      let stage = v.value("stage")
      let before = v.probe_geometry()
      v.defaults()
      v.settings["stage"] = stage
      v.apply_settings(before)
    }
  })
  by_id("raw-png").on("click", _ => {
    if inspection.val is Some(v) {
      v.download(false)
    }
  })
  by_id("raw-close").on("click", _ => box.call("close"))
  // Rebuilding the controls after a selection can move focus back to
  // the document. Escape must still clear a split before closing the dialog.
  window().on("keydown", e => {
    if box.flag("open") && inspection.val is Some(v) {
      v.key(e)
    }
  })
  box.on("close", _ => {
    if box.flag("open") {
      return
    }
    if inspection.val is Some(v) {
      v.closed = true
      inspection.val = None
      v.canvas.call("reset")
      by_id("raw-tools").clear()
      if view.session == v.session {
        pool.ask(pool.hands[0], "inspectClose", {}, _ => ())
      }
    }
  })
}

///|
fn open_inspector(frame : Frame, meta : Json) -> Unit {
  let v : Inspection = {
    frame,
    meta,
    session: view.session,
    canvas: raw_canvas.val,
    histories: {},
    index: -1,
    info: meta,
    decode_ms: 0,
    settings: {},
    revision: 0,
    loading: false,
    saving: false,
    rendering: false,
    check_on_ready: false,
    ready: false,
    closed: false,
    step: 0.0,
    filters: [],
    repeat: 0,
    seen: 0.0,
  }
  inspection.val = Some(v)
  let selector = by_id("raw-layer")
  selector.clear()
  raw_option(selector, -1, say("RAW 主图", "Main RAW"))
  for layer in entries(meta, "auxiliary") {
    raw_option(
      selector,
      number_of(layer, "index").to_int(),
      raw_layer_title(layer),
    )
  }
  selector.show(!entries(meta, "auxiliary").is_empty())
  by_id("inspector").open_dialog()
  v.select(-1)
}
