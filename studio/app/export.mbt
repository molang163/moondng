// SPDX-License-Identifier: Apache-2.0

///|
/// Settings of the export window. They stay the same until changed.
priv struct Export {
  /// Longer side, or zero for the full size.
  mut edge : Int32
  mut quality : Double
  /// Photographs to write: this one, the edited ones or all.
  mut scope : Int32
  mut running : Bool
  mut stopped : Bool
}

///|
let exporter : Export = {
  edge: 0,
  quality: 92.0,
  scope: 0,
  running: false,
  stopped: false,
}

///|
fn start_export() -> Unit {
  let box = by_id("saver")
  label("export", "导出", "Export")
  hint("export", "导出 (Ctrl+E)", "Export (Ctrl+E)")
  by_id("export").on("click", _ => open_export())
  let parts = by_id("saver-body")
  parts.add(caption("导出 JPEG", "Export JPEG", "title"))
  let sizes = [0, 4096, 2560, 1600]
  parts.add(caption("尺寸", "Size", "name"))
  parts.add(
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
  parts.add(
    slider(
      brush_amount(
        "质量",
        "Quality",
        () => exporter.quality,
        v => exporter.quality = v,
        low=60.0,
        high=100.0,
      ),
    ),
  )
  let scope = choice(
    [("这一张", "This photo"), ("改过的", "Edited"), ("全部", "All")],
    () => exporter.scope,
    i => exporter.scope = i,
  )
  parts.add(scope)
  let about = create("p", "help")
  parts.add(about)
  let bar = by_id("saver-bar")
  parts.add(
    row("buttons done", [
      button("取消", "Cancel", "", () => {
        exporter.stopped = true
        box.call("close")
      }),
      button("导出", "Export", "primary", run_export),
    ]),
  )
  app.sync.push(() => {
    scope.show(app.frames.length() > 1)
    parts.mark("running", exporter.running)
    bar.show(exporter.running)
    guard app.current is Some({ info: Some(info), .. } as frame) else { return }
    let (w, h) = export_size(frame.edits, info)
    about.say(
      say(
        "\{w} × \{h} 像素，sRGB。文件直接存到你的下载文件夹。",
        "\{w} × \{h} pixels, sRGB. Saved to your downloads.",
      ),
    )
  })
}

///|
fn open_export() -> Unit {
  if view.ready && !exporter.running {
    use_tool(Look)
    refresh()
    by_id("saver").call("showModal")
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
/// Write the chosen photographs one after the other.
fn run_export() -> Unit {
  guard app.current is Some(current) else { return }
  let list = match exporter.scope {
    0 => [current]
    1 => app.frames.filter(f => f.edits != starting())
    _ => app.frames.copy()
  }
  if list.is_empty() || exporter.running {
    return
  }
  exporter.running = true
  exporter.stopped = false
  refresh()
  let start = now()
  fn finish(count : Int32) {
    exporter.running = false
    by_id("saver").call("close")
    refresh()
    let seconds = to_fixed((now() - start) / 1000.0, 1)
    if count > 0 {
      notice(
        say(
          "已导出 \{count} 张，用时 \{seconds} 秒",
          "Exported \{count} in \{seconds} s",
        ),
      )
    }
  }

  fn step(index : Int32) {
    if exporter.stopped || index >= list.length() {
      finish(index)
      return
    }
    let frame = list[index]
    let act = () => {
      export_photo(
        frame,
        share => {
          let done = (index.to_double() + share) / list.length().to_double()
          by_id("saver-done").style("width", "\{done * 100.0}%")
        },
        error => {
          if !error.is_empty() {
            exporter.running = false
            by_id("saver").call("close")
            refresh()
            notice("\{frame.name}: \{error}")
          } else {
            step(index + 1)
          }
        },
      )
    }
    if app.current is Some(now) && physical_equal(now, frame) && view.ready {
      act()
    } else {
      view.open(frame, act~)
    }
  }

  step(0)
}

///|
/// Render and encode the current photograph in strips on all hands.
fn export_photo(
  frame : Frame,
  progress : (Double) -> Unit,
  done : (String) -> Unit,
) -> Unit {
  guard frame.info is Some(info) else {
    done("")
    return
  }
  let session = view.session
  let edits = frame.edits
  let (width, height) = export_size(edits, info)
  let (full, _) = edits.geometry.output_size(info.width, info.height)
  let scale = width.to_double() / full.to_double()
  let text = edits.to_json().stringify()
  let m = edits.geometry.mapping(info.width, info.height)
  let step = (1.0 / scale + 0.001).to_int().max(1)
  let margin = edits.margin(scale).to_double() / scale
  let quality = exporter.quality.to_int()
  let writer = @edit.JpegWriter::new(
    width,
    height,
    quality~,
    subsampled=quality < 90,
    strip=256,
  )
  let count = writer.strips()
  let parts = FixedArray::make(count + 1, nothing())
  // Keep the preview from using the same slots.
  view.busy = true
  view.tiles = ""
  let plan = Json::string(
    "{\"edits\":\{text},\"width\":\{width},\"height\":\{height},\"quality\":\{quality},\"subsampled\":\{if quality < 90 { 1 } else { 0 }},\"strip\":\{writer.strip}}",
  )
  let mut next = 0
  let mut waiting = count
  let mut stopped = false
  fn stop_with(error : String) {
    if !stopped {
      stopped = true
      view.busy = false
      view.redraw()
      done(error)
    }
  }

  fn work(hand : Int32) {
    if stopped || session != view.session {
      return
    }
    if exporter.stopped {
      stop_with("")
      return
    }
    if next >= count {
      return
    }
    let index = next
    next += 1
    let top = index * writer.strip
    let rows = writer.strip.min(height - top)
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
    let render = (tiles : Array[Js]) => {
      if session != view.session {
        return
      }
      give_scene(pool.hands[hand], tiles[0], 1)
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
            ",\"slot\":1,\"cache\":1",
          ),
          "index": int(index),
        },
        reply => {
          if session != view.session {
            return
          }
          if !reply.str("error").is_empty() {
            stop_with(reply.str("error"))
            return
          }
          parts[index + 1] = reply.get("buffer")
          waiting -= 1
          progress(1.0 - waiting.to_double() / count.to_double())
          if waiting == 0 {
            save_parts(parts, jpeg_name(frame.name), "image/jpeg")
            stop_with("")
          } else {
            work(hand)
          }
        },
      )
    }
    fetch_tiles([part], step, ahd=scale > 0.5, render, error => {
      if session == view.session {
        stop_with(error)
      }
    })
  }

  for i, hand in pool.hands {
    pool.ask(hand, "jpeg", { "request": plan }, reply => {
      if i == 0 {
        parts[0] = reply.get("buffer")
      }
      work(i)
    })
  }
}

///|
fn jpeg_name(name : String) -> String {
  match name.rev_find(".") {
    Some(at) => "\{name[:at]}.jpg"
    None => "\{name}.jpg"
  }
}
