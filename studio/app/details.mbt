// SPDX-License-Identifier: Apache-2.0

///|
/// Show the development steps as soon as the next report arrives.
let inspect_next : Ref[Bool] = Ref(false)

///|
/// The report can include large camera tables. Fetch it once per open
/// photograph, and only if the user visits the information panel.
fn start_details() -> Unit {
  start_inspector()
  let panel = by_id("details")
  let mut session = -1
  let mut chinese = app.chinese
  let mut report : Json? = None
  app.sync.push(() => {
    panel.show(app.tool == Details)
    if session != view.session {
      session = -1
      report = None
      panel.clear()
    }
    guard app.tool == Details && app.current is Some(frame) else { return }
    guard view.ready else {
      panel.say(
        if frame.error is Some(problem) {
          problem.message()
        } else {
          say("读取中…", "Reading…")
        },
      )
      return
    }
    if session == view.session {
      if chinese != app.chinese && report is Some(meta) {
        chinese = app.chinese
        show_details(panel, frame, meta)
      }
      return
    }
    session = view.session
    let current = session
    let inspect = inspect_next.val
    inspect_next.val = false
    pool.ask(pool.hands[0], "details", {}, reply => {
      guard current == view.session else { return }
      if reply.problem() is Some(problem) {
        panel.say(problem.message())
        return
      }
      let meta = @json.parse(reply.str("info")) catch {
        _ => {
          panel.say(
            say("无法读取照片信息", "Cannot read photo details"),
          )
          return
        }
      }
      report = Some(meta)
      chinese = app.chinese
      show_details(panel, frame, meta)
      if inspect {
        open_inspector(frame, meta)
      }
    })
  })
  label("layer-save", "下载 PNG", "Save PNG")
  label("layer-close", "关闭", "Close")
  start_layer()
}

///|
fn entries(meta : Json, key : String) -> Array[Json] {
  match field_of(meta, key) {
    Array(items) => items
    _ => []
  }
}

///|
fn value_of(meta : Json, key : String) -> String {
  match field_of(meta, key) {
    Number(v, ..) => v.to_string()
    String(s) => s
    _ => ""
  }
}

///|
fn dimensions(meta : Json) -> String {
  "\{value_of(meta, "width")} × \{value_of(meta, "height")}"
}

///|
fn item(tag : String, text : String, css~ : String = "") -> Js {
  let e = create(tag, css)
  e.say(text)
  e
}

///|
fn detail_row(parent : Js, title : String, value : String) -> Unit {
  if !value.is_empty() {
    parent.add(item("dt", title))
    parent.add(item("dd", value))
  }
}

///|
fn file_size(n : Double) -> String {
  if n < 1024.0 {
    "\{n} B"
  } else if n < 1048576.0 {
    "\{to_fixed(n / 1024.0, 1)} KiB"
  } else {
    "\{to_fixed(n / 1048576.0, 1)} MiB"
  }
}

///|
fn show_details(panel : Js, frame : Frame, meta : Json) -> Unit {
  guard frame.info is Some(info) else { return }
  panel.clear()
  let c = field_of(meta, "capture")
  let title = item("h2", frame.name)
  panel.add(title)
  let subtitle = [
    "\{info.width} × \{info.height}",
    file_size(frame.file.num("size")),
  ]
  panel.add(item("p", subtitle.join(" · ")))
  let inspect = create("button", "")
  inspect.attr("type", "button")
  inspect.attr("id", "inspect")
  let mosaic = create("i", "mosaic")
  for _ in 0..<4 {
    mosaic.add(create("b", ""))
  }
  inspect.add(mosaic)
  let words = create("span", "")
  words.add(item("strong", say("显影过程", "Development steps")))
  words.add(
    item(
      "small",
      say(
        "看传感器的读数怎样一步步变成照片", "See sensor readings turn into a photo, step by step",
      ),
    ),
  )
  inspect.add(words)
  inspect.add(icon("m9 5 7 7-7 7"))
  inspect.on("click", _ => open_inspector(frame, meta))
  panel.add(inspect)
  let shot = create("dl", "")
  panel.add(shot)
  detail_row(shot, say("相机", "Camera"), info.camera)
  detail_row(shot, say("镜头", "Lens"), text_of(c, "lens_model"))
  detail_row(shot, say("拍摄参数", "Exposure"), info.shot)
  let date = text_of(c, "date_time_original")
  if !date.is_empty() {
    detail_row(
      shot,
      say("拍摄时间", "Captured"),
      "\{plain_date(date)} \{text_of(c, "offset_time_original")}",
    )
  }
  let crop = entries(meta, "default_user_crop")
  if crop is [Number(t, ..), Number(l, ..), Number(b, ..), Number(r, ..)] &&
    (l != 0.0 || t != 0.0 || b != 1.0 || r != 1.0) {
    detail_row(
      shot,
      say("用户裁剪", "User crop"),
      "\{to_fixed((r-l)*100.0, 2)}% × \{to_fixed((b-t)*100.0, 2)}%",
    )
  }
  let seq = field_of(meta, "sequence")
  if seq is Object(_) {
    let at = value_of(seq, "index")
    let count = value_of(seq, "count")
    detail_row(
      shot,
      say("拍摄序列", "Sequence"),
      "\{value_of(seq, "sequence_type")} · \{if at.is_empty() { "?" } else { at }} / \{if count.is_empty() { "?" } else { count }}",
    )
  }
  let stats = field_of(meta, "image_stats")
  if stats is Object(_) {
    let value = value_of(stats, "weighted_average")
    detail_row(
      shot,
      say("图像统计", "Statistics"),
      if value.is_empty() {
        say("已写入", "Present")
      } else {
        say("加权均值 ", "Weighted mean ") + value
      },
    )
  }
  show_layers(panel, frame, entries(meta, "auxiliary"))
  panel.add(item("h3", say("传感器与存储", "Sensor and storage")))
  let specs = create("dl", "")
  panel.add(specs)
  detail_row(specs, say("原始尺寸", "Sensor"), dimensions(meta))
  let active = field_of(meta, "active")
  detail_row(
    specs,
    say("有效区域", "Active area"),
    "\{dimensions(active)} (\{value_of(active, "x")}, \{value_of(active, "y")})",
  )
  let pattern = match text_of(meta, "bayer") {
    "NoCFA" if info.planes == 1 => say("黑白", "Monochrome")
    "NoCFA" => "LinearRaw · \{info.planes}" + say(" 通道", " channels")
    "XTrans" => "X-Trans"
    p if p is ("RGGB" | "BGGR" | "GBRG" | "GRBG") => p
    p =>
      match entries(meta, "cfa_repeat_dim") {
        [Number(h, ..), Number(w, ..)] => "\{h} × \{w} CFA"
        _ => p
      }
  }
  let cfa = if number_of(meta, "cfa_layout") > 1 {
    say(" · 布局 ", " · Layout ") + value_of(meta, "cfa_layout")
  } else {
    ""
  }
  detail_row(
    specs,
    say("采样", "Samples"),
    "\{pattern}\{cfa} · \{value_of(meta, "bits")} bit × \{info.channels}",
  )
  detail_row(specs, say("压缩", "Codec"), compression(meta))
  detail_row(
    specs,
    say("解码耗时", "Decode time"),
    "\{view.decode_ms.round().to_int()} ms",
  )
  let layout = if number_of(meta, "tile_count") > 0.0 {
    [
      value_of(meta, "tile_count") + say(" 块", " tiles"),
      "\{value_of(meta, "tile_width")} × \{value_of(meta, "tile_height")}",
    ]
  } else {
    [
      value_of(meta, "strip_count") +
      say(
        " 个条带",
        if number_of(meta, "strip_count") == 1.0 {
          " strip"
        } else {
          " strips"
        },
      ),
      "\{info.raw_width} × \{value_of(meta, "rows_per_strip")}",
    ]
  }
  if field_of(meta, "big_tiff") is True {
    layout.push("BigTIFF")
  }
  if number_of(meta, "planar_configuration") == 2.0 {
    layout.push(say("分平面", "Planar"))
  }
  if number_of(meta, "sub_tile_cols") > 1.0 ||
    number_of(meta, "sub_tile_rows") > 1.0 {
    layout.push(
      say("子块 ", "Subtiles ") +
      "\{value_of(meta,"sub_tile_cols")} × \{value_of(meta,"sub_tile_rows")}",
    )
  }
  for
    (key, label) in [
      ("row_interleave_factor", say("行交错", "Row interleave")),
      ("column_interleave_factor", say("列交错", "Column interleave")),
    ] {
    if number_of(meta, key) > 1.0 {
      layout.push("\{label} ×\{value_of(meta,key)}")
    }
  }
  if field_of(meta, "recovered_strip_size") is True {
    layout.push(say("按整行修正长度", "Recovered whole rows"))
  }
  detail_row(specs, say("存储", "Storage"), layout.join(" · "))
  let sample = if number_of(meta, "sample_format") == 3.0 {
    say("浮点", "Float")
  } else {
    say("无符号整数", "Unsigned")
  }
  let endian = if field_of(meta, "little_endian") is True {
    say("小端", "Little endian")
  } else {
    say("大端", "Big endian")
  }
  detail_row(specs, say("数据类型", "Data type"), "\{sample} · \{endian}")
  fn numbers(key : String, separator : String) -> String {
    let result = []
    for n in entries(meta, key) {
      if n is Number(v, ..) {
        let s = short_number(v)
        if separator != ", " || !result.contains(s) {
          result.push(s)
        }
      }
    }
    result.join(separator)
  }
  let black = if entries(meta, "black").length() > 16 {
    say("周期 ", "Repeat ") + numbers("black_repeat_dim", " × ")
  } else {
    numbers("black", ", ")
  }
  let varying = !entries(meta, "black_delta_h").is_empty() ||
    !entries(meta, "black_delta_v").is_empty()
  detail_row(
    specs,
    say("黑电平", "Black level"),
    if varying {
      black +
      say(" · 行列修正后峰值 ", " · Peak after row/column offsets ") +
      numbers("black_max", ", ")
    } else {
      black
    },
  )
  detail_row(
    specs,
    say("白电平", "White level"),
    numbers("white_levels", ", "),
  )
  if number_of(meta, "linearization_entries") > 0.0 {
    detail_row(
      specs,
      say("线性化表项数", "Linearization entries"),
      value_of(meta, "linearization_entries"),
    )
  }
  if entries(meta, "default_crop_origin") is [Number(x, ..), Number(y, ..)] {
    detail_row(
      specs,
      say("默认裁剪", "Default crop"),
      numbers("default_crop_size", " × ") +
      " (\{x+number_of(active,"x")}, \{y+number_of(active,"y")})",
    )
  }
  let best = number_of(meta, "best_quality_scale")
  let scale = numbers("default_scale", " × ")
  detail_row(
    specs,
    say("缩放", "Pixel scale"),
    if best > 0.0 && best != 1.0 {
      scale +
      say(" · 最佳质量再乘 ", " · Best quality × ") +
      short_number(best)
    } else {
      scale
    },
  )
  detail_row(
    specs,
    say("色度参考", "Color reference"),
    match number_of(meta, "colorimetric_reference").to_int() {
      1 => say("输出（ICC）", "Output (ICC)")
      2 => say("输出（可含 HDR）", "Output (may include HDR)")
      _ => say("场景", "Scene")
    },
  )
  detail_row(specs, say("方向", "Orientation"), value_of(meta, "orientation"))
  let icc = []
  for
    (key, name) in [
      ("as_shot_icc", say("拍摄时", "As shot")),
      ("current_icc", say("当前", "Current")),
    ] {
    let p = field_of(meta, key)
    if p is Object(_) {
      icc.push(
        "\{name} \{text_of(p, "input_space")} → \{text_of(p, "pcs")} · \{text_of(p, "transform")}",
      )
    }
  }
  detail_row(specs, "ICC", icc.join(" / "))
  for warning in entries(meta, "icc_warnings") {
    if warning is String(text) {
      panel.add(item("p", text, css="warning"))
    }
  }
  let masked = entries(meta, "masked_areas").length()
  let noise = entries(field_of(meta, "hints"), "noise_profile").length()
  if masked > 0 {
    detail_row(specs, say("遮光区域", "Masked areas"), masked.to_string())
  }
  if noise > 0 {
    detail_row(specs, say("噪声模型", "Noise profiles"), noise.to_string())
  }
  if number_of(meta, "sof3_overrange") > 0.0 {
    detail_row(
      specs,
      say("超精度值", "SOF3 overrange"),
      value_of(meta, "sof3_overrange"),
    )
  }
  show_compatibility(panel, field_of(meta, "compatibility"))
  show_files(panel, frame, c)
}

///|
extern "js" fn short_number(v : Double) -> String =
  #|v => String(Number(v.toPrecision(5)))

///|
fn cfa_dct(meta : Json) -> Bool {
  number_of(meta, "compression") == 7.0 &&
  number_of(meta, "bits") == 12.0 &&
  !(field_of(meta, "first_sof3") is Object(_))
}

///|
fn compression(meta : Json) -> String {
  match number_of(meta, "compression").to_int() {
    1 => say("未压缩", "Uncompressed")
    7 => {
      let j = field_of(meta, "first_sof3")
      if j is Object(_) {
        [
          say("无损 JPEG SOF3", "Lossless JPEG SOF3"),
          say("首块 ", "First block ") + value_of(j, "precision") + " bit",
          value_of(j, "components") + say(" 分量", " components"),
          say("预测器 ", "Predictor ") + value_of(j, "predictor"),
          "Pt " + value_of(j, "point_transform"),
        ].join(" · ")
      } else if cfa_dct(meta) {
        say("有损 JPEG SOF1 · 12 位 CFA", "Lossy JPEG SOF1 · 12-bit CFA")
      } else if number_of(meta, "bits") == 8.0 &&
        number_of(meta, "photometric").to_int() is (1 | 6) {
        "JPEG"
      } else {
        say("无损 JPEG SOF3", "Lossless JPEG SOF3")
      }
    }
    8 | 32946 =>
      if field_of(meta, "predictor") is Number(n, ..) {
        "Deflate · " + say("预测器 ", "Predictor ") + n.to_string()
      } else {
        "Deflate"
      }
    34892 => say("有损 JPEG · 8 位", "Lossy JPEG · 8 bit")
    52546 => {
      let parts = ["JPEG XL"]
      if number_of(meta, "jxl_bits") > 0.0 {
        parts.push(
          value_of(meta, "jxl_bits") + say(" 位码流", " bit codestream"),
        )
      }
      if field_of(meta, "jxl_distance") is Number(d, ..) {
        parts.push(
          if d == 0.0 {
            say("无损", "Lossless")
          } else {
            say("有损 D ", "Lossy D ") + d.to_string()
          },
        )
      }
      if number_of(meta, "jxl_effort") > 0.0 {
        parts.push(
          say("编码档位 ", "Effort ") + value_of(meta, "jxl_effort"),
        )
      }
      if number_of(meta, "jxl_decode_speed") > 0.0 {
        parts.push(
          say("解码速度 ", "Decode speed ") +
          value_of(meta, "jxl_decode_speed"),
        )
      }
      parts.join(" · ")
    }
    other => other.to_string()
  }
}
