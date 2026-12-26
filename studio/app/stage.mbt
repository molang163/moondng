// SPDX-License-Identifier: Apache-2.0

///|
/// A rectangle in finished pixels.
priv struct Area {
  x : Double
  y : Double
  width : Double
  height : Double
}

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
  mut step : Int32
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
  /// What the canvases show.
  mut base_area : Area?
  mut detail_area : Area?
  /// Which tiles the hands hold, to render again without fetching them.
  mut tiles : String
  counts : FixedArray[Double]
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
  step: 1,
  fit: true,
  zoom: 1.0,
  center_x: 0.0,
  center_y: 0.0,
  busy: false,
  want_base: false,
  want_detail: false,
  draft: false,
  base_area: None,
  detail_area: None,
  tiles: "",
  counts: FixedArray::make(1024, 0.0),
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
/// Finished position to photograph position.
fn to_photo(m : @edit.Mapping, x : Double, y : Double) -> (Double, Double) {
  (m.a * x + m.b * y + m.tx, m.c * x + m.d * y + m.ty)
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
/// The zoom that shows everything, leaving some space around the picture.
fn Stage::fitting(self : Stage) -> Double {
  let area = extent()
  let space = if app.tool == Look {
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
  let across = (self.box.box_width() - 2.0 * space).max(40.0) * k / area.width
  let down = (self.box.box_height() - 2.0 * space).max(40.0) * k / area.height
  across.min(down).min(2.0)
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
  self.want_base = true
  self.want_detail = !self.fit
  self.pump()
}

///|
fn Stage::pump(self : Stage) -> Unit {
  if self.busy || !self.ready || app.current is None {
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
fn Stage::render_base(self : Stage) -> Unit {
  let session = self.session
  let area = extent()
  let scale = self.fitting().min(1.0 / self.step.to_double())
  let width = (area.width * scale).ceil().to_int().max(1)
  let height = (area.height * scale).ceil().to_int().max(1)
  let now = shown()
  let text = now.to_json().stringify()
  let more = "\{self.options()},\"slot\":0,\"cache\":0,\"histogram\":1"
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
          "histogram": true,
        },
        act,
      )
    },
    replies => {
      if session != self.session {
        return
      }
      self.busy = false
      let error = failed(replies)
      if !error.is_empty() {
        notice(error)
        return
      }
      self.base.resize(width, height)
      self.counts.fill(0.0)
      for i, reply in replies {
        let (x, y, columns, _) = list[i]
        self.base.put(reply.get("buffer"), x, y, columns)
        add_counts(self.counts, reply.get("histogram"))
      }
      self.base_area = Some({
        x: area.x,
        y: area.y,
        width: width.to_double() / scale,
        height: height.to_double() / scale,
      })
      self.place()
      page().mark("waiting", false)
      for act in self.drawn {
        act()
      }
      self.pump()
    },
  )
}

///|
/// The pixels of the photograph needed for a rectangle of the raster, as
/// position and size aligned to `step`.
fn tile_for(
  m : @edit.Mapping,
  area : Area,
  step : Int32,
) -> (Int32, Int32, Int32, Int32) {
  let (width, height) = photo_size()
  let corners = [
    to_photo(m, area.x, area.y),
    to_photo(m, area.x + area.width, area.y),
    to_photo(m, area.x, area.y + area.height),
    to_photo(m, area.x + area.width, area.y + area.height),
  ]
  fn range(values : Array[Double], size : Int32) -> (Int32, Int32) {
    let low = values.fold(init=values[0], (a, b) => a.min(b))
    let high = values.fold(init=values[0], (a, b) => a.max(b))
    let low = (low.floor().to_int() / step - 2) * step
    let high = (high.ceil().to_int() / step + 3) * step
    let low = low.clamp(min=0, max=(size - 1) / step * step)
    (low, high.clamp(min=low + 1, max=size) - low)
  }

  let (x, w) = range(corners.map(p => p.0), width)
  let (y, h) = range(corners.map(p => p.1), height)
  (x, y, w, h)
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
  let now = shown()
  let text = now.to_json().stringify()
  let more = "\{self.options()},\"slot\":1,\"cache\":1"
  let margin = now.margin(scale)
  let list = shares(width, height, pool.hands.length(), margin)
  let render = () => {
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
              left + x.to_double() / scale,
              top + y.to_double() / scale,
              columns,
              rows,
              scale,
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
        let error = failed(replies)
        if !error.is_empty() {
          self.tiles = ""
          notice(error)
          return
        }
        self.detail.resize(width, height)
        for i, reply in replies {
          let (x, y, columns, _) = list[i]
          self.detail.put(reply.get("buffer"), x, y, columns)
        }
        self.detail_area = Some({
          x: left,
          y: top,
          width: width.to_double() / scale,
          height: height.to_double() / scale,
        })
        self.place()
        self.pump()
      },
    )
  }
  let tiles = "\{now.geometry.to_json().stringify()} \{left} \{top} \{width} \{height} \{scale} \{margin}"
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
    tile_for(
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
      for i, tile in tiles {
        give_scene(pool.hands[i], tile, 1)
      }
      render()
    },
    error => {
      if session == self.session {
        self.busy = false
        self.tiles = ""
        notice(error)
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
  fail : (String) -> Unit,
  ahd~ : Bool = false,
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
  fields["parts"] = Json::array(
    parts.map(p => Json::object(rectangle(p.0, p.1, p.2, p.3))),
  )
  pool.ask(pool.source, "tile", fields, reply => {
    let error = reply.str("error")
    if error.is_empty() {
      act(Array::makei(parts.length(), i => reply.get("parts").at(i)))
    } else {
      fail(error)
    }
  })
}

///|
/// Hand over the pixels of a tile as the overview (slot 0) or the detail
/// (slot 1). An overview goes to every hand and is copied.
fn give_scene(hand : Js, tile : Js, slot : Int32) -> Unit {
  fn field(key : String) {
    Json::number(tile.num(key))
  }

  pool.ask(
    hand,
    "scene",
    {
      "slot": int(slot),
      "x": field("x"),
      "y": field("y"),
      "width": field("width"),
      "height": field("height"),
      "step": field("step"),
    },
    _ => (),
    key="buffer",
    value=tile.get("buffer"),
    give=slot == 1,
  )
}

///|
/// Longer side of the reduced copy held by every hand.
fn overview_edge() -> Double {
  if touch_screen() {
    1700.0
  } else {
    2600.0
  }
}

///|
/// Open a photograph of the film strip and run `act` when it can be used.
fn Stage::open(self : Stage, frame : Frame, act? : () -> Unit) -> Unit {
  self.session += 1
  let session = self.session
  self.ready = false
  self.busy = false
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
  by_id("compare").mark("on", false)
  by_id("original").show(false)
  self.box.style("cursor", "")
  app.current = Some(frame)
  app.tool = Look
  app.mask = -1
  app.comparing = false
  app.grabbed = None
  page().mark("open", true)
  page().mark("waiting", true)
  self.place()
  refresh()
  // The first hand looks for the camera's preview, which can be shown long
  // before the sensor data is decoded.
  pool.ask(
    pool.hands[0],
    "peek",
    { "edge": 1600 },
    reply => {
      if session != self.session || self.ready {
        return
      }
      if Info::parse(reply.str("note")) is Ok(info) {
        if frame.info is None {
          frame.info = Some(info)
        }
        self.arrange()
        refresh()
        show_picture(reply, (picture, turn) => {
          if session == self.session &&
            !self.ready &&
            frame.edits.geometry == @edit.Geometry::whole() {
            self.base.paint_turned(picture, turn, 1600)
            self.base_area = Some(extent())
            self.place()
          }
        })
      }
    },
    key="file",
    value=frame.file,
  )
  let fields : Map[String, Json] = { "pixels": true }
  pool.ask(
    pool.source,
    "open",
    fields,
    reply => {
      if session != self.session {
        return
      }
      let error = reply.str("error")
      let result = if error.is_empty() {
        Info::parse(reply.str("info"))
      } else {
        Err(error)
      }
      match result {
        Err(reason) => {
          page().mark("waiting", false)
          notice("\{frame.name}: \{reason}")
        }
        Ok(info) => {
          frame.info = Some(info)
          self.arrange()
          refresh()
          self.fetch_overview(info, session, act)
        }
      }
    },
    key="file",
    value=frame.file,
  )
  for i, hand in pool.hands {
    // The first hand already holds the file.
    let file = if i == 0 { nothing() } else { frame.file }
    pool.ask(hand, "open", { "pixels": false }, _ => (), key="file", value=file)
  }
}

///|
/// Decode the preview in a reply to `peek` and pass it on with its
/// orientation. Does nothing without a preview.
fn show_picture(reply : Js, act : (Js, Int32) -> Unit) -> Unit {
  let note = @json.parse(reply.str("note")) catch { _ => Json::null() }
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
  session : Int32,
  act : (() -> Unit)?,
) -> Unit {
  let edge = info.width.max(info.height).to_double()
  self.step = (edge / overview_edge()).ceil().to_int().max(1)
  let fail = error => {
    if session == self.session {
      page().mark("waiting", false)
      notice(error)
    }
  }
  fetch_tiles(
    [(0, 0, info.width, info.height)],
    self.step,
    tiles => {
      if session != self.session {
        return
      }
      for hand in pool.hands {
        give_scene(hand, tiles[0], 0)
      }
      pool.ask(pool.source, "flat", {}, parts => {
        gather(
          pool.hands.length(),
          (i, act) => {
            pool.ask(
              pool.hands[i],
              "noise",
              {},
              act,
              key="buffer",
              value=parts.get("buffer"),
            )
          },
          replies => {
            if session != self.session {
              return
            }
            let error = failed(replies)
            if !error.is_empty() {
              page().mark("waiting", false)
              notice(error)
              return
            }
            self.ready = true
            self.arrange()
            refresh()
            self.redraw()
            if act is Some(act) {
              act()
            }
          },
        )
      })
    },
    fail,
  )
}
