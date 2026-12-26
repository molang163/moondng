// SPDX-License-Identifier: Apache-2.0

///|
fn corrections(meta : Json, optional : Bool, sensor : Bool) -> String {
  let steps = []
  let stages = [
    say("原始码值", "Stored codes"),
    say("线性数据", "Linear values"),
    say("重建图像", "Reconstructed image"),
  ]
  let names = [
    "",
    say("直线畸变校正", "Rectilinear warp"),
    say("鱼眼校正", "Fisheye warp"),
    say("暗角补偿", "Vignette correction"),
    say("标记坏点修复", "Bad pixel markers"),
    say("指定坏点修复", "Bad pixel list"),
    say("裁边", "Trim bounds"),
    say("查表映射", "Table mapping"),
    say("多项式校正曲线", "Polynomial mapping"),
    say("增益图", "Gain map"),
    say("逐行偏移", "Row offsets"),
    say("逐列偏移", "Column offsets"),
    say("逐行缩放", "Row scales"),
    say("逐列缩放", "Column scales"),
    say("扩展畸变校正", "Extended warp"),
  ]
  for stage, list in entries(meta, "opcode_lists") {
    guard list is Array(ops) && stage < stages.length() else { continue }
    let applied = if optional { "applied" } else { "required_only" }
    let labels = []
    let mut last = -1
    let mut count = 0
    for op in ops {
      guard field_of(op, applied) is True else { continue }
      let id = number_of(op, "id").to_int()
      // The sensor view uses the same crop but skips RGB operations.
      if sensor && stage == 2 && id != 6 {
        continue
      }
      let name = names.get(id).unwrap_or("Opcode \{id}")
      if id == last {
        count += 1
        let unit = match id {
          8 => "条"
          9 => "张"
          _ => "次"
        }
        labels[labels.length() - 1] = say(
          "\{count} \{unit}\{name}",
          "\{name} × \{count}",
        )
      } else {
        labels.push(name)
        last = id
        count = 1
      }
    }
    if !labels.is_empty() {
      steps.push(stages[stage] + " · " + labels.join(" → "))
    }
  }
  if !steps.is_empty() {
    steps.join(" / ") +
    (if field_of(meta, "lens_required") is True {
      say(
        "。必选指令始终执行。", ". Required corrections always apply.",
      )
    } else {
      ""
    })
  } else if !optional && field_of(meta, "lens_optional") is True {
    say("可选校正已关闭。", "Optional corrections are off.")
  } else if field_of(meta, "lens_required") is True || optional {
    say("此阶段没有校正指令。", "No corrections at this stage.")
  } else {
    ""
  }
}

///|
fn sample_description(info : Json, layer : Bool) -> (String, String) {
  let channels = number_of(info, "samples_per_pixel").to_int()
  let rgb = channels == 3 && (layer || text_of(info, "bayer") == "NoCFA")
  let codec = number_of(info, "compression").to_int()
  let label = if layer {
    say("导出图像数据", "Save layer samples")
  } else if codec == 52546 || codec == 34892 || cfa_dct(info) {
    if rgb {
      say("导出解码 RGB", "Save decoded RGB")
    } else {
      say("导出解码 RAW", "Save decoded RAW")
    }
  } else if rgb {
    say("导出 RGB 原码", "Save RGB samples")
  } else {
    say("导出传感器 RAW", "Save sensor RAW")
  }
  let codes = if rgb {
    "RGB"
  } else if channels == 1 {
    say("单通道码值", "single-channel codes")
  } else {
    say("全部通道的码值", "all channel values")
  }
  let hint = if layer {
    if rgb {
      say(
        "按 RGB 顺序写入解码值，未转换到显示色域。", "Decoded RGB in storage order, before display conversion.",
      )
    } else {
      say(
        "保存图像自身的解码值，不应用对齐和方向调整。", "Decoded layer values before alignment or rotation.",
      )
    }
  } else if codec == 52546 {
    say(
      "写入 JPEG XL 解码后的\{codes}。",
      "Saves \{codes} after JPEG XL decoding.",
    ) +
    (if field_of(info, "jxl_distance") is Number(0.0, ..) {
      ""
    } else {
      say(
        "有损压缩丢失的细节无法恢复。", "Details lost to lossy compression cannot be recovered.",
      )
    })
  } else if cfa_dct(info) {
    say(
      "每个感光点写入 JPEG 解码后的 12 位原值，范围 0–4095，尚未应用线性化表。",
      "Each photosite stores a 12-bit JPEG sample from 0–4095, before linearization.",
    )
  } else if codec == 34892 {
    say(
      "写入 JPEG 解码后的\{codes}，范围 0–255，尚未应用校正曲线。",
      "Decoded JPEG \{codes} from 0–255, before correction curves.",
    )
  } else if rgb {
    say(
      "每个像素按 R、G、B 顺序写入三个数值。", "Three samples per pixel in R, G, B order.",
    )
  } else if channels > 1 {
    say(
      "每个像素按文件内的顺序交错写入全部 \{channels} 路读数。",
      "All \{channels} samples interleaved in file order.",
    )
  } else {
    say(
      "按传感器原始顺序保存，包含遮光区域。", "Sensor order, including masked pixels.",
    )
  }
  (label, hint)
}

///|
fn layer_origin(meta : Json, layer : Json) -> String {
  let preview = field_of(layer, "preview")
  let sources = [
    text_of(layer, "semantic_name"),
    text_of(layer, "semantic_instance_id"),
  ]
  for key in ["application", "version", "settings", "date_time"] {
    sources.push(text_of(preview, key))
  }
  if text_of(layer, "role") is ("depth" | "reduced_depth") &&
    field_of(field_of(meta, "depth"), "measure_type") is Number(n, ..) {
    sources.push(
      match n.to_int() {
        1 => say("沿光轴测距", "Distance along the optical axis")
        2 => say("沿像素光线测距", "Distance along the pixel ray")
        _ => say("几何未知", "Unknown depth geometry")
      },
    )
  }
  let source = sources.filter(s => !s.is_empty()).join(" · ")
  if source.is_empty() {
    say("DNG 内嵌图像", "Embedded DNG image")
  } else {
    source
  }
}
