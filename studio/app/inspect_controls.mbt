// SPDX-License-Identifier: Apache-2.0

///|
fn Inspection::stages(self : Inspection) -> Array[(Int32, String)] {
  let linear = text_of(self.info, "bayer") == "NoCFA"
  let mono = number_of(self.info, "color_planes") == 1.0
  let choices = []
  if !linear || mono {
    choices.push((0, say("感光点灰度", "Sensor")))
  }
  if !mono {
    choices.push(
      (
        1,
        if linear {
          say("相机通道", "Camera channels")
        } else {
          say("去马赛克", "Demosaic")
        },
      ),
    )
    choices.push((2, say("白平衡", "White balance")))
  }
  choices.push(
    (
      3,
      if mono {
        say("单色成片", "Monochrome")
      } else {
        say("sRGB 成片", "sRGB")
      },
    ),
  )
  choices
}

///|
fn Inspection::caption(self : Inspection) -> Json {
  let v = self.settings
  let choices = self.stages()
  let stage = choices
    .search_by(o => o.0 == v["stage"].to_int())
    .map(i => choices[i].1)
    .unwrap_or("")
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
      "\{to_fixed(v["exposure"], 2)} EV"
    },
    if self.plain() {
      ""
    } else {
      tone
    },
    if v["temperature"] > 0.0 {
      "\{v["temperature"]} K"
    } else {
      ""
    },
    if v["tint"] != 0.0 {
      say("色调 ", "Tint ") + v["tint"].to_string()
    } else {
      ""
    },
    if v["brightness"] != 0.0 {
      say("亮度 ", "Brightness ") + v["brightness"].to_string()
    } else {
      ""
    },
    if v["saturation"] != 1.0 {
      say("饱和度 ", "Saturation ") +
      to_fixed(v["saturation"] * 100.0, 0) +
      "%"
    } else {
      ""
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
  self.settings[key] = value
  if key == "cameraProfile" || (key == "tone" && was_linear != (value == 2.0)) {
    self.default_look()
  }
  if key is ("orientation" | "bestQuality" | "align") {
    self.canvas.call("clearComparison")
    self.canvas.call("fit")
  }
  self.tools()
  self.change()
}

///|
fn Inspection::tools(self : Inspection) -> Unit {
  let body = by_id("raw-tools")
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
  fn slider(
    key : String,
    title : String,
    lo : String,
    hi : String,
    step : String,
    enabled : Bool,
  ) {
    let track = create("input", "")
    track.attr("type", "range")
    track.attr("min", lo)
    track.attr("max", hi)
    track.attr("step", step)
    track.set_str(
      "value",
      if key == "temperature" && v[key] == 0.0 {
        "5500"
      } else {
        v[key].to_string()
      },
    )
    let value = create("output", "")
    let sync = () => {
      value.say(
        match key {
          "temperature" =>
            if v[key] == 0.0 {
              say("拍摄时", "As shot")
            } else {
              "\{v[key]} K"
            }
          "exposure" => "\{to_fixed(v[key], 2)} EV"
          "brightness" | "saturation" => "\{to_fixed(v[key] * 100.0, 0)}%"
          _ => v[key].to_string()
        },
      )
    }
    sync()
    let row = input(key, title, value, enabled)
    track.attr("id", "raw-" + key)
    value.attr("id", "raw-" + key + "-value")
    track.attr("aria-label", title)
    track.set_flag("disabled", !enabled)
    row.add(track)
    let mut dragging = false
    let mut before_click : RawHistory? = None
    track.on("mousedown", e => {
      // A range commits the first click before recognizing a double click.
      if e.num("detail") == 1.0 {
        let h = self.histories[self.index]
        before_click = Some({ steps: h.steps.copy(), cursor: h.cursor, })
      }
    })
    track.on("input", _ => {
      dragging = true
      v[key] = parse_number(track.str("value")).unwrap_or(v[key])
      sync()
      self.change(quick=true)
    })
    // A drag back to the starting value may end without firing change.
    for event in ["change", "lostpointercapture", "blur"] {
      track.on(event, _ => {
        if dragging && self.active() {
          dragging = false
          self.change()
        }
      })
    }
    track.on("dblclick", _ => {
      if before_click is Some(h) {
        self.histories[self.index] = h
        before_click = None
      }
      v[key] = if key == "saturation" { 1.0 } else { 0.0 }
      track.set_str(
        "value",
        if key == "temperature" {
          "5500"
        } else {
          v[key].to_string()
        },
      )
      sync()
      self.change()
    })
  }

  if plain {
    body.add(
      item(
        "p",
        "\{layer_name(info)} · \{dimensions(info)} · \{value_of(info, "bits")} bit · \{compression(info)}",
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
    menu("stage", say("显影阶段", "Stage"), self.stages(), true)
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
    let planes = number_of(info, "color_planes").to_int()
    let camera = match planes {
      1 => say("单色数据", "monochrome values")
      2 =>
        say(
          "两个相机通道（分别以红、绿显示）", "the two camera channels in red and green",
        )
      3 => say("相机 RGB", "camera RGB")
      _ => say("前三个相机通道", "the first three camera channels")
    }
    let desc = [
        say(
          "按黑白电平归一化，显示每个感光点的亮度。", "Sensor levels normalized between black and white.",
        ),
        say(
          "显示未经白平衡的\{camera}。",
          "Shows \{camera} before white balance.",
        ),
        say(
          "已白平衡的\{camera}，尚未转换到 sRGB。",
          "Shows \{camera} after white balance, before conversion to sRGB.",
        ),
        if icc {
          say(
            "内嵌 ICC 接管相机颜色与白平衡。", "Embedded ICC handles color and white balance.",
          )
        } else if mono {
          say(
            "保留单色亮度，应用基准曝光与色调曲线。", "Monochrome with baseline exposure and tone.",
          )
        } else if planes > 3 {
          say(
            "使用全部 \{planes} 个通道转换到 sRGB，并应用相机基准曝光。",
            "All \{planes} channels contribute to sRGB with camera baseline exposure.",
          )
        } else {
          say(
            "应用相机标定和基准曝光，转换到 sRGB。", "Camera calibration and baseline exposure in sRGB.",
          )
        },
      ][stage]
    body.add(
      item(
        "p",
        desc +
        (if v["tone"] == 2.0 {
          say(
            " 预览加 sRGB 曲线，PNG 保留线性值。", " Preview uses sRGB. PNG stays linear.",
          )
        } else {
          ""
        }),
      ),
    )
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
    slider("exposure", say("曝光", "Exposure"), "-5", "5", "0.05", true)
    slider("brightness", say("亮度", "Brightness"), "-1", "1", "0.01", true)
    if !mono {
      slider(
        "saturation",
        say("饱和度", "Saturation"),
        "0",
        "2",
        "0.01",
        stage != 0,
      )
      heading("白平衡", "White balance")
      let white = stage >= 2 && !icc
      let picker = item(
        "button",
        say("在照片上取灰", "Pick gray from photo"),
      )
      picker.attr("id", "raw-picker")
      picker.attr("aria-pressed", "false")
      picker.on("click", _ => self.pick(by_id("raw-pickGuide").flag("hidden")))
      body.add(picker)
      slider(
        "temperature",
        say("色温", "Temperature"),
        "1667",
        "15000",
        "1",
        white,
      )
      slider("tint", say("色调", "Tint"), "-150", "150", "1", white)
      let shot = item(
        "button",
        say("使用拍摄时白平衡", "Use as-shot white balance"),
      )
      shot.set_flag("disabled", !white)
      shot.on("click", _ => {
        v["tint"] = 0.0
        self.set("temperature", 0.0)
      })
      body.add(shot)
      menu(
        "single",
        say("光源", "Illuminant"),
        [
          (0, say("自动插值", "Interpolate")),
          (1, say("单光源", "Single")),
        ],
        white,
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
      if field_of(p, "baseline_ev") is Number(x, ..) {
        summary.push("\{to_fixed(x, 2)} EV")
      }
      body.add(item("p", summary.filter(s => !s.is_empty()).join(" · ")))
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
      check("lens", say("可选校正指令", "Optional corrections"), true)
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
