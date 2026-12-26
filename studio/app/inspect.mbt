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
  mut settings : Map[String, Double]
  mut revision : Int32
  mut loading : Bool
  mut saving : Bool
  mut rendering : Bool
  mut pending : Bool?
  mut ready : Bool
  mut draft : Bool
  mut picker : Bool
  mut closed : Bool
}

///|
let inspection : Ref[Inspection?] = Ref(None)

///|
extern "js" fn inspection_canvas(
  probe : (Int32, Int32, Js) -> Unit,
  white : (Int32, Int32) -> Unit,
) -> Js =
  #|(probe, white) => inspectionCanvas(probe, white)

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
  status.say(if error { engine_message(message) } else { message })
  status.mark("error", error)
  status.show(!message.is_empty())
}

///|
fn Inspection::lock(self : Inspection) -> Unit {
  let busy = self.loading || self.saving
  let pending = busy || self.rendering || self.pending is Some(_)
  let history = self.histories.get(self.index)
  let ready = self.ready && !pending
  by_id("raw-layer").set_flag("disabled", pending)
  by_id("raw-tools").set_flag("disabled", busy)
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
    if !self.plain() && number_of(self.info, "color_planes") > 1 {
      by_id("raw-picker").set_flag("disabled", !ready || !self.picker)
    }
  }
  if !ready {
    self.pick(false)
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
    "exposure": 0.0,
    "orientation": 0.0,
    "tone": 0.0,
    "algorithm": 0.0,
    "temperature": 0.0,
    "tint": 0.0,
    "single": 0.0,
    "lens": if field_of(self.info, "lens_optional") is True {
      1.0
    } else {
      0.0
    },
    "brightness": 0.0,
    "saturation": 1.0,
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
  fields["previewEdge"] = int(
    if self.plain() || self.value("mask") >= 0.0 {
      0
    } else {
      900
    },
  )
  // ICC takes over the camera profile. Leave the inactive DNG settings
  // in the undo history for switching back.
  if self.value("stage") == 3.0 && self.value("icc") != 0.0 {
    for key in ["temperature", "tint", "single", "highlights", "look"] {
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
/// A draft can replace a previous draft but never a newer full frame.
fn Inspection::pump(self : Inspection) -> Unit {
  guard !self.rendering && self.pending is Some(draft) else { return }
  self.pending = None
  self.rendering = true
  let revision = self.revision
  let settings = self.request()
  self.lock()
  pool.ask(
    pool.hands[0],
    "inspectRender",
    { "request": Json::string(settings), "draft": Json::boolean(draft) },
    reply => {
      guard self.active() else { return }
      self.rendering = false
      if self.pending is Some(quick) {
        if draft && quick && reply.str("error").is_empty() {
          self.canvas.show_raw(reply, settings)
        }
        self.pump()
        return
      }
      guard revision == self.revision else {
        self.lock()
        return
      }
      let reason = reply.str("error")
      if !reason.is_empty() {
        inspect_status(reason, error=true)
      } else {
        self.canvas.show_raw(reply, settings)
        if !draft {
          self.ready = true
          self.draft = reply.num("draftWidth") > 0.0
          self.picker = reply.flag("profile") &&
            !self.plain() &&
            self.settings["stage"] >= 2.0 &&
            (self.settings["stage"] != 3.0 || self.settings["icc"] == 0.0) &&
            self.settings["mask"] < 0.0
          self.calibration(reply)
        }
        inspect_status("")
      }
      self.lock()
    },
  )
}

///|
fn Inspection::change(self : Inspection, quick~ : Bool = false) -> Unit {
  self.revision += 1
  self.ready = false
  if !quick {
    let h = self.histories[self.index]
    if h.cursor < 0 || h.steps[h.cursor] != self.settings {
      while h.steps.length() > h.cursor + 1 {
        ignore(h.steps.pop())
      }
      h.steps.push(self.settings.copy())
      h.cursor += 1
    }
    self.draft = false
    inspect_status(say("正在显影…", "Rendering…"))
    by_id("raw-point").say(say("指向照片查看原值", "Point at a pixel"))
  } else if !self.draft {
    // A mask or a plain auxiliary image has no editable draft.
    self.lock()
    return
  }
  self.pending = Some(quick)
  self.pump()
}

///|
fn Inspection::recall(self : Inspection, delta : Int32) -> Unit {
  guard self.histories.get(self.index) is Some(h) else { return }
  let next = h.cursor + delta
  guard h.steps.get(next) is Some(settings) else { return }
  h.cursor = next
  self.settings = settings.copy()
  self.tools()
  self.change()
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
  self.pick(false)
  self.canvas.call("reset")
  by_id("raw-tools").clear()
  self.lock()
  inspect_status(say("正在读取…", "Reading…"))
  let masks = entries(self.meta, "auxiliary").any(a => {
    text_of(a, "role") is ("semantic" | "transparency")
  })
  pool.ask(
    pool.hands[0],
    "inspectOpen",
    { "index": int(index) },
    reply => {
      guard self.active() else { return }
      self.loading = false
      let info = @json.parse(reply.str("info")) catch { _ => Json::null() }
      let error = if !reply.str("error").is_empty() {
        reply.str("error")
      } else {
        text_of(info, "error")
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
      if self.histories.get(index) is Some(h) {
        self.settings = h.steps[h.cursor].copy()
      } else {
        self.defaults()
        self.histories[index] = { steps: [], cursor: -1, }
      }
      self.tools()
      self.change()
    },
    key="file",
    value=if index >= 0 || masks { self.frame.file } else { nothing() },
  )
}

///|
fn Inspection::pick(self : Inspection, on : Bool) -> Unit {
  let guide = by_id("raw-pickGuide")
  guide.show(on)
  if on {
    guide.say(
      say("点选一块光照均匀的中灰区域", "Tap a neutral gray area"),
    )
  }
  by_id("raw-surface").mark("picking", on)
  if !self.settings.is_empty() &&
    !self.plain() &&
    number_of(self.info, "color_planes") > 1 {
    by_id("raw-picker").attr("aria-pressed", on.to_string())
  }
}

///|
fn Inspection::white(self : Inspection, x : Int32, y : Int32) -> Unit {
  guard self.ready && self.picker && !self.saving else { return }
  let revision = self.revision
  pool.ask(
    pool.hands[0],
    "inspectWhite",
    {
      "x": int(x),
      "y": int(y),
      "single": Json::boolean(self.value("single") != 0.0),
    },
    reply => {
      guard self.active() && self.revision == revision && !self.saving else {
        return
      }
      let result = @json.parse(reply.str("info")) catch { _ => Json::null() }
      let temperature = number_of(result, "temperature")
      if temperature <= 0.0 {
        self.pick(false)
        inspect_status(
          say(
            "这块区域过暗、过亮或偏色太强。请重新取灰。", "This area is too dark, too bright or strongly colored. Pick another gray.",
          ),
          error=true,
        )
        return
      }
      self.settings["temperature"] = temperature
        .round()
        .clamp(min=1667.0, max=15000.0)
      self.settings["tint"] = number_of(result, "tint")
        .round()
        .clamp(min=-150.0, max=150.0)
      self.tools()
      self.change()
    },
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
fn Inspection::download(self : Inspection, raw : Bool) -> Unit {
  guard self.active() && !self.saving && (raw || self.ready) else { return }
  self.saving = true
  self.lock()
  inspect_status(say("正在导出…", "Exporting…"))
  pool.ask(pool.hands[0], "inspectSave", { "raw": Json::boolean(raw) }, reply => {
    guard self.active() else { return }
    self.saving = false
    self.lock()
    if !reply.str("error").is_empty() {
      inspect_status(reply.str("error"), error=true)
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
  })
}

///|
fn Inspection::key(self : Inspection, e : Js) -> Unit {
  let key = e.str("key").to_lower()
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
    if !by_id("raw-pickGuide").flag("hidden") {
      stop(e)
      self.pick(false)
    } else if !by_id("raw-divider").flag("hidden") {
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
    "z" => by_id("raw-zoom").call("click")
    "c" => by_id("raw-compare").call("click")
    "j" => if self.ready { self.canvas.call("warnings") }
    "w" =>
      if self.picker && self.ready {
        self.pick(by_id("raw-pickGuide").flag("hidden"))
      }
    "1" | "2" | "3" | "4" if !self.plain() => {
      let stage = parse_number(key).unwrap_or(4.0) - 1.0
      let target = if stage == 0.0 &&
        text_of(self.info, "bayer") == "NoCFA" &&
        number_of(self.info, "color_planes") != 1.0 {
        1.0
      } else {
        stage
      }
      if (target == 1.0 || target == 2.0) &&
        number_of(self.info, "color_planes") == 1.0 {
        return
      }
      self.settings["stage"] = target
      self.tools()
      self.change()
    }
    _ => ()
  }
}

///|
fn start_inspector() -> Unit {
  label("raw-title", "检查 RAW", "Inspect RAW")
  label("raw-close", "返回", "Back")
  label("raw-png", "导出 PNG", "Save PNG")
  label("raw-undo", "撤销", "Undo")
  label("raw-redo", "重做", "Redo")
  label("raw-reset", "还原", "Reset")
  hint("raw-layer", "图层", "Layer")
  hint("raw-handle", "对比分界", "Split position")
  hint("raw-in", "放大", "Zoom in")
  hint("raw-out", "缩小", "Zoom out")
  raw_canvas.val = inspection_canvas(
    (x, y, geometry) => if inspection.val is Some(v) { v.probe(x, y, geometry) },
    (x, y) => if inspection.val is Some(v) { v.white(x, y) },
  )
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
      v.defaults()
      v.tools()
      v.change()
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
    settings: {},
    revision: 0,
    loading: false,
    saving: false,
    rendering: false,
    pending: None,
    ready: false,
    draft: false,
    picker: false,
    closed: false,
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
  by_id("inspector").call("showModal")
  v.select(-1)
}
