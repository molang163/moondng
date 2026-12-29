// SPDX-License-Identifier: Apache-2.0

///|
/// What the engine reports about an opened file.
priv struct Info {
  width : Int32
  height : Int32
  camera : String
  shot : String
  temperature : Double
  tint : Double
  planes : Int32
  raw_width : Int32
  raw_height : Int32
  channels : Int32
  sample_type : String
  replica_limit : Int32
  camera_step : Int32
}

///|
/// One frame of the film strip.
priv struct Frame {
  number : Int32
  mut name : String
  dated_label : Js?
  file : Js
  cell : Js
  thumb : Js
  mut has_thumb : Bool
  mut saved_thumb : (() -> Unit)?
  /// Camera and size, and the capture time in seconds. Known after a peek.
  mut kind : String
  mut taken : Double
  mut info : Info?
  mut error : EngineError?
  mut edits : @edit.Edits
  /// The embedded recipe's crop, even after local changes or a reset.
  mut recipe_geometry : @edit.Geometry?
  mut recipe_checked : Bool
  mut recalled : Bool
  mut sampling : @edit.Sampling?
  undo : Array[@edit.Edits]
  redo : Array[@edit.Edits]
}

///|
/// Tools that own the pointer above the picture.
#derive(Eq)
priv enum Tool {
  Look
  Crop
  Mask
  Details
}

///|
priv struct App {
  mut chinese : Bool
  frames : Array[Frame]
  mut current : Frame?
  mut tool : Tool
  /// Index into the local adjustments, or -1.
  mut mask : Int32
  mut comparing : Bool
  /// Edits shown for a moment, while the pointer rests on a preset.
  mut trying : @edit.Edits?
  /// The next click on the picture chooses a neutral spot.
  mut picking : Bool
  /// An edit, a history change, or a new request supersedes a pending adjustment.
  mut adjustment : Adjustment?
  /// Mark pixels without detail.
  mut clipping : Bool
  /// The slider that straightens is in use.
  mut turning : Bool
  /// Edits when the pointer went down on a control.
  mut grabbed : @edit.Edits?
  mut copied : @edit.Edits?
  /// Run after every change of the edits or the selected photograph.
  sync : Array[() -> Unit]
}

///|
let app : App = {
  chinese: true,
  frames: [],
  current: None,
  tool: Look,
  mask: -1,
  comparing: false,
  trying: None,
  picking: false,
  adjustment: None,
  clipping: false,
  turning: false,
  grabbed: None,
  copied: None,
  sync: [],
}

///|
/// Text in the language of the interface.
fn say(zh : String, en : String) -> String {
  if app.chinese {
    zh
  } else {
    en
  }
}

///|
/// Leave detail and noise adjustments off until requested. The untouched
/// photograph uses the same development settings as the command line.
fn starting() -> @edit.Edits {
  @edit.Edits::new()
}

///|
fn grayscale() -> Bool {
  app.current is Some({ info: Some({ planes: 1, .. }), .. })
}

///|
fn white_available() -> Bool {
  app.current is Some({ info: Some({ planes: 3, .. }), .. })
}

///|
fn for_photo(e : @edit.Edits) -> @edit.Edits {
  let planes = match app.current {
    Some({ info: Some({ planes, .. }), .. }) => planes
    _ => 0
  }
  @recipe.for_photo(e, planes)
}

///|
fn reset_all() -> Unit {
  if !view.ready {
    return
  }
  app.picking = false
  app.trying = None
  app.mask = -1
  mask_view.adding = Nothing
  use_tool(Look)
  change(starting())
  view.show_all()
}

///|
fn edits() -> @edit.Edits {
  match app.current {
    Some(frame) => frame.edits
    None => starting()
  }
}

///|
fn refresh() -> Unit {
  for act in app.sync {
    act()
  }
}

///|
/// Only explicit edits can hold an export. A hover never registers here.
priv struct Adjustment {
  mut done : (Bool) -> Unit
}

///|
fn discard_adjustment() -> Unit {
  if app.adjustment is Some(job) {
    app.adjustment = None
    (job.done)(false)
  }
}

///|
fn begin_adjustment() -> Adjustment {
  discard_adjustment()
  let job : Adjustment = { done: _ => (), }
  app.adjustment = Some(job)
  job
}

///|
/// Detach before applying the edit: change() cancels any older request.
fn Adjustment::finish(self : Adjustment, apply : () -> Bool) -> Unit {
  guard app.adjustment is Some(job) && physical_equal(self, job) else { return }
  app.adjustment = None
  let applied = apply()
  (self.done)(applied)
}

///|
fn ask_adjustment(
  kind : String,
  fields : Map[String, Json],
  apply : (Js) -> Bool,
) -> Unit {
  let job = begin_adjustment()
  pool.ask(pool.hands[0], kind, fields, reply => {
    job.finish(() => {
      if reply.problem() is Some(problem) {
        refresh()
        notice(problem.message(), photo_only=true)
        return false
      }
      apply(reply)
    })
  })
}

///|
/// Change the edits while a control moves. The picture follows at once, the
/// undo step is recorded when the movement ends.
fn change(edits : @edit.Edits, moving~ : Bool = false) -> Unit {
  guard app.current is Some(frame) else { return }
  discard_adjustment()
  if frame.edits == edits {
    if moving {
      refresh()
    } else {
      settle()
    }
    return
  }
  if app.grabbed is None {
    if moving {
      pause_strip()
    }
    app.grabbed = Some(frame.edits)
  }
  let geometry = frame.edits.geometry != edits.geometry
  frame.edits = edits
  if geometry {
    view.moved()
  }
  if moving {
    // Let the workers render while the controls catch up.
    view.redraw(draft=true)
    refresh()
  } else {
    settle()
  }
}

///|
/// End of a movement: remember the previous state and save the new one.
fn settle() -> Unit {
  guard app.current is Some(frame) else { return }
  if app.grabbed is Some(before) {
    app.grabbed = None
    if before != frame.edits {
      frame.undo.push(before)
      if frame.undo.length() > 200 {
        ignore(frame.undo.remove(0))
      }
      frame.redo.clear()
      frame.save()
    }
  }
  refresh()
  view.redraw()
}

///|
fn undo() -> Unit {
  discard_adjustment()
  guard app.current is Some(frame) && frame.undo.pop() is Some(before) else {
    return
  }
  frame.redo.push(frame.edits)
  frame.restore(before)
}

///|
fn redo() -> Unit {
  guard app.current is Some(frame) && frame.redo.pop() is Some(next) else {
    return
  }
  frame.undo.push(frame.edits)
  frame.restore(next)
}

///|
fn Frame::restore(self : Frame, edits : @edit.Edits) -> Unit {
  discard_adjustment()
  app.grabbed = None
  let geometry = self.edits.geometry != edits.geometry
  self.edits = edits
  crop_frame.recall()
  if app.mask >= edits.locals.length() {
    app.mask = -1
  }
  self.save()
  if geometry {
    view.moved()
  }
  refresh()
  view.redraw()
}

///|
fn Frame::key(self : Frame) -> String {
  // The picker name stays the same before and after reading DateTimeOriginal.
  "moondng-edits:\{self.file.str("name")}:\{self.file.str("size")}:\{self.file.str("lastModified")}"
}

///|
/// Keep the edits in this browser, so the photograph opens the same way next
/// time. The file itself is never changed.
fn Frame::save(self : Frame) -> Unit {
  self.recalled = true
  if !try_store(self.key(), self.edits.to_json().stringify()) {
    notice(
      say(
        "浏览器存不下了，这次调整只在当前页面有效，请先导出配方",
        "This browser is out of storage. These edits last only until you leave. Save the recipe first.",
      ),
      photo_only=true,
    )
  }
}

///|
fn Frame::recall(self : Frame) -> Unit {
  let text = stored(self.key())
  guard !text.is_empty() else { return }
  // Only a valid record can override the adjustments embedded in the DNG.
  let json = @json.parse(text) catch { _ => return }
  guard json is Object(fields) && !fields.is_empty() else { return }
  let (edits, _) = @recipe.adjustments(json) catch { _ => return }
  self.edits = edits
  self.recalled = true
}

///|
fn parse_edits(text : String) -> @edit.Edits {
  @edit.Edits::parse(@json.parse(text) catch { _ => Json::null() })
}

///|
fn field_of(json : Json, key : String) -> Json {
  match json {
    Object(fields) => fields.get(key).unwrap_or(Json::null())
    _ => Json::null()
  }
}

///|
fn number_of(json : Json, key : String) -> Double {
  match field_of(json, key) {
    Number(v, ..) => v
    _ => 0.0
  }
}

///|
fn text_of(json : Json, key : String) -> String {
  match field_of(json, key) {
    String(v) => v
    _ => ""
  }
}

///|
/// "LG Mobile" and "LG-H815" name the brand twice, "Leica Camera AG" is the
/// company behind it. Keep the brand once.
fn camera_name(make : String, model : String) -> String {
  let brand = []
  for word in make.split(" ") {
    let plain = word.to_lower().trim(chars=",.").to_owned()
    if plain
      is ("camera"
      | "ag"
      | "mobile"
      | "imaging"
      | "company"
      | "corporation"
      | "corp"
      | "co"
      | "ltd"
      | "inc"
      | "design"
      | "techwin"
      | "electronics"
      | "eastman") {
      continue
    }
    brand.push(word.to_owned())
  }
  let brand = brand.join(" ")
  if brand.is_empty() || model.to_lower().has_prefix(brand.to_lower()) {
    model
  } else {
    "\{brand} \{model}".trim().to_owned()
  }
}

///|
/// 2026:12:27 15:08:23 is how Exif writes a date.
fn plain_date(date : String) -> String {
  match date.split_once(" ") {
    Some((day, time)) if day.length() == 10 =>
      "\{day.to_owned().replace_all(old=":", new="-")} \{time}"
    _ => date
  }
}

///|
/// Read the engine's report. A failed file gives the reason instead.
fn Info::parse(text : String) -> Result[Info, EngineError] {
  let json = @json.parse(text) catch { _ => Json::null() }
  let error = text_of(json, "error")
  if !error.is_empty() {
    return Err({ reason: error, code: text_of(json, "errorCode"), })
  }
  if number_of(json, "width") == 0.0 {
    return Err({
      reason: say(
        "引擎没有返回照片信息", "The engine returned no picture",
      ),
      code: "",
    })
  }
  let make = text_of(json, "make")
  let model = text_of(json, "model")
  let camera = camera_name(make, model)
  let shot = []
  let time = number_of(json, "exposure_time")
  if time > 0.0 {
    shot.push(
      if time < 0.4 {
        "1/\{to_fixed(1.0 / time, 0)}\u{a0}s"
      } else {
        "\{to_fixed(time, 1)}\u{a0}s"
      },
    )
  }
  if number_of(json, "f_number") > 0.0 {
    shot.push("f/\{to_fixed(number_of(json, "f_number"), 1)}")
  }
  if number_of(json, "iso") > 0.0 {
    shot.push("ISO\u{a0}\{to_fixed(number_of(json, "iso"), 0)}")
  }
  if number_of(json, "focal_length") > 0.0 {
    shot.push("\{to_fixed(number_of(json, "focal_length"), 0)}\u{a0}mm")
  }
  Ok({
    width: number_of(json, "width").to_int(),
    height: number_of(json, "height").to_int(),
    camera,
    shot: shot.join(" · "),
    temperature: number_of(json, "temperature"),
    tint: number_of(json, "tint"),
    planes: number_of(json, "planes").to_int(),
    raw_width: number_of(json, "raw_width").to_int(),
    raw_height: number_of(json, "raw_height").to_int(),
    channels: number_of(json, "channels").to_int(),
    sample_type: text_of(json, "type"),
    replica_limit: number_of(json, "replica_limit").to_int().max(1),
    camera_step: number_of(json, "camera_step").to_int(),
  })
}
