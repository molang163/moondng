// SPDX-License-Identifier: Apache-2.0

///|
using @recipe {type Area, to_photo}

///|
/// The picture in the middle of the page. Two canvases lie on top of each
/// other: the whole picture at a reduced size, and the visible part in full
/// quality after zooming in. One frame is rendered at a time, always with
/// the newest edits.
priv struct Stage {
  box : Js
  base : Js
  detail : Js
  /// Raised for every opened photograph, so late replies can be dropped.
  mut session : Int32
  /// The hands hold the overview of the current photograph.
  mut ready : Bool
  /// Kept until the first frame is drawn, for workers still starting up.
  mut late_overview : Js?
  /// Late workers may still be opening the file after the first frame.
  mut joining : Int32
  mut decode_ms : Double
  /// Number of hands with a noise measurement for this photo.
  mut sampled : Int32
  /// Hands that can demosaic and render a strip in the same worker.
  /// Late replicas can finish after workers with just the overview.
  mut replicas : Array[Js]
  mut replica_limit : Int32
  mut idle : PendingExport?
  mut step : Int32
  mut sampling : @edit.Sampling
  mut fit : Bool
  /// Screen pixels per finished pixel, and the finished position shown in
  /// the middle.
  mut zoom : Double
  mut center_x : Double
  mut center_y : Double
  mut busy : Bool
  mut want_base : Bool
  mut want_detail : Bool
  mut draft : Bool
  mut reduction : Int32
  mut last_reduction : Int32
  mut frame_ms : Double
  /// What the canvases show.
  mut base_area : Area?
  mut detail_area : Area?
  /// Which tiles the hands hold, to render again without fetching them.
  mut tiles : String
  counts : FixedArray[Double]
  mut counted : Double
  /// Run after the whole picture has been drawn.
  drawn : Array[() -> Unit]
  /// Run after zooming or moving the picture.
  placed : Array[() -> Unit]
}

///|
let view : Stage = {
  box: by_id("stage"),
  base: by_id("base"),
  detail: by_id("detail"),
  session: 0,
  ready: false,
  late_overview: None,
  joining: 0,
  decode_ms: 0.0,
  sampled: 0,
  replicas: [],
  replica_limit: 1,
  idle: None,
  step: 1,
  sampling: { width: 1.0, height: 1.0, touch: false, },
  fit: true,
  zoom: 1.0,
  center_x: 0.0,
  center_y: 0.0,
  busy: false,
  want_base: false,
  want_detail: false,
  draft: false,
  reduction: 0,
  last_reduction: 1,
  frame_ms: 0.0,
  base_area: None,
  detail_area: None,
  tiles: "",
  counts: FixedArray::make(1024, 0.0),
  counted: 0.0,
  drawn: [],
  placed: [],
}

///|
/// The edits to show. Cropping shows the whole photograph around the frame,
/// and the comparison shows it without any adjustment.
fn shown() -> @edit.Edits {
  let now = app.trying.unwrap_or(edits())
  let now = if app.comparing {
    { ..starting(), geometry: now.geometry, }
  } else {
    now
  }
  if app.tool == Crop {
    { ..now, geometry: now.geometry.uncropped(), }
  } else {
    now
  }
}

///|
/// Size of the opened photograph, before cropping.
fn photo_size() -> (Int32, Int32) {
  match app.current {
    Some({ info: Some(info), .. }) => (info.width, info.height)
    _ => (3, 2)
  }
}

///|
/// The part of the finished plane that shows the photograph.
fn extent() -> Area {
  let g = shown().geometry
  let (width, height) = photo_size()
  let (w, h) = g.output_size(width, height)
  let w = w.to_double()
  let h = h.to_double()
  if app.tool != Crop || g.angle == 0.0 {
    return { x: 0.0, y: 0.0, width: w, height: h, }
  }
  // The straightened photograph sticks out at the corners.
  let t = g.angle.abs() * @math.PI / 180.0
  let across = w * @math.cos(t) + h * @math.sin(t)
  let down = w * @math.sin(t) + h * @math.cos(t)
  { x: (w - across) / 2.0, y: (h - down) / 2.0, width: across, height: down, }
}

///|
/// Photograph position to finished position.
fn from_photo(m : @edit.Mapping, x : Double, y : Double) -> (Double, Double) {
  let size = m.a * m.d - m.b * m.c
  let u = x - m.tx
  let v = y - m.ty
  ((m.d * u - m.b * v) / size, (m.a * v - m.c * u) / size)
}

///|
fn mapping() -> @edit.Mapping {
  let (width, height) = photo_size()
  shown().geometry.mapping(width, height)
}

///|
/// Finished position under a pointer.
fn Stage::pointed(self : Stage, event : Js) -> (Double, Double) {
  let k = pixel_ratio() / self.zoom
  (
    self.center_x +
    (event.num("clientX") - self.box.box_left() - self.box.box_width() / 2.0) *
    k,
    self.center_y +
    (event.num("clientY") - self.box.box_top() - self.box.box_height() / 2.0) *
    k,
  )
}

///|
/// Place of a finished position inside the stage in CSS pixels.
fn Stage::on_screen(self : Stage, x : Double, y : Double) -> (Double, Double) {
  let k = self.zoom / pixel_ratio()
  (
    self.box.box_width() / 2.0 + (x - self.center_x) * k,
    self.box.box_height() / 2.0 + (y - self.center_y) * k,
  )
}

///|
/// Space in device pixels for the fitted photograph.
fn Stage::fit_pixels(self : Stage) -> (Double, Double) {
  let space = if app.tool is (Look | Details) {
    if touch_screen() {
      4.0
    } else {
      20.0
    }
  } else if touch_screen() {
    24.0
  } else {
    44.0
  }
  let k = pixel_ratio()
  (
    (self.box.box_width() - 2.0 * space).max(40.0) * k,
    (self.box.box_height() - 2.0 * space).max(40.0) * k,
  )
}

///|
/// The zoom that shows everything, leaving some space around the picture.
fn Stage::fitting(self : Stage) -> Double {
  let area = extent()
  let (across, down) = self.fit_pixels()
  (across / area.width).min(down / area.height).min(2.0)
}

///|
/// Update zoom and center after the photograph, its crop or the window
/// changed.
fn Stage::arrange(self : Stage) -> Unit {
  let area = extent()
  page().style("--photo-ratio", (area.height / area.width).to_string())
  let least = self.fitting()
  if self.fit || self.zoom <= least {
    self.fit = true
    self.zoom = least
    self.center_x = area.x + area.width / 2.0
    self.center_y = area.y + area.height / 2.0
  } else {
    // Keep the picture in sight.
    let half_x = self.box.box_width() * pixel_ratio() / self.zoom / 2.0
    let half_y = self.box.box_height() * pixel_ratio() / self.zoom / 2.0
    fn limit(center : Double, half : Double, low : Double, size : Double) {
      if 2.0 * half >= size {
        low + size / 2.0
      } else {
        center.clamp(min=low + half, max=low + size - half)
      }
    }

    self.center_x = limit(self.center_x, half_x, area.x, area.width)
    self.center_y = limit(self.center_y, half_y, area.y, area.height)
  }
  self.place()
}

///|
/// Move the canvases to where their content belongs.
fn Stage::place(self : Stage) -> Unit {
  let k = pixel_ratio()
  fn put(canvas : Js, area : Area?) {
    match area {
      None => canvas.show(false)
      Some(a) => {
        let (x, y) = self.on_screen(a.x, a.y)
        canvas.show(true)
        canvas.style("left", "\{(x * k).round() / k}px")
        canvas.style("top", "\{(y * k).round() / k}px")
        canvas.style("width", "\{a.width * self.zoom / k}px")
        canvas.style("height", "\{a.height * self.zoom / k}px")
        canvas.mark("pixels", self.zoom >= 3.0)
        canvas.style("clip-path", outline(a))
      }
    }
  }

  put(self.base, self.base_area)
  put(self.detail, if self.fit { None } else { self.detail_area })
  for act in self.placed {
    act()
  }
}

///|
/// While cropping, hide the plane around the straightened photograph.
fn outline(area : Area) -> String {
  if app.tool != Crop || edits().geometry.angle == 0.0 {
    return "none"
  }
  let m = mapping()
  let (width, height) = photo_size()
  let w = width.to_double()
  let h = height.to_double()
  let corners = [(0.0, 0.0), (w, 0.0), (w, h), (0.0, h)].map(p => {
    let (x, y) = from_photo(m, p.0, p.1)
    "\{(x - area.x) / area.width * 100.0}% \{(y - area.y) / area.height * 100.0}%"
  })
  "polygon(\{corners.join(",")})"
}

///|
/// The crop or orientation changed.
fn Stage::moved(self : Stage) -> Unit {
  self.detail_area = None
  self.tiles = ""
  self.arrange()
}

///|
fn Stage::zoom_to(self : Stage, zoom : Double, x : Double, y : Double) -> Unit {
  if !self.ready {
    return
  }
  let zoom = zoom.min(16.0)
  let before = self.zoom
  // Keep the finished position under the pointer where it is.
  self.center_x = x + (self.center_x - x) * before / zoom
  self.center_y = y + (self.center_y - y) * before / zoom
  self.zoom = zoom
  self.fit = false
  self.arrange()
  if !self.fit {
    self.want_detail = true
  }
  self.pump()
  refresh()
}

///|
fn Stage::show_all(self : Stage) -> Unit {
  self.fit = true
  self.arrange()
  self.want_base = true
  self.pump()
  refresh()
}

///|
/// Ask for new pixels. While a control moves, `draft` allows shortcuts.
fn Stage::redraw(self : Stage, draft~ : Bool = false) -> Unit {
  self.draft = draft
  // The detail covers the viewport. Refresh the hidden overview and its
  // histogram once the finger stops moving.
  self.want_base = !draft || self.fit || !touch_screen()
  self.want_detail = !self.fit
  self.pump()
}

///|
// Reduce only the raster, keeping the layout and scene at full size.
fn Stage::draft_step(self : Stage, width : Int32, height : Int32) -> Int32 {
  let pixels = width * height
  let hands = pool.hands.length()
  // Start with about one small picture per worker. Below a third of
  // full size, leave at least one such picture across all the workers.
  let target = 40_000
  let mut step = self.reduction
  if step == 0 {
    step = 2
    while step < 6 && pixels > target * hands * step * step {
      step += 1
    }
    self.reduction = step
  }
  while step > 3 && pixels < target * step * step {
    step -= 1
  }
  if width.min(height) >= hands * step {
    step
  } else {
    1
  }
}

///|
fn Stage::pace(self : Stage, step : Int32, start : Double) -> Unit {
  // The first frame at a new size includes preparing its linear pixels.
  // Don't let that cost trigger another resize. Leave part of each 16.7 ms
  // frame for input, layout and compositing. Moving from a third to half
  // size costs 2.25 times as many pixels.
  if self.last_reduction != step {
    self.frame_ms = 8.0
  } else if step > 1 {
    // A single fast or late reply should not change the resolution.
    self.frame_ms = (3.0 * self.frame_ms + (now() - start).min(20.0)) / 4.0
    if self.frame_ms > 11.5 {
      self.reduction = (step + 1).min(6)
    } else if self.frame_ms < 4.0 {
      self.reduction = (step - 1).max(2)
    }
  }
  self.last_reduction = step
}

///|
fn Stage::pump(self : Stage) -> Unit {
  if self.busy || !self.ready || app.current is None {
    return
  }
  let current = edits()
  if self.sampled < pool.hands.length() &&
    (current.noise > 0.0 || current.color_noise > 0.0) {
    self.busy = true
    self.measure_noise()
    return
  }
  // Finish the queued edit of the displayed photo before starting its
  // export. A batch can go straight to work on newly opened photos.
  let pending = self.want_base || (self.want_detail && !self.fit)
  if self.idle is Some(job) && (!pending || !job.selected) {
    self.idle = None
    (job.run)()
    return
  }
  if exporter.running && self.idle is None {
    return
  }
  if self.want_detail && !self.fit {
    self.want_detail = false
    self.busy = true
    self.render_detail()
  } else if self.want_base {
    self.want_base = false
    self.busy = true
    self.render_base()
  }
}

///|
/// Shares of a picture, one for each hand, as position and size. Each needs
/// `margin` pixels more on every side, so narrow strips would waste work.
fn shares(
  width : Int32,
  height : Int32,
  count : Int32,
  margin : Int32,
) -> Array[(Int32, Int32, Int32, Int32)] {
  let mut across = 1
  let mut least = 0x7fffffff
  for n in 1..<=count {
    if count % n == 0 {
      let work = (width / n + 2 * margin) * (height * n / count + 2 * margin)
      if work < least {
        least = work
        across = n
      }
    }
  }
  let down = count / across
  let list = []
  for j in 0..<down {
    let y = height * j / down
    let rows = height * (j + 1) / down - y
    for i in 0..<across {
      let x = width * i / across
      let columns = width * (i + 1) / across - x
      if rows > 0 && columns > 0 {
        list.push((x, y, columns, rows))
      }
    }
  }
  list
}

///|
/// The JSON text of a render request, with the edits already written out.
fn request(
  edits : String,
  x : Double,
  y : Double,
  width : Int32,
  height : Int32,
  scale : Double,
  more : String,
) -> Json {
  Json::string(
    "{\"edits\":\{edits},\"x\":\{x},\"y\":\{y},\"width\":\{width},\"height\":\{height},\"scale\":\{scale}\{more}}",
  )
}

///|
fn Stage::options(self : Stage) -> String {
  let mask = if app.tool == Mask && mask_view.shown && !app.comparing {
    app.mask + 1
  } else {
    0
  }
  "\{if self.draft { ",\"draft\":1" } else { "" }},\"mask\":\{mask}\{if app.clipping { ",\"clip\":1" } else { "" }}"
}

///|
/// Render the whole picture at the size it has on the screen.
fn Stage::render_base(self : Stage, warm~ : Bool = false) -> Unit {
  let session = self.session
  let area = extent()
  // arrange() already fitted the picture on open, resize and crop. During
  // a drag a fresh measurement would force layout after every input event.
  let fit = if (self.draft || warm) && self.fit {
    self.zoom
  } else {
    self.fitting()
  }
  // Keep the analysis grid unchanged so that export colors are identical.
  let fit = if low_memory {
    fit.min(720.0 / area.width.max(area.height))
  } else {
    fit
  }
  let full = fit.min(1.0 / self.step.to_double())
  let w = (area.width * full).ceil().to_int().max(1)
  let h = (area.height * full).ceil().to_int().max(1)
  // Leave the desktop's 1:1 view and hovered presets at full resolution.
  let touch = touch_screen()
  let dragging = self.draft && (touch || app.grabbed is Some(_))
  let step = if (warm || dragging) && (touch || (self.fit && w * h > 200_000)) {
    self.draft_step(w, h)
  } else {
    1
  }
  if warm && step == 1 {
    return
  }
  let scale = full / step.to_double()
  let width = (w + step / 2) / step
  let height = (h + step / 2) / step
  let start = now()
  let now = shown()
  let text = now.to_json().stringify()
  let cache = if step > 1 { 3 } else { 0 }
  // The histogram and curve are painted at 10 Hz during a drag.
  let histogram = !warm && (step == 1 || start - self.counted >= 100.0)
  let options = if warm { ",\"draft\":1" } else { self.options() }
  let more = "\{options},\"slot\":0,\"cache\":\{cache},\"histogram\":\{if histogram { 1 } else { 0 }}"
  let list = shares(width, height, pool.hands.length(), now.margin(scale))
  gather(
    list.length(),
    (i, act) => {
      let (x, y, columns, rows) = list[i]
      pool.ask(
        pool.hands[i],
        "render",
        {
          "request": request(
            text,
            area.x + x.to_double() / scale,
            area.y + y.to_double() / scale,
            columns,
            rows,
            scale,
            more,
          ),
          "histogram": Json::boolean(histogram),
          "warm": Json::boolean(warm),
        },
        act,
      )
    },
    replies => {
      if warm || session != self.session {
        return
      }
      self.busy = false
      if failed(replies) is Some(error) {
        finish_open()
        fill_strip()
        notice(error.message(), photo_only=true)
        self.pump()
        return
      }
      self.base.resize(width, height)
      if histogram {
        self.counted = start
        self.counts.fill(0.0)
      }
      for i, reply in replies {
        let (x, y, columns, _) = list[i]
        self.base.put(reply.get("buffer"), x, y, columns)
        if histogram {
          add_counts(self.counts, reply.get("histogram"))
        }
      }
      // Rounding the backing bitmap to whole pixels must not resize the
      // photograph when the last band replaces the embedded preview.
      if step == 1 || app.tool != Look || self.base_area != Some(area) {
        self.base_area = Some(area)
        self.place()
      }
      finish_open()
      for act in self.drawn {
        act()
      }
      self.pace(step, start)
      if self.late_overview is Some(tile) {
        self.late_overview = None
        self.expand(tile)
      }
      self.pump()
    },
  )
}

///|
/// Render what the stage shows from full-size pixels.
fn Stage::render_detail(self : Stage) -> Unit {
  let session = self.session
  let area = extent()
  let scale = self.zoom.min(1.0)
  let half_x = self.box.box_width() * pixel_ratio() / self.zoom / 2.0
  let half_y = self.box.box_height() * pixel_ratio() / self.zoom / 2.0
  let left = (self.center_x - half_x).max(area.x).floor()
  let top = (self.center_y - half_y).max(area.y).floor()
  let right = (self.center_x + half_x).min(area.x + area.width)
  let bottom = (self.center_y + half_y).min(area.y + area.height)
  let width = ((right - left) * scale).ceil().to_int().max(1)
  let height = ((bottom - top) * scale).ceil().to_int().max(1)
  let reduction = if self.draft && touch_screen() {
    self.draft_step(width, height)
  } else {
    1
  }
  let selected = shown()
  let text = selected.to_json().stringify()
  let more = "\{self.options()},\"slot\":1,\"cache\":1"
  let margin = selected.margin(scale)
  let list = shares(width, height, pool.hands.length(), margin)
  let render = () => {
    let start = now()
    fn edge(n : Int32) -> Int32 {
      (n + reduction / 2) / reduction
    }
    // Round shared boundaries once, so adjacent workers neither overlap
    // nor leave a gap even when the viewport has an odd number of pixels.
    let smaller = scale / reduction.to_double()
    gather(
      list.length(),
      (i, act) => {
        let (x, y, columns, rows) = list[i]
        pool.ask(
          pool.hands[i],
          "render",
          {
            "request": request(
              text,
              left + edge(x).to_double() / smaller,
              top + edge(y).to_double() / smaller,
              edge(x + columns) - edge(x),
              edge(y + rows) - edge(y),
              smaller,
              more,
            ),
            "histogram": false,
          },
          act,
        )
      },
      replies => {
        if session != self.session {
          return
        }
        self.busy = false
        if failed(replies) is Some(error) {
          self.tiles = ""
          notice(error.message(), photo_only=true)
          self.pump()
          return
        }
        self.detail.resize(edge(width), edge(height))
        for i, reply in replies {
          let (x, y, columns, _) = list[i]
          self.detail.put(
            reply.get("buffer"),
            edge(x),
            edge(y),
            edge(x + columns) - edge(x),
          )
        }
        self.detail_area = Some({
          x: left,
          y: top,
          width: width.to_double() / scale,
          height: height.to_double() / scale,
        })
        self.place()
        self.pace(reduction, start)
        self.pump()
        // If only the zoomed layer was lost on export, there will be
        // no overview callback to restart the new session's thumbnails.
        if !self.busy && looks_of.val.is_empty() {
          schedule_looks()
        }
      },
    )
  }
  let tiles = "\{selected.geometry.to_json().stringify()} \{left} \{top} \{width} \{height} \{scale} \{margin}"
  if self.tiles == tiles {
    render()
    return
  }
  self.tiles = tiles
  let step = (1.0 / scale + 0.001).to_int().max(1)
  let m = mapping()
  let around = margin.to_double() / scale
  let parts = list.map(p => {
    let (x, y, columns, rows) = p
    @recipe.tile_for(
      photo_size(),
      m,
      {
        x: left + x.to_double() / scale - around,
        y: top + y.to_double() / scale - around,
        width: columns.to_double() / scale + 2.0 * around,
        height: rows.to_double() / scale + 2.0 * around,
      },
      step,
    )
  })
  fetch_tiles(
    parts,
    step,
    ahd=scale >= 1.0,
    tiles => {
      if session != self.session {
        return
      }
      gather(
        tiles.length(),
        (i, act) => give_scene(pool.hands[i], tiles[i], 1, act),
        replies => {
          if session != self.session {
            return
          }
          if failed(replies) is Some(error) {
            self.busy = false
            self.tiles = ""
            notice(error.message(), photo_only=true)
            self.pump()
          } else {
            render()
          }
        },
      )
    },
    error => {
      if session == self.session {
        self.busy = false
        self.tiles = ""
        notice(error.message(), photo_only=true)
        self.pump()
      }
    },
  )
}

///|
/// Cut parts of the photograph out of the decoded file, averaging `step` ×
/// `step` pixels.
fn fetch_tiles(
  parts : Array[(Int32, Int32, Int32, Int32)],
  step : Int32,
  act : (Array[Js]) -> Unit,
  fail : (EngineError) -> Unit,
  ahd~ : Bool = false,
  overview~ : Bool = false,
  camera_step~ : Int32 = 0,
  hdr~ : Bool = false,
  worker~ : Int32 = 0,
  buffer~ : Js = nothing(),
) -> Unit {
  // The rectangle around all of them is worked out only once.
  let mut left = parts[0].0
  let mut top = parts[0].1
  let mut right = 0
  let mut bottom = 0
  for part in parts {
    let (x, y, width, height) = part
    left = left.min(x)
    top = top.min(y)
    right = right.max(x + width)
    bottom = bottom.max(y + height)
  }
  fn rectangle(
    x : Int32,
    y : Int32,
    width : Int32,
    height : Int32,
  ) -> Map[String, Json] {
    { "x": int(x), "y": int(y), "width": int(width), "height": int(height) }
  }

  let fields = rectangle(left, top, right - left, bottom - top)
  fields["step"] = int(step)
  fields["ahd"] = Json::boolean(ahd)
  fields["overview"] = Json::boolean(overview)
  if camera_step > 0 {
    fields["cameraStep"] = int(camera_step)
  }
  // Each part then also holds a `linear` copy with the highlights above white.
  fields["ultraHdr"] = Json::boolean(hdr)
  let transfers = if overview && pool.starting == 0 && pool.ready.length() == 1 {
    []
  } else {
    parts
  }
  fields["parts"] = Json::array(
    transfers.map(p => Json::object(rectangle(p.0, p.1, p.2, p.3))),
  )
  pool.ask(
    pool.hands[worker],
    "tile",
    fields,
    key="buffer",
    value=buffer,
    give=true,
    reply => {
      if reply.problem() is Some(error) {
        fail(error)
      } else {
        act(Array::makei(transfers.length(), i => reply.get("parts").at(i)))
      }
    },
  )
}

///|
/// Transfer a detail or the last copy of a shared overview.
fn give_scene(
  hand : Js,
  tile : Js,
  slot : Int32,
  act : (Js) -> Unit,
  copy~ : Bool = false,
  recycle~ : Bool = false,
) -> Unit {
  fn field(key : String) {
    Json::number(tile.num(key))
  }

  pool.ask(
    hand,
    "scene",
    {
      "slot": int(slot),
      "recycle": Json::boolean(recycle),
      "x": field("x"),
      "y": field("y"),
      "width": field("width"),
      "height": field("height"),
      "step": field("step"),
    },
    act,
    key="buffer",
    value=tile.get("buffer"),
    linear=tile.get("linear"),
    give=!copy,
  )
}

///|
fn Frame::processing_size(self : Frame) -> String {
  match self.info {
    Some(info) => "\{info.width}×\{info.height}"
    None => file_size(self.file.num("size"))
  }
}

///|
/// A batch keeps its marker until the last file has been saved.
fn finish_open() -> Unit {
  if page().matches(".waiting") {
    page().mark("waiting", false)
    if !exporter.running && !merge.running && view.joining == 0 {
      processing("")
    }
  }
}

///|
/// Open a photograph of the film strip and run `act` when it can be used.
fn Stage::open(
  self : Stage,
  frame : Frame,
  act? : PendingExport,
  on_error? : (String) -> Unit,
) -> Unit {
  finish_control()
  // A warning about the previous picture no longer applies. Import
  // summaries and the button for sharing a saved file stay available.
  let message = by_id("notice")
  if message.matches(".photo-only") {
    message.show(false)
    message.clear()
  }
  processing(frame.processing_size())
  pause_strip()
  pool.join = None
  // A batch opens the next file only after the previous download was
  // handed to the browser. Never replace workers in the middle of an export.
  if !exporter.running || (act is Some(_) && !self.busy) {
    pool.retire_large(frame)
  }
  pool.hands = []
  self.replicas = []
  self.session += 1
  let session = self.session
  self.ready = false
  self.late_overview = None
  self.joining = 0
  self.busy = false
  self.reduction = 0
  self.last_reduction = 1
  self.sampled = 0
  self.idle = act
  frame.error = None
  self.want_base = false
  self.want_detail = false
  self.base_area = None
  self.detail_area = None
  self.tiles = ""
  self.fit = true
  gesture.points.clear()
  gesture.tool = false
  mask_view.adding = Nothing
  mask_view.start = None
  mask_view.grab = 0
  mask_view.listed = ""
  app.picking = false
  app.trying = None
  crop_frame.clear()
  by_id("compare").mark("on", false)
  by_id("original").show(false)
  self.box.style("cursor", "")
  app.current = Some(frame)
  camera.leave()
  first_click.val = None
  app.tool = Look
  app.mask = -1
  app.comparing = false
  app.grabbed = None
  page().mark("open", true)
  page().mark("waiting", true)
  show_progress(0.0)
  self.place()
  refresh()
  fn fail(reason : EngineError) {
    if session != self.session {
      return
    }
    // A late embedded preview or decoded block must not revive this frame.
    self.session += 1
    self.idle = None
    self.base_area = None
    self.place()
    frame.error = Some(reason)
    finish_open()
    fill_strip()
    refresh()
    if on_error is Some(send) {
      send(reason.message())
    }
  }
  pool.when_ready(
    () => {
      guard session == self.session else { return }
      pool.hands = pool.ready.copy()
      self.read_photo(frame, session, fail)
    },
    on_error=reason => fail({ code: "", reason, }),
  )
}

///|
fn Stage::read_photo(
  self : Stage,
  frame : Frame,
  session : Int32,
  fail : (EngineError) -> Unit,
) -> Unit {
  // The first hand looks for the camera's preview, which can be shown long
  // before the sensor data is decoded.
  pool.ask(
    pool.hands[0],
    "peek",
    {
      "edge": int(
        if low_memory {
          640
        } else if touch_screen() {
          1000
        } else {
          1600
        },
      ),
    },
    reply => {
      if session != self.session {
        return
      }
      if Info::parse(reply.str("note")) is Ok(info) {
        if frame.info is None {
          frame.info = Some(info)
        }
        processing(frame.processing_size())
        let note = @json.parse(reply.str("note")) catch { _ => Json::null() }
        camera.offered = field_of(note, "camera_look") is True
        frame.show_picture(reply, (picture, turn) => {
          guard session == self.session else { return }
          if camera.offered {
            camera.picture.paint_turned(picture, turn, 240)
            if camera.picture.lost_picture() {
              // Safari may lose even the first draw. Decode a fresh source
              // once, before keeping a transparent copy for every restore.
              frame.show_picture(reply, (fresh, orientation) => {
                guard session == self.session else { return }
                camera.picture.paint_turned(fresh, orientation, 240)
                camera.restore = camera.picture.save_swatch()
              })
            } else {
              camera.restore = camera.picture.save_swatch()
            }
          }
          if self.base_area is None &&
            page().matches(".waiting") &&
            app.tool == Look {
            let area = extent()
            let limit = if low_memory { 720.0 } else { 1600.0 }
            let scale = self.zoom.min(limit / area.width.max(area.height))
            let height = (area.height * scale).ceil().to_int().max(1)
            // A preview written with a recipe already shows its crop. If a
            // local edit needs pixels outside that crop, keep the progress bar.
            if field_of(note, "rendered") is True &&
              frame.recipe_geometry != Some(@edit.Geometry::whole()) {
              guard frame.recipe_geometry == Some(frame.edits.geometry) else {
                return
              }
              self.base.paint_turned(picture, turn, height)
            } else {
              let (w, h) = photo_size()
              self.base.paint_turned(
                picture,
                turn,
                height,
                photo=(w, h, frame.edits.geometry),
              )
            }
            self.base_area = Some(area)
            self.place()
          }
        })
        self.arrange()
        refresh()
      }
    },
    key="file",
    value=frame.file,
  )
  let started = now()
  gather(
    pool.hands.length(),
    (i, receive) => {
      // The first hand still holds the file it inspected for the preview.
      let file = if i == 0 { nothing() } else { frame.file }
      pool.ask(
        pool.hands[i],
        "open",
        {
          "pixels": Json::boolean(i == 0),
          "workers": int(pool.hands.length()),
          // Extra U16 samples to fit 96 MiB on touch and 384 MiB on desktop.
          "extra": int(if touch_screen() { 50331648 } else { 201326592 }),
        },
        receive,
        key="file",
        value=file,
      )
    },
    replies => {
      if session != self.session {
        return
      }
      if failed(replies) is Some(error) {
        fail(error)
        return
      }
      match Info::parse(replies[0].str("info")) {
        Err(reason) => fail(reason)
        Ok(info) => {
          frame.info = Some(info)
          processing(frame.processing_size())
          self.arrange()
          refresh()
          if self.idle is None && app.frames.length() > 1 {
            // Reserve the final width before scrolling past the 3:2 placeholder.
            if !frame.has_thumb {
              frame.thumb.resize(thumb_width(extent()), 128)
            }
            frame.cell.call("scrollIntoView")
          }
          let blocks = replies[0].num("blocks").to_int()
          self.replica_limit = info.replica_limit
          let n = self.replica_limit.min(pool.hands.length())
          self.replicas = pool.hands[:n].to_owned()
          self.decode_blocks(
            frame.file,
            blocks,
            if touch_screen() && pool.hands.length() >= 3 && info.channels > 1 {
              1
            } else {
              0
            },
            session,
            () => {
              self.decode_ms = now() - started
              self.fetch_overview(info, frame.sampling, session, fail)
            },
            fail,
          )
        }
      }
    },
  )
}

///|
/// Keep at most one decoded batch per hand in flight. The source publishes
/// the picture only after acknowledging the last block, in any order.
fn Stage::decode_blocks(
  self : Stage,
  file : Js,
  count : Int32,
  first : Int32,
  session : Int32,
  done : () -> Unit,
  fail : (EngineError) -> Unit,
) -> Unit {
  if count == 0 {
    done()
    return
  }
  let mut next = 0
  let mut remaining = count
  fn work(worker : Int32) {
    if next >= count {
      return
    }
    let index = next
    next += 1
    // Keep a hand's own blocks in place and send only the remaining copies.
    let replicas = self.replicas.length()
    let keep = worker < replicas
    let copies = if keep { replicas - 1 } else { replicas }
    fn assembled(replies : Array[Js]) {
      if self.session != session {
        return
      }
      if failed(replies) is Some(reason) {
        fail(reason)
        return
      }
      remaining -= 1
      show_progress((count - remaining).to_double() / count.to_double())
      if remaining == 0 {
        done()
      } else {
        work(worker)
      }
    }
    pool.ask(
      pool.hands[worker],
      "decode",
      {
        "index": int(index),
        "keep": Json::boolean(keep),
        "send": Json::boolean(copies > 0),
      },
      reply => {
        if self.session != session {
          return
        }
        if reply.problem() is Some(error) {
          fail(error)
          return
        }
        if copies == 0 {
          assembled([])
          return
        }
        gather(
          copies,
          (i, receive) => {
            // Transfer the buffer after the other workers have copied it.
            let target = if i >= worker { i + 1 } else { i }
            pool.ask(
              pool.hands[target],
              "assemble",
              { "index": int(index) },
              receive,
              key="buffer",
              value=reply.get("buffer"),
              give=i + 1 == copies,
            )
          },
          assembled,
        )
      },
      key="file",
      value=file,
    )
  }
  for i in first..<pool.hands.length() {
    work(i)
  }
}

///|
/// Some cameras pad a 3:2 photograph to 4:3 with black rows at just
/// one end. Measure a one-pixel-wide strip along the surplus axis. Only
/// trust the borders if together they explain the aspect ratio mismatch.
fn preview_span(
  source : Js,
  turn : Int32,
  w : Int32,
  h : Int32,
  across~ : Bool,
  visible : Double,
) -> (Double, Double) {
  let size = if across { w } else { h }
  let spare = size.to_double() - visible
  if spare >= 2.0 {
    let (width, height) = if across { (w, 1) } else { (1, h) }
    let strip = canvas(width, height)
    strip.draw_turned(source, turn, width, height, [
      width.to_double() / w.to_double(),
      0.0,
      0.0,
      height.to_double() / h.to_double(),
      0.0,
      0.0,
    ])
    let pixels = strip.read_pixels()
    fn black(i : Int32) -> Bool {
      let at = i * 4
      pixels[at] + pixels[at + 1] + pixels[at + 2] < 24
    }
    let mut first = 0
    let mut end = size
    while first < end && black(first) {
      first += 1
    }
    while end > first && black(end - 1) {
      end -= 1
    }
    let span = (end - first).to_double()
    if span > 0.0 && (span - visible).abs() <= 1.0 {
      return (first.to_double(), span)
    }
  }
  (spare / 2.0, visible)
}

///|
/// Fit the oriented preview to the visible photograph before applying
/// the saved crop. Filmstrip thumbnails keep their own shape.
fn Js::paint_turned(
  self : Js,
  source : Js,
  turn : Int32,
  height : Int32,
  photo? : (Int32, Int32, @edit.Geometry),
) -> Unit {
  let w = source.num("width").to_int()
  let h = source.num("height").to_int()
  let (w, h) = if turn > 4 { (h, w) } else { (w, h) }
  let (pw, ph, crop) = photo.unwrap_or((w, h, @edit.Geometry::whole()))
  let (width, rows) = crop.output_size(pw, ph)
  let k = (pw.to_double() / w.to_double()).max(ph.to_double() / h.to_double())
  let (left, across) = preview_span(
    source,
    turn,
    w,
    h,
    across=true,
    pw.to_double() / k,
  )
  let (top, down) = preview_span(
    source,
    turn,
    w,
    h,
    across=false,
    ph.to_double() / k,
  )
  let kx = pw.to_double() / across
  let ky = ph.to_double() / down
  let scale = (1.0 / k).min(height.to_double() / rows.to_double())
  let columns = (width.to_double() * scale).round().to_int().max(1)
  let lines = (rows.to_double() * scale).round().to_int().max(1)
  let sx = columns.to_double() / width.to_double()
  let sy = lines.to_double() / rows.to_double()
  let m = crop.mapping(pw, ph)
  let (x, y) = from_photo(m, -left * kx, -top * ky)
  // The inverse of the rotation and mirror is their transpose.
  self.draw_turned(source, turn, columns, lines, [
    sx * kx * m.a,
    sy * kx * m.b,
    sx * ky * m.c,
    sy * ky * m.d,
    sx * x,
    sy * y,
  ])
}

///|
/// Decode the preview in a reply to `peek` and pass it on with its
/// orientation. Does nothing without a preview.
fn Frame::show_picture(
  self : Frame,
  reply : Js,
  act : (Js, Int32) -> Unit,
) -> Unit {
  let note = @json.parse(reply.str("note")) catch { _ => Json::null() }
  self.use_note(note)
  // Read recipes with the filmstrip, before a batch export selects the
  // edited photos. A local change, even a reset, takes precedence.
  let text = reply.str("recipe")
  if self.recipe_geometry is None && !text.is_empty() {
    let recipe = @json.parse(text) catch { _ => Json::null() }
    let saved = @edit.Edits::parse(field_of(recipe, "edits"))
    self.recipe_geometry = Some(saved.geometry)
    self.sampling = @json.from_json(field_of(recipe, "sampling")) catch {
      _ => None
    }
    if !self.recalled {
      self.edits = saved
      refresh()
    }
  }
  if number_of(note, "length") > 0.0 {
    decode_picture(
      reply.get("buffer"),
      number_of(note, "picture_width").to_int(),
      number_of(note, "picture_height").to_int(),
      picture => act(picture, number_of(note, "orientation").to_int()),
    )
  }
}

///|
fn Stage::fetch_overview(
  self : Stage,
  info : Info,
  saved : @edit.Sampling?,
  session : Int32,
  fail : (EngineError) -> Unit,
) -> Unit {
  // A different window or a recalled crop can change the overview step.
  // Preserve the sampling used for the saved DNG's tone and noise analysis.
  let area = extent()
  let (across, down) = self.fit_pixels()
  self.sampling = saved.unwrap_or({
    width: across * info.width.to_double() / area.width,
    height: down * info.height.to_double() / area.height,
    touch: touch_screen(),
  })
  let step = self.sampling.step(info.width, info.height)
  self.step = step
  // A warped or calibrated overview can supply a second grid. Split at
  // a boundary of both grids so their edge bins never need re-averaging.
  let camera_step = if step > 1 &&
    info.camera_step > 1 &&
    info.camera_step != step {
    info.camera_step
  } else {
    0
  }
  let group = step * camera_step.max(1)
  let rows = (info.height - 1) / group + 1
  let count = if step == 1 { 1 } else { self.replicas.length().min(rows) }
  fn share(bands : Array[Js]) {
    if session != self.session {
      return
    }
    // An unsplit overview is already on the source hand. With a single
    // hand and no pending starts no pixels cross the worker boundary.
    let first = if count == 1 { 1 } else { 0 }
    let tile = if count > 1 {
      join_bands(FixedArray::from_array(bands))
    } else {
      bands.get(0).unwrap_or(nothing())
    }
    let n = pool.hands.length() - first
    let paired = count > 1 && camera_step > 0
    let more = pool.starting > 0 || pool.hands.length() < pool.ready.length()
    gather(
      if paired {
        n + 1
      } else {
        n
      },
      (i, receive) => {
        if i == n {
          let camera = join_bands(
            FixedArray::makei(count, j => bands[j].get("camera")),
          )
          give_scene(pool.hands[0], camera, 3, receive)
          return
        }
        give_scene(
          pool.hands[first + i],
          tile,
          0,
          receive,
          copy=more || i + 1 < n,
        )
      },
      replies => {
        if session != self.session {
          return
        }
        if failed(replies) is Some(error) {
          fail(error)
          return
        }
        self.ready = true
        if more {
          self.late_overview = Some(tile)
        }
        self.arrange()
        refresh()
        self.redraw()
        mention_gestures()
      },
    )
  }
  if count == 1 {
    fetch_tiles(
      [(0, 0, info.width, info.height)],
      step,
      share,
      fail,
      overview=true,
      camera_step~,
    )
    return
  }
  // A replica already has every sensor sample. Split at overview row
  // boundaries so each partial bin belongs to exactly one worker.
  gather(
    count,
    (i, receive) => {
      let start = rows * i / count * group
      let end = if i + 1 == count {
        info.height
      } else {
        rows * (i + 1) / count * group
      }
      fetch_tiles(
        [(0, start, info.width, end - start)],
        step,
        tiles => receive(tiles[0]),
        fail,
        worker=i,
        camera_step~,
      )
    },
    share,
  )
}

///|
/// Late workers join after the first frame. Reserve a slot before starting
/// a decode so concurrent arrivals cannot exceed the Bayer memory budget.
fn Stage::expand(self : Stage, tile : Js) -> Unit {
  guard app.current is Some(frame) else { return }
  // Finishing an export invalidates render requests but keeps the photo.
  // Opening or closing a photo replaces the whole group.
  let hands = pool.hands
  let mut spare = self.replica_limit - self.replicas.length()
  fn joined() {
    self.joining -= 1
    if self.joining == 0 && !exporter.running && !merge.running {
      processing("")
    }
  }
  fn add(hand : Js) {
    if self.joining == 0 {
      processing(frame.processing_size())
    }
    self.joining += 1
    let replica = spare > 0
    if replica {
      spare -= 1
    }
    pool.ask(
      hand,
      "open",
      { "pixels": false, "replica": Json::boolean(replica) },
      reply => {
        guard physical_equal(hands, pool.hands) else { return }
        if !reply.str("error").is_empty() {
          joined()
          return
        }
        give_scene(hand, tile, 0, copy=true, scene => {
          guard physical_equal(hands, pool.hands) else { return }
          joined()
          if scene.str("error").is_empty() {
            hands.push(hand)
            if replica {
              self.replicas.push(hand)
            }
            // Both the draft size and detail partitions depend on this count.
            self.reduction = 0
            self.tiles = ""
          }
        })
      },
      key="file",
      value=frame.file,
    )
  }
  for i in pool.hands.length()..<pool.ready.length() {
    add(pool.ready[i])
  }
  if pool.starting > 0 {
    pool.join = Some(add)
  }
}

///|
/// No noise measurement is needed to open an unedited photograph.
fn Stage::measure_noise(self : Stage) -> Unit {
  let session = self.session
  let count = pool.hands.length()
  fn finish(error : EngineError?) {
    if self.session != session {
      return
    }
    self.busy = false
    self.sampled = count
    if error is Some(error) {
      notice(error.message(), photo_only=true)
    }
    self.pump()
  }
  pool.ask(pool.hands[0], "flat", {}, parts => {
    if session != self.session {
      return
    }
    if parts.problem() is Some(problem) {
      finish(Some(problem))
      return
    }
    gather(
      count,
      (i, receive) => {
        pool.ask(
          pool.hands[i],
          "noise",
          {},
          receive,
          key="buffer",
          value=parts.get("buffer"),
        )
      },
      replies => finish(failed(replies)),
    )
  })
}
