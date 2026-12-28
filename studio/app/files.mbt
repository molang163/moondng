// SPDX-License-Identifier: Apache-2.0

///|
/// All three reads use the original File, not a path from a DNG tag. A
/// slow result must never open a dialog or download for the next photo.
fn read_part(
  frame : Frame,
  kind : String,
  index : Int32,
  align : Bool,
  action : Js,
  result : Js,
  done : (Js) -> Unit,
) -> Unit {
  let session = view.session
  action.set_flag("disabled", true)
  result.mark("warning", false)
  result.say(say("读取中…", "Reading…"))
  pool.ask(
    pool.hands[0],
    kind,
    { "index": int(index), "align": Json::boolean(align) },
    reply => {
      guard view.session == session else { return }
      action.set_flag("disabled", false)
      let reason = if reply.problem() is Some(problem) {
        problem.message()
      } else {
        ""
      }
      result.say(reason)
      result.mark("warning", !reason.is_empty())
      if reason.is_empty() {
        done(reply)
      }
    },
    key="file",
    value=frame.file,
  )
}

///|
fn file_button(panel : Js, title : String, size : String) -> Js {
  let action = item("button", title, css="file-action")
  action.attr("type", "button")
  action.add(item("small", size))
  panel.add(action)
  action
}

///|
fn show_files(panel : Js, frame : Frame, capture : Json) -> Unit {
  let packets = entries(capture, "packets")
  let checks = [
    "raw_image_digest", "new_raw_image_digest", "original_raw_file_digest",
  ].filter(key => !text_of(capture, key).is_empty())
  panel.add(item("h3", say("完整性与附件", "Integrity and files")))
  if checks.is_empty() {
    panel.add(
      item("p", say("原片未写入校验摘要", "No digests in this DNG")),
    )
  } else {
    let verify = file_button(
      panel,
      say("校验原片", "Verify original"),
      say("\{checks.length()} 项摘要", "Digests · \{checks.length()}"),
    )
    let result = create("p", "")
    panel.add(result)
    verify.on("click", _ => {
      read_part(frame, "verify", 0, false, verify, result, reply => {
        let json = @json.parse(reply.str("checks")) catch { _ => Json::null() }
        guard json is Array(values) && !values.is_empty() else {
          result.mark("warning", true)
          result.say(say("校验失败", "Verification failed"))
          return
        }
        let bad = values.filter(v => field_of(v, "matches") is False)
        result.mark("warning", !bad.is_empty())
        result.say(
          if bad.is_empty() {
            say(
              "\{values.length()} 项摘要一致",
              "All \{values.length()} digests match",
            )
          } else {
            say("摘要不符 · ", "Digest mismatch · ") +
            bad.map(v => value_of(v, "tag")).join(", ")
          },
        )
      })
    })
  }
  for i, packet in packets {
    let (title, suffix) = match text_of(packet, "kind") {
      "xmp" => ("XMP", ".xmp")
      "iptc" => ("IPTC", ".iptc.bin")
      "maker-note" => ("MakerNote", ".maker-note.bin")
      "private" =>
        (say("相机私有数据", "Camera private data"), ".private.bin")
      "original" => (say("内嵌原件", "Embedded original"), "-original.raw")
      other => (other, "-\{i}.bin")
    }
    let size = file_size(
      parse_number(value_of(packet, "byte_count")).unwrap_or(0.0),
    )
    let button = file_button(panel, say("下载 ", "Save ") + title, size)
    let result = create("p", "")
    panel.add(result)
    button.on("click", _ => {
      read_part(frame, "attachment", i, false, button, result, reply => {
        let stem = file_stem(frame.name)
        save_parts(
          [reply.get("buffer")],
          stem + suffix,
          "application/octet-stream",
        )
      })
    })
  }
}

///|
fn layer_name(meta : Json) -> String {
  let raw = number_of(meta, "photometric").to_int() is (32803 | 34892)
  match text_of(meta, "role") {
    "semantic" => {
      let name = text_of(meta, "semantic_name")
      if name.to_lower().contains("semanticskymatte") {
        say("天空蒙版", "Sky mask")
      } else {
        say("语义蒙版", "Semantic mask") + " · " + name
      }
    }
    "enhanced" => say("增强图", "Enhanced image")
    "preview" if raw => say("缩小 RAW", "Reduced RAW")
    "alternative" if raw => say("备选 RAW", "Alternative RAW")
    "preview" => say("相机预览", "Camera preview")
    "alternative" => say("备选预览", "Alternative preview")
    "transparency" => say("透明度", "Transparency")
    "reduced_transparency" => say("缩小透明度", "Reduced transparency")
    "depth" => say("深度图", "Depth map")
    "reduced_depth" => say("缩小深度图", "Reduced depth")
    name => name
  }
}

///|
priv struct Layer {
  index : Int32
  mut aligned : Bool
  mut buffer : Js
}

///|
let layer : Ref[Layer?] = Ref(None)

///|
fn show_layers(panel : Js, frame : Frame, layers : Array[Json]) -> Unit {
  if layers.is_empty() {
    return
  }
  panel.add(item("h3", say("附图", "Embedded images")))
  for meta in layers {
    let title = layer_name(meta)
    let index = number_of(meta, "index").to_int()
    let button = file_button(panel, title, dimensions(meta))
    let result = create("p", "")
    panel.add(result)
    button.on("click", _ => {
      read_part(frame, "auxiliary", index, false, button, result, reply => {
        let entry = { index, aligned: false, buffer: reply.get("buffer"), }
        layer.val = Some(entry)
        let map = text_of(meta, "role")
          is ("semantic"
          | "transparency"
          | "reduced_transparency"
          | "depth"
          | "reduced_depth")
        by_id("layer-title").say(title)
        by_id("layer-align").show(map)
        by_id("layer-align").set_flag("disabled", false)
        by_id("layer-error").say("")
        show_layer(entry)
        by_id("layer").open_dialog()
      })
    })
  }
}

///|
fn show_layer(entry : Layer) -> Unit {
  let align = by_id("layer-align")
  align.say(
    if entry.aligned {
      say("原始尺寸", "Original size")
    } else {
      say("对齐主图", "Align to RAW")
    },
  )
  by_id("layer-image").set_png(entry.buffer)
}

///|
fn start_layer() -> Unit {
  let align = by_id("layer-align")
  align.on("click", _ => {
    guard app.current is Some(frame) && layer.val is Some(entry) else { return }
    read_part(
      frame,
      "auxiliary",
      entry.index,
      !entry.aligned,
      align,
      by_id("layer-error"),
      reply => {
        guard layer.val is Some(current) && physical_equal(current, entry) else {
          return
        }
        entry.aligned = !entry.aligned
        entry.buffer = reply.get("buffer")
        show_layer(entry)
      },
    )
  })
  by_id("layer-save").on("click", _ => {
    guard app.current is Some(frame) && layer.val is Some(entry) else { return }
    let name = "\{file_stem(frame.name)}-layer-\{entry.index}.png"
    save_parts([entry.buffer], name, "image/png")
  })
  by_id("layer").on("close", _ => {
    by_id("layer-image").set_png(nothing())
    layer.val = None
  })
}
