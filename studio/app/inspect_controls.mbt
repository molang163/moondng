// SPDX-License-Identifier: Apache-2.0

///|
fn Inspection::stage_names(self : Inspection) -> Array[String] {
  [
    say("感光点", "Sensor"),
    if text_of(self.info, "bayer") == "NoCFA" &&
      number_of(self.info, "color_planes") != 1 {
      say("相机通道", "Channels")
    } else {
      say("去马赛克", "Demosaic")
    },
    say("白平衡", "Balance"),
    if number_of(self.info, "color_planes") == 1 {
      say("单色成片", "Mono")
    } else {
      say("成片", "sRGB")
    },
  ]
}

///|
fn Inspection::show_stage(self : Inspection, stage : Int32, icc : Bool) -> Unit {
  let planes = number_of(self.info, "color_planes").to_int()
  let mono = planes == 1
  let linear = text_of(self.info, "bayer") == "NoCFA"
  let names = self.stage_names()
  for i in 0..<4 {
    let button = by_id("raw-stage-\{i}")
    let skip = (i == 0 && linear && !mono) || ((i == 1 || i == 2) && mono)
    button.say(names[i])
    button.set_flag("disabled", skip)
    button.attr("aria-pressed", (i == stage).to_string())
    button.attr("aria-keyshortcuts", (i + 1).to_string())
    button.mark("on", i == stage)
    button.attr(
      "title",
      if skip {
        if mono {
          say("单色照片无需这一步", "Skipped for monochrome photos")
        } else {
          say(
            "这张照片已在相机里去马赛克", "Already demosaiced in the camera",
          )
        }
      } else {
        "\{i+1} · \{names[i]}"
      },
    )
  }
  let desc = match stage {
    0 if mono =>
      say(
        "黑白传感器的每个感光点只记录亮度，越亮的地方越白。",
        "Every photosite of a monochrome sensor records brightness. Brighter sites look whiter.",
      )
    0 =>
      say(
        "每个感光点只记录一种颜色的亮度。放大镜里标出了各点前面的滤镜颜色。",
        "Each photosite records the brightness of one color. The magnifier shows the filter in front of each site.",
      )
    1 if planes == 2 =>
      say(
        "用红色和绿色分别显示两个相机通道。", "The two camera channels are shown in red and green.",
      )
    1 if planes > 3 =>
      say(
        "先显示相机的前三个通道，成片时再用全部 \{planes} 个。",
        "The first three of \{planes} channels are shown. The final photo uses them all.",
      )
    1 if linear =>
      say(
        "相机已补齐每个像素的颜色，还没校正光源偏色。", "The camera supplied all color channels. The light still tints the image.",
      )
    1 =>
      say(
        "借用相邻感光点的读数，补齐每个像素缺的两种颜色。光源还没校正，颜色是偏的。",
        "Nearby readings fill in the two colors each pixel lacks. The light still tints the image.",
      )
    2 =>
      say(
        "按拍摄时的光线校正偏色，白色和灰色回到中性。", "Compensate for the light source so white and gray look neutral.",
      )
    _ if icc =>
      say(
        "用内嵌 ICC 配置校正偏色，转换为屏幕上的颜色。", "The embedded ICC profile corrects the color cast and maps colors for display.",
      )
    _ if mono =>
      say(
        "按相机的基准曝光还原明暗，得到黑白照片。", "Apply the camera’s baseline exposure for a monochrome photo.",
      )
    _ if planes > 3 =>
      say(
        "合并全部 \{planes} 个相机通道，转换为屏幕上的 sRGB 颜色。",
        "Combine all \{planes} camera channels into sRGB for display.",
      )
    _ =>
      say(
        "按这台相机的颜色特性换算成屏幕颜色，得到最后看到的照片。",
        "The profile of this camera turns its colors into those of the screen, which gives the final photo.",
      )
  }
  by_id("raw-step").say(desc)
  by_id("raw-process").show(true)
}

///|
fn Inspection::caption(self : Inspection) -> Json {
  let v = self.settings
  let stage = self.stage_names()[v["stage"].to_int()]
  let layer = if self.index < 0 {
    ""
  } else {
    entries(self.meta, "auxiliary")
    .get(self.index)
    .map(layer_name)
    .unwrap_or("")
  }
  let tone = [
      say("自然", "Natural"),
      say("跳过曲线", "Clip"),
      say("线性", "Linear"),
    ][v["tone"].to_int()]
  let mask = if v["mask"] >= 0.0 {
    entries(self.meta, "auxiliary")
    .get(v["mask"].to_int())
    .map(layer_name)
    .unwrap_or("") +
    " · " +
    [say("透明", "Alpha"), say("黑底", "Black"), say("白底", "White")][v["background"].to_int()]
  } else {
    ""
  }
  let p = self.profile()
  let profile = !self.plain() && v["stage"] == 3.0 && v["icc"] == 0.0
  let creative = number_of(p, "tone_points") > 0.0 ||
    !entries(p, "rgb_tables").is_empty() ||
    !entries(p, "look_dims").is_empty()
  let labels : Array[String] = [
    layer,
    if self.plain() {
      ""
    } else {
      stage
    },
    if !self.plain() &&
      text_of(self.info, "bayer") != "NoCFA" &&
      number_of(self.info, "samples_per_pixel") > 1.0 {
      let n = v["sample"].to_int() + 1
      say("第 \{n} 路", "Sample \{n}")
    } else {
      ""
    },
    if self.plain() {
      ""
    } else {
      tone
    },
    if text_of(self.info, "bayer") is ("RGGB" | "GRBG" | "GBRG" | "BGGR") &&
      v["stage"] > 0.0 {
      [say("双线性", "Bilinear"), "Malvar", "AHD"][v["algorithm"].to_int()]
    } else {
      ""
    },
    if v["stage"] < 2.0 || self.plain() {
      ""
    } else if v["stage"] == 3.0 && v["icc"] != 0.0 {
      if v["icc"] == 1.0 {
        say("拍摄时 ICC", "As shot ICC")
      } else {
        say("当前 ICC", "Current ICC")
      }
    } else {
      text_of(p, "name")
    },
    if profile && !entries(p, "profile_gain_dims").is_empty() {
      if v["profileGain"] != 0.0 {
        say("补偿开", "Gain on")
      } else {
        say("补偿关", "Gain off")
      }
    } else {
      ""
    },
    if profile && creative {
      if v["look"] != 0.0 {
        say("风格开", "Look on")
      } else {
        say("风格关", "Look off")
      }
    } else if profile &&
      number_of(p, "hue_sat_maps") > 0.0 &&
      !(field_of(p, "hdr") is True) &&
      v["hueSat"] != 0.0 {
      if v["look"] != 0.0 {
        say("保留高光色相", "Preserve highlight hue")
      } else {
        say("高光先裁切", "Clip highlights first")
      }
    } else {
      ""
    },
    if v["align"] == 1.0 {
      say("已对齐", "Aligned")
    } else {
      ""
    },
    mask,
    if v["lens"] == 1.0 {
      say("镜头校正", "Lens")
    } else {
      ""
    },
    if v["highlights"] == 1.0 {
      say("高光恢复", "Recovery")
    } else {
      ""
    },
    "\{v["bits"]} bit",
  ]
  ToJson::to_json(labels)
}

///|
fn Inspection::calibration(self : Inspection, reply : Js) -> Unit {
  if self.plain() || !reply.flag("profile") {
    return
  }
  let p = reply.get("profile")
  let t = p.num("temperature").round().to_int()
  let mix = (p.num("profile2_weight") * 100.0).round().to_int()
  let third = (p.num("profile3_weight") * 100.0).round().to_int()
  let items = []
  if t > 0 {
    items.push("\{t} K")
  }
  if p.flag("triple") {
    items.push(
      say("三光源 ", "Triple illuminant ") +
      "\{100-mix-third}% / \{mix}% / \{third}%",
    )
  } else if p.flag("dual") {
    items.push(say("双光源 ", "Dual illuminant ") + "\{100-mix}% / \{mix}%")
  } else {
    let n = if third > 0 { 3 } else if mix > 0 { 2 } else { 1 }
    items.push(say("标定 ", "Calibration ") + n.to_string())
  }
  by_id("raw-calibration").say(items.join(" · "))
}

///|
fn Inspection::set(self : Inspection, key : String, value : Double) -> Unit {
  let was_linear = self.value("tone") == 2.0
  let before = self.probe_geometry()
  self.settings[key] = value
  if key == "cameraProfile" || (key == "tone" && was_linear != (value == 2.0)) {
    self.default_look()
  }
  self.apply_settings(before)
}

///|
fn Inspection::probe_geometry(self : Inspection) -> (Double, Double, Double) {
  (self.value("orientation"), self.value("bestQuality"), self.value("align"))
}

///|
fn Inspection::apply_settings(
  self : Inspection,
  before : (Double, Double, Double),
) -> Unit {
  // Both halves use the same sensor coordinates, even for a 180° turn.
  if self.probe_geometry() != before {
    self.canvas.call("clearComparison")
    self.canvas.call("fit")
  }
  self.tools()
  self.change()
}

///|
fn Inspection::tools(self : Inspection) -> Unit {
  let tools = by_id("raw-tools")
  let mut body = tools
  body.clear()
  let v = self.settings
  let info = self.info
  let plain = self.plain()
  let mono = number_of(info, "color_planes") == 1.0
  let stage = v["stage"].to_int()
  let icc = stage == 3 && v["icc"] != 0.0
  let bayer = text_of(info, "bayer") is ("RGGB" | "GRBG" | "GBRG" | "BGGR")
  fn heading(zh : String, en : String) {
    body.add(item("h3", say(zh, en)))
  }
  fn input(key : String, title : String, el : Js, enabled : Bool) -> Js {
    let row = create("label", "")
    row.add(item("span", title))
    el.attr("id", "raw-" + key)
    el.attr("aria-label", title)
    el.set_flag("disabled", !enabled)
    row.add(el)
    body.add(row)
    row
  }
  fn menu(
    key : String,
    title : String,
    options : Array[(Int32, String)],
    enabled : Bool,
  ) {
    let select = create("select", "")
    for o in options {
      raw_option(select, o.0, o.1)
    }
    select.set_str("value", v[key].to_int().to_string())
    select.on("change", _ => {
      self.set(key, parse_number(select.str("value")).unwrap_or(v[key]))
    })
    ignore(input(key, title, select, enabled))
  }
  fn check(key : String, title : String, enabled : Bool) {
    let box = create("input", "")
    box.attr("type", "checkbox")
    box.set_flag("checked", v[key] != 0.0)
    box.on("change", _ => {
      self.set(key, if box.flag("checked") { 1.0 } else { 0.0 })
    })
    ignore(input(key, title, box, enabled))
  }
  if plain {
    let sample = if number_of(info, "sample_format") == 3 {
      say("浮点", "float")
    } else {
      say("整数", "integer")
    }
    body.add(
      item(
        "p",
        "\{layer_name(info)} · \{dimensions(info)} · \{value_of(info, "bits")} bit \{sample} × \{value_of(info, "samples_per_pixel")} · \{compression(info)}",
      ),
    )
    body.add(
      item(
        "p",
        say("方向 ", "Orientation ") +
        value_of(info, "orientation") +
        say(" · 解码 ", " · Decoded in ") +
        "\{self.decode_ms} ms",
      ),
    )
    body.add(item("p", layer_origin(self.meta, info)))
    if text_of(info, "role")
      is ("semantic"
      | "depth"
      | "reduced_depth"
      | "transparency"
      | "reduced_transparency") {
      check("align", say("对齐主图", "Align to main RAW"), true)
      body.add(
        item(
          "p",
          if v["align"] == 1.0 {
            say(
              "已按主图裁剪和方向对齐，指针显示对齐后的灰度值。",
              "Aligned with the RAW crop and orientation. The probe reads aligned gray values.",
            )
          } else {
            say(
              "显示原始范围，PNG 保存线性灰度。指向图像可查看解码值。",
              "Original bounds. PNG keeps linear gray values. Point at the image for decoded samples.",
            )
          },
        ),
      )
    } else {
      body.add(
        item(
          "p",
          say(
            "使用预览自身的颜色信息，导出 sRGB。", "Exported in sRGB using the preview’s own color information.",
          ),
        ),
      )
    }
  } else {
    self.show_stage(stage, icc)
    if bayer {
      menu(
        "algorithm",
        say("去马赛克", "Demosaic"),
        [(0, say("双线性", "Bilinear")), (1, "Malvar"), (2, "AHD")],
        stage > 0,
      )
      check(
        "highlights",
        say("恢复高光", "Recover highlights"),
        stage == 3 && !icc,
      )
    }
    let samples = number_of(info, "samples_per_pixel").to_int()
    if text_of(info, "bayer") != "NoCFA" && samples > 1 {
      menu(
        "sample",
        say("感光点读数", "Sample"),
        Array::makei(samples, i => (i, (i + 1).to_string())),
        true,
      )
    }
    let p = self.profile()
    let curve = stage == 3 &&
      !icc &&
      number_of(p, "tone_points") > 0.0 &&
      v["look"] == 1.0
    menu(
      "tone",
      say("色调曲线", "Tone"),
      [
        (
          0,
          if icc {
            say("ICC 色调", "ICC tone")
          } else if curve {
            say("相机曲线", "Camera curve")
          } else {
            say("自然", "Natural")
          },
        ),
        (1, say("跳过自然曲线", "Clip")),
        (2, say("线性导出", "Linear export")),
      ],
      true,
    )
    if v["tone"] == 2.0 {
      body.add(
        item(
          "p",
          say(
            "预览加 sRGB 曲线，PNG 保留线性值。", "Preview uses sRGB. PNG stays linear.",
          ),
        ),
      )
    }
    if !bayer && !mono && text_of(info, "bayer") != "NoCFA" && stage > 0 {
      body.add(
        item(
          "p",
          if text_of(info, "bayer") == "XTrans" {
            say(
              "使用绿色引导色差插值。", "Green-guided color difference interpolation.",
            )
          } else {
            say(
              "按感光点位置插值。", "Interpolated from the sensor layout.",
            )
          },
        ),
      )
    }
    if !mono {
      menu(
        "single",
        say("光源", "Illuminant"),
        [
          (0, say("自动插值", "Interpolate")),
          (1, say("单光源", "Single")),
        ],
        stage >= 2 && !icc,
      )
    }
    let calibration = item("p", "")
    calibration.attr("id", "raw-calibration")
    body.add(calibration)
    let profiles = entries(info, "camera_profiles")
    let iccs = [(0, say("DNG 相机配置", "DNG profile"))]
    for
      entry in [
        ("as_shot_icc", 1, say("拍摄时 ICC", "As-shot ICC")),
        ("current_icc", 2, say("当前 ICC", "Current ICC")),
      ] {
      if field_of(info, entry.0) is Object(_) {
        iccs.push((entry.1, entry.2))
      }
    }
    if !profiles.is_empty() || iccs.length() > 1 {
      // The profile matters from the white balance on.
      let group = create("div", "")
      body.add(group)
      body = group
      heading("相机配置", "Camera profile")
      if iccs.length() > 1 {
        menu("icc", say("颜色转换", "Conversion"), iccs, stage == 3)
      }
      if profiles.length() > 1 {
        menu(
          "cameraProfile",
          say("配置文件", "Profile"),
          Array::makei(profiles.length(), i => {
            let name = text_of(profiles[i], "name")
            (i, if name.is_empty() { say("默认", "Default") } else { name })
          }),
          stage >= 2 && !icc,
        )
      }
      let summary = [text_of(p, "group"), text_of(p, "name")]
      let look = entries(p, "look_dims")
      if !look.is_empty() {
        summary.push(
          say("风格表 ", "Look table ") +
          look.map(v => v.stringify()).join(" × "),
        )
      }
      let n = number_of(p, "tone_points").to_int()
      if n > 0 {
        summary.push(say("\{n} 点曲线", "\{n}-point curve"))
      }
      let tables = entries(p, "rgb_tables").length()
      if tables > 0 {
        summary.push(say("\{tables} 张 RGB 表", "\{tables} RGB tables"))
      }
      if field_of(p, "hdr") is True {
        summary.push("HDR")
      }
      if field_of(p, "baseline_ev") is Number(x, ..) && x != 0.0 {
        summary.push(
          say("基准曝光 ", "Baseline exposure ") +
          (if x > 0.0 { "+" } else { "" }) +
          "\{to_fixed(x, 2)} EV",
        )
      }
      let summary = summary.filter(s => !s.is_empty())
      body.add(item("p", summary.join(" · ")))
      let active = stage == 3 && !icc
      if entries(p, "profile_gain_dims")
        is [Number(rows, ..), Number(cols, ..), Number(levels, ..)] &&
        levels > 0.0 {
        check(
          "profileGain",
          say("配置增益图", "Profile gain table"),
          active,
        )
        body.add(
          item(
            "p",
            say(
              "\{rows} 行 × \{cols} 列 · 每条曲线 \{levels} 点",
              "\{rows} rows × \{cols} columns · \{levels} points per curve",
            ),
          ),
        )
      }
      let hue = number_of(p, "hue_sat_maps") > 0.0
      if hue && !mono {
        check(
          "hueSat",
          say("色相与饱和度表", "Hue and saturation map"),
          active,
        )
      }
      let creative = n > 0 || tables > 0 || !entries(p, "look_dims").is_empty()
      if creative || (hue && !(field_of(p, "hdr") is True) && v["tone"] == 2.0) {
        check(
          "look",
          if creative {
            say("相机风格", "Camera look")
          } else {
            say("保留高光色相", "Preserve highlight hue")
          },
          active && (creative || v["hueSat"] != 0.0),
        )
      }
      // A single plain profile has nothing to choose or tell.
      group.show(
        stage >= 2 &&
        (group.get("children").num("length") > 2.0 || !summary.is_empty()),
      )
      body = tools
    }
    let masks = [(-1, say("不使用", "None"))]
    for a in entries(self.meta, "auxiliary") {
      let role = text_of(a, "role")
      if role == "semantic" ||
        (role == "transparency" && self.index < 0) ||
        (
          role == "reduced_transparency" &&
          self.index >= 0 &&
          dimensions(a) == dimensions(info) &&
          entries(self.meta, "auxiliary").get(self.index) is Some(image) &&
          field_of(image, "preview") is Object(_)
        ) {
        masks.push((number_of(a, "index").to_int(), raw_layer_title(a)))
      }
    }
    if masks.length() > 1 {
      heading("透明度", "Transparency")
      menu("mask", say("蒙版", "Mask"), masks, true)
      if v["mask"] >= 0.0 {
        menu(
          "background",
          say("背景", "Background"),
          [
            (0, say("透明", "Transparent")),
            (1, say("黑色", "Black")),
            (2, say("白色", "White")),
          ],
          true,
        )
        if v["background"] == 0.0 {
          body.add(
            item(
              "p",
              say(
                "棋盘格表示透明区域，PNG 保留透明度。", "Checkerboard means transparent. PNG preserves alpha.",
              ),
            ),
          )
        } else {
          body.add(
            item(
              "p",
              say(
                "转换到显示颜色前，按蒙版覆盖率与背景合成。",
                "The mask blends the image with the background before display conversion.",
              ),
            ),
          )
        }
      }
    }
  }
  heading("画面与导出", "Image and export")
  menu(
    "orientation",
    say("方向", "Orientation"),
    [
      (0, say("跟随相机", "As shot")),
      (1, say("原始方向", "Original")),
      (2, say("水平镜像", "Flip horizontally")),
      (3, say("旋转 180°", "Rotate 180°")),
      (4, say("垂直镜像", "Flip vertically")),
      (5, say("主对角线翻转", "Transpose")),
      (6, say("顺时针 90°", "90° clockwise")),
      (7, say("副对角线翻转", "Transverse")),
      (8, say("逆时针 90°", "90° anticlockwise")),
    ],
    v["align"] == 0.0,
  )
  if !plain {
    let scale = number_of(info, "best_quality_scale")
    if scale > 0.0 && scale != 1.0 {
      check(
        "bestQuality",
        say("最佳质量尺寸", "Best quality") + " ×\{scale}",
        true,
      )
    }
    if field_of(info, "lens_optional") is True {
      check("lens", say("镜头校正", "Lens corrections"), true)
    }
    let applied = corrections(info, v["lens"] == 1.0, stage == 0)
    if !applied.is_empty() {
      body.add(item("p", applied))
    }
  }
  menu(
    "bits",
    say("PNG 位深", "PNG depth"),
    [(8, "8 bit"), (16, "16 bit")],
    true,
  )
  let kind = if number_of(info, "sample_format") == 3.0 {
    "float32"
  } else if number_of(info, "bits") > 16.0 {
    "uint32"
  } else {
    "uint16"
  }
  let (title, hint) = sample_description(info, plain)
  let samples = item("button", title + " · " + kind)
  samples.attr("id", "raw-samples")
  samples.on("click", _ => self.download(true))
  body.add(samples)
  body.add(item("p", hint))
}
