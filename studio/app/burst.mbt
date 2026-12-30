// SPDX-License-Identifier: Apache-2.0

///|
/// The engine holds all samples of a burst at once.
let most_merged = 15

///|
/// One photograph in the merge dialog.
priv struct Pick {
  frame : Frame
  cell : Js
  picture : Js
  mut painted : Bool
  mut chosen : Bool
}

///|
priv struct Merge {
  mut picks : Array[Pick]
  mut running : Bool
}

///|
let merge : Merge = { picks: [], running: false, }

///|
/// Capture time in seconds. Only differences between neighbors matter, so
/// every month may have 31 days. Zero without a usable date.
fn capture_time(date : String) -> Double {
  if date.length() != 19 {
    return 0.0
  }
  let part = (from, to) => parse_number(date[from:to].to_owned()).unwrap_or(0.0)
  let days = (part(0, 4) * 12.0 + part(5, 7)) * 31.0 + part(8, 10)
  ((days * 24.0 + part(11, 13)) * 60.0 + part(14, 16)) * 60.0 + part(17, 19)
}

///|
/// Remember what tells a burst from other photographs.
fn Frame::use_note(self : Frame, note : Json) -> Unit {
  let date = text_of(note, "date")
  self.use_date(date)
  // Developing a missing thumbnail reports only the picture.
  if self.kind.is_empty() && number_of(note, "width") is width && width > 0.0 {
    self.taken = capture_time(date)
    self.float_mosaic = field_of(note, "float_mosaic") is True
    let camera = "\{text_of(note, "make")} \{text_of(note, "model")}"
    self.kind = "\{camera} \{width} \{number_of(note, "height")}"
  }
}

///|
/// The photographs of the same camera and size without a pause of more than
/// three seconds around `current`.
fn burst_around(current : Frame) -> Array[Frame] {
  let same = app.frames.filter(f => {
    f.kind == current.kind && !f.name.has_suffix("-merged.dng")
  })
  if current.taken == 0.0 {
    return if same.length() <= most_merged { same } else { [current] }
  }
  same.sort_by_key(f => (f.taken, f.number))
  guard same.search_by(f => physical_equal(f, current)) is Some(at) else {
    return []
  }
  fn close(i : Int32) -> Bool {
    i >= 0 && i + 1 < same.length() && same[i + 1].taken - same[i].taken <= 3.0
  }

  let mut first = at
  let mut last = at
  while last - first + 1 < most_merged {
    let before = close(first - 1)
    let after = close(last)
    if before && (!after || at - first <= last - at) {
      first -= 1
    } else if after {
      last += 1
    } else {
      break
    }
  }
  same[first:last + 1].to_owned()
}

///|
fn Merge::chosen(self : Merge) -> Array[Frame] {
  self.picks.filter(p => p.chosen).map(p => p.frame)
}

///|
/// A late filmstrip thumbnail must not replace a merge error or progress.
fn Pick::draw(self : Pick) -> Unit {
  if self.frame.has_thumb && !self.painted {
    let thumb = self.frame.thumb
    let width = thumb.num("width")
    let height = thumb.num("height")
    self.picture.resize(width.to_int(), height.to_int())
    self.picture.paint(thumb, 0.0, 0.0, width, height, true)
    self.painted = true
  }
}

///|
fn Merge::sync(self : Merge) -> Unit {
  for pick in self.picks {
    pick.cell.mark("on", pick.chosen)
    pick.cell.attr("aria-pressed", pick.chosen.to_string())
    pick.draw()
  }
  let count = self.chosen().length()
  let start = by_id("merge-start")
  start.set_flag("disabled", self.running || count < 2 || count > most_merged)
  by_id("merge-photos").set_flag("inert", self.running)
  by_id("merge-photos").mark("running", self.running)
  by_id("merge-bar").show(self.running)
  if self.running {
    return
  }
  start.say(
    if count < 2 {
      say("合成", "Merge")
    } else {
      say("合成 \{count} 张", "Merge \{count}")
    },
  )
  by_id("merge-status").say(
    if count > most_merged {
      say(
        "一次最多合成 \{most_merged} 张。",
        "Merge up to \{most_merged} at once.",
      )
    } else if count < 2 {
      say(
        "点选在同一位置连续拍的照片，2 到 \{most_merged} 张。",
        "Choose 2 to \{most_merged} photos taken in a row from the same place.",
      )
    } else {
      say(
        "曝光相同，合成后噪点更少。曝光不同，亮处和暗处的细节都能留住。",
        "Equal exposures give less noise. Different exposures keep detail in both highlights and shadows.",
      )
    },
  )
}

///|
fn open_merge() -> Unit {
  guard app.current is Some(current) && view.ready && !exporter.running else {
    return
  }
  use_tool(Look)
  keep_thumb()
  let burst = burst_around(current)
  let box = by_id("merge-photos")
  box.clear()
  merge.picks = app.frames.map(frame => {
    let cell = create("button", "pick")
    cell.attr("type", "button")
    cell.attr("title", frame.name)
    let picture = canvas(192, 128)
    cell.add(picture)
    cell.add(item("span", "\{frame.number}"))
    box.add(cell)
    let chosen = burst.iter().any(f => physical_equal(f, frame))
    let pick = { frame, cell, picture, painted: false, chosen, }
    cell.on("click", _ => {
      pick.chosen = !pick.chosen
      merge.sync()
    })
    pick
  })
  merge.sync()
  by_id("merge").open_dialog()
  if merge.picks.search_by(p => p.chosen) is Some(i) {
    merge.picks[i].cell.call("scrollIntoView")
  }
}

///|
/// Read the files one after another in a worker of their own. Alignment and
/// merging happen there too, a few rows at a time to report progress.
fn merge_files(
  list : Array[Frame],
  progress : (String, Double) -> Unit,
  done : (Js, Json) -> Unit,
  fail : (String) -> Unit,
) -> Unit {
  start_helper((worker, error) => {
    if !error.is_empty() {
      fail(error)
      return
    }
    fn ask(
      kind : String,
      fields : Map[String, Json],
      file : Js,
      act : (Js) -> Unit,
    ) {
      pool.ask(
        worker,
        kind,
        fields,
        reply => {
          guard thumbnail_worker.val is Some(now) && physical_equal(now, worker) else {
            return
          }
          if reply.problem() is Some(problem) {
            fail(problem.message(burst=true))
          } else {
            act(reply)
          }
        },
        key="file",
        value=file,
      )
    }

    fn blend(y : Int32, rows : Int32, reference : Js) -> Unit {
      if y < rows {
        let share = y.to_double() / rows.to_double()
        progress(say("正在合成", "Merging"), 0.6 + 0.35 * share)
        ask("burstRows", { "y": int(y) }, nothing(), reply => {
          blend(reply.num("y").to_int(), rows, reference)
        })
        return
      }
      progress(say("正在生成 DNG", "Writing the DNG"), 0.95)
      ask("burstFinish", {}, reference, reply => {
        let note = @json.parse(reply.str("note")) catch { _ => Json::null() }
        done(reply.get("buffer"), note)
      })
    }

    let count = list.length()
    fn read(i : Int32) -> Unit {
      if i < count {
        progress(
          say(
            "正在读取第 \{i + 1} / \{count} 张",
            "Reading \{i + 1} of \{count}",
          ),
          0.5 * i.to_double() / count.to_double(),
        )
        ask("burstAdd", {}, list[i].file, _ => read(i + 1))
        return
      }
      progress(say("正在对齐", "Aligning"), 0.5)
      ask("burstAlign", {}, nothing(), reply => {
        blend(
          0,
          reply.num("rows").to_int(),
          list[reply.num("reference").to_int()].file,
        )
      })
    }

    read(0)
  })
}

///|
fn run_merge() -> Unit {
  let list = merge.chosen()
  guard !merge.running && list.length() >= 2 else { return }
  processing(list[0].processing_size())
  let status = by_id("merge-status")
  let bar = by_id("merge-done")
  fn fail(error : String) {
    stop_merge()
    merge.sync()
    status.say(error)
  }
  let misaligned = say(
    "这几张对不齐，没法合成。请选在同一位置连续拍的照片。",
    "These photos don't line up. Choose shots taken in a row from the same place.",
  )
  bar.style("width", "0%")
  merge.running = true
  merge.sync()
  merge_files(
    list,
    (text, share) => {
      status.say(text)
      bar.style("width", "\{share * 100.0}%")
    },
    (buffer, note) => {
      let used = number_of(note, "used").to_int()
      if used < 2 {
        fail(misaligned)
        return
      }
      merge.running = false
      by_id("merge").call("close")
      let name = "\{file_stem(list[0].name)}-merged.dng"
      view.open(Frame::new(name, make_file(buffer, name, "image/x-adobe-dng")))
      let left = list.length() - used
      let result = if left == 0 {
        say("\{used} 张合成了一张。", "Merged \{used} photos into one.")
      } else {
        say(
          "\{used} 张合成了一张，\{left} 张对不齐没用上。",
          "Merged \{used} photos into one. \{left} didn't line up.",
        )
      }
      let keep = say(
        "要保存，在“导出”里选 DNG。", "To keep it, choose DNG in Export.",
      )
      notice("\{result}\n\{keep}")
    },
    fail,
  )
}

///|
fn stop_merge() -> Unit {
  merge.running = false
  pause_strip()
  if view.joining == 0 && !page().matches(".waiting") {
    processing("")
  }
  fill_strip()
}

///|
fn start_merge() -> Unit {
  let box = by_id("merge")
  label("merge-title", "把连拍合成一张", "Merge a burst")
  label("merge-name", "合成连拍", "Merge burst")
  label("merge-cancel", "取消", "Cancel")
  hint("merge-open", "合成连拍", "Merge a burst")
  by_id("merge-open").on("click", _ => open_merge())
  by_id("merge-start").on("click", _ => run_merge())
  by_id("merge-cancel").on("click", _ => box.call("close"))
  // Also reached with Escape, or when new files replace the photographs.
  box.on("close", _ => {
    merge.picks = []
    if merge.running {
      stop_merge()
    }
  })
}
