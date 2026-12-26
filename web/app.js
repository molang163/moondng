// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.
"use strict";
const el = id => document.getElementById(id);
const radios = name => Array.from(document.querySelectorAll('input[name="' + name + '"]'));
const stages = radios("stage"), methods = radios("algorithm");
const sliders = ["ev", "brightness", "saturation", "temperature", "tint"];
const timeText = ms => ms < 1000 ? Math.round(ms) + " ms" : (ms / 1000).toFixed(2) + " s";
const signed = (v, n = 0) => (v > 0 ? "+" : "") + v.toFixed(n);
const text = (id, value) => { el(id).textContent = value; };
const workerURL = URL.createObjectURL(new Blob([el("worker").textContent], {type: "text/javascript"}));
let worker, meta, stem, pending, running, rendered;
let edits = [], clickStart;
let cursor = -1;
let revision = 0, ready = false, exporting = false;
const view = createView((x, y, geometry) => {
  if (ready && !exporting) worker.postMessage({kind: "probe", revision, x, y, geometry});
}, (x, y) => {
  if (!ready || exporting) return;
  picking(false);
  worker.postMessage({kind: "white", revision, x, y, single: settings().single});
});

// Keep settings per image, never a second full-resolution decoded frame.
let fileInfo, activeLayer, selecting = false, plain = false;
const histories = new Map();
const indexOfLayer = () => activeLayer?.index ?? -1;
const dimensions = image => image.width + " × " + image.height;
const isCamera = a => [32803, 34892].includes(a.photometric);
const isMap = a => a && !a.preview && !isCamera(a);
function layerName(a) {
  if (!a) return "RAW 主图";
  if (a.role === "semantic") {
    const subject = a.semantic_name.split(":").at(-1);
    return /semanticskymatte/i.test(subject) ? "天空蒙版" : "语义蒙版 · " + subject;
  }
  if (a.role === "enhanced") return "增强图";
  if (a.preview && isCamera(a)) return a.role === "alternative" ? "备选 RAW" : "缩小 RAW";
  return {preview: "相机预览", alternative: "备选预览", transparency: "透明度",
    reduced_transparency: "缩小透明度", depth: "深度图", reduced_depth: "缩小深度图"}[a.role];
}

function layerOption(a) {
  return new Option(a.index + " · " + layerName(a) + "　" + dimensions(a), a.index);
}

function showLayer(info, time) {
  plain = !!info.role;
  meta = plain ? fileInfo : info;
  metadata(meta, time);
  document.body.classList.toggle("plainLayer", plain);
  document.querySelector(".stages").hidden = plain;
  el("layerBadge").hidden = el("layerInfo").hidden = !plain;
  el("cameraInfo").hidden = el("cameraHint").hidden = plain;
  el("alignRow").hidden = !isMap(activeLayer);
  text("sensorLabel", activeLayer ? layerName(activeLayer) + "尺寸" : "主图尺寸");
  const masks = plain ? [] : fileInfo.auxiliary.filter(a =>
    a.role === "semantic" || (!activeLayer && a.role === "transparency") ||
    (activeLayer?.preview && a.role === "reduced_transparency" && a.width === info.width && a.height === info.height));
  el("mask").replaceChildren(new Option("不使用", -1), ...masks.map(layerOption));
  el("maskRow").hidden = !masks.length;
  if (plain) {
    text("layerBadge", layerName(info) + "　" + dimensions(info));
    text("layerRole", info.index + " · " + layerName(info));
    text("layerSize", dimensions(info));
    text("layerType", info.bits + " 位" + (info.sample_format === 3 ? "浮点" : "整数") + " · " + info.samples_per_pixel + " 通道");
    const jpeg = info.bits === 8 && [1, 6].includes(info.photometric) ? "JPEG" : "无损 JPEG SOF3";
    text("layerCodec", info.compression === 52546 ? jpegXLDescription(info) :
      {1: "未压缩", 7: jpeg, 8: "Deflate", 34892: "有损 JPEG"}[info.compression]);
    text("layerOrientation", el("orientation").options[info.orientation].text);
    const origin = info.preview;
    const depth = info.role.endsWith("depth") ? fileInfo.depth : null;
    text("layerSource", [info.semantic_name, info.semantic_instance_id, origin?.application, origin?.version,
      origin?.settings, origin?.date_time, depth && ["几何未知", "沿光轴测距", "沿像素光线测距"][depth.measure_type]]
      .filter(Boolean).join(" · ") || "DNG 内嵌图像");
    text("layerTime", timeText(time));
    text("rawLabel", "导出图像数据");
    text("rawType", info.sample_format === 3 ? "float32" : info.bits > 16 ? "uint32" : "uint16");
    text("rawHint", info.samples_per_pixel === 3 ? " 按 RGB 顺序写入解码值，未转换到显示色域。" : " 保存图像自身的解码值，不应用对齐和方向调整。");
  }
  const saved = histories.get(indexOfLayer());
  defaults();
  if (saved) {
    edits = saved.edits;
    recall(saved.cursor);
  } else {
    change();
  }
}

function updateLayer(o) {
  document.body.classList.toggle("aligned", o.align);
  el("backgroundRow").hidden = o.mask < 0;
  const hint = o.mask >= 0 ? (o.background === 0 ?
    "棋盘格表示透明区域。PNG 保留透明度，直方图统计原有 RGB。" : "在转为显示颜色前，按蒙版覆盖率与背景合成。") :
    o.plain ? (isMap(activeLayer) ? (o.align ? "按 RAW 的裁剪和方向对齐，指针显示对齐后的灰度值。" :
      "显示原始范围，PNG 保存线性灰度。指向图像可查看解码值。") :
      "使用预览自身的颜色信息，导出 sRGB。") : activeLayer?.enhance_params || "";
  text("layerHint", hint);
  el("layerHint").hidden = !hint;
}

el("layer").onchange = () => {
  const index = +el("layer").value;
  if (!fileInfo || selecting || exporting || running || pending) {
    el("layer").value = indexOfLayer();
    return;
  }
  if (meta && cursor >= 0) histories.set(indexOfLayer(), {edits, cursor});
  activeLayer = fileInfo.auxiliary[index];
  edits = [];
  cursor = -1;
  clickStart = undefined;
  meta = rendered = null;
  selecting = true;
  ready = false;
  view.reset();
  lock();
  status("正在读取" + layerName(activeLayer) + "…");
  worker.postMessage({kind: "select", revision: ++revision, index});
};


function picking(active) {
  el("picker").setAttribute("aria-pressed", String(active));
  el("surface").classList.toggle("picking", active);
  el("pickGuide").hidden = !active;
  if (active) {
    status();
    text("pickGuide", el("reference").hidden ? "点选一块光照均匀的中灰区域" : "点选右侧画面中的中灰区域");
  }
}

el("picker").onclick = () => picking(el("pickGuide").hidden);

function status(message = "", error = false) {
  el("status").hidden = !message;
  text("status", message);
  el("status").classList.toggle("error", error);
}

function historyButtons() {
  el("undo").disabled = exporting || cursor <= 0;
  el("redo").disabled = exporting || cursor + 1 >= edits.length;
}

function lock() {
  historyButtons();
  el("layer").disabled = !fileInfo || selecting || exporting || !!pending || !!running;
  el("mask").disabled = el("background").disabled = el("align").disabled = !meta || exporting;
  el("infoTab").disabled = !meta;
  el("controls").disabled = el("reset").disabled = el("bits").disabled = !meta || exporting;
  el("raw").disabled = !meta || exporting || !!pending || !!running || (!ready && !!rendered);
  el("fileTools").disabled = el("raw").disabled || selecting;
  el("png").disabled = el("compare").disabled = !ready || exporting;
  el("picker").disabled = !ready || exporting || !rendered?.profile;
  if (!ready || exporting) picking(false);
  for (const button of stages) button.disabled = !meta || plain || exporting || button.parentElement.hidden;
}

const isBayer = info => ["RGGB", "GRBG", "GBRG", "BGGR"].includes(info?.bayer);
function settings() {
  const cameraProfile = +el("cameraProfile").value;
  const selected = meta?.camera_profiles[cameraProfile];
  const stage = stages.findIndex(button => button.checked);
  const icc = +el("icc").value;
  const useIcc = stage === 3 && icc !== 0;
  const mask = +el("mask").value;
  const background = mask < 0 ? 0 : +el("background").value;
  const creative = !!(selected?.look_dims.length || selected?.tone_points || selected?.rgb_tables.length);
  const hasLook = creative || !!(selected?.hue_sat_maps && !selected.hdr);
  return {
    plain, layerName: activeLayer ? layerName(activeLayer) : "", align: el("align").checked, mask, background,
    maskLabel: mask < 0 ? "" : layerName(fileInfo.auxiliary[mask]) + " · " + ["透明", "黑底", "白底"][background],
    stage, cameraProfile, icc, useIcc, creative, hasLook, look: el("look").checked,
    profileName: meta?.camera_profiles.length > 1 ? selected?.name : "",
    linearRaw: meta?.bayer === "NoCFA",
    bayer: isBayer(meta), mono: meta?.color_planes === 1, wide: meta?.color_planes > 3,
    mosaic: meta?.bayer, multi: el("sampleIndex").length > 1,
    sample: +el("sampleIndex").value, bestQuality: el("bestQuality").checked,
    algorithm: methods.findIndex(button => button.checked),
    exposure: +el("ev").value, brightness: +el("brightness").value,
    saturation: +el("saturation").value, tint: +el("tint").value,
    temperature: el("white").value === "shot" ? 0 : +el("temperature").value,
    single: el("profile").value === "single", lens: el("lens").checked,
    profileGain: el("profileGain").checked, hasProfileGain: !useIcc && !!selected?.profile_gain_dims.length,
    hueSat: el("hueSat").checked, highlights: el("highlights").checked, tone: +el("tone").value,
    orientation: +el("orientation").value, bits: +el("bits").value, previewEdge: mask >= 0 || plain ? 0 : 900,
  };
}

const opcodeNames = ["", "直线畸变校正", "鱼眼校正", "暗角补偿", "标记坏点修复", "指定坏点修复",
  "裁边", "查表映射", "多项式校正曲线", "增益图", "逐行偏移", "逐列偏移", "逐行缩放", "逐列缩放", "扩展畸变校正"];

function showCorrections(o) {
  if (!meta) return;
  const steps = [];
  for (const [stage, list] of meta.opcode_lists.entries()) {
    const groups = [];
    for (const op of list) {
      if (!(o.lens ? op.applied : op.required_only)) continue;
      // The sensor view shares the final crop but skips reconstructed RGB operations.
      if (stage === 2 && !o.stage && op.id !== 6) continue;
      if (groups.at(-1)?.id === op.id) groups.at(-1).count++;
      else groups.push({id: op.id, count: 1});
    }
    if (!groups.length) continue;
    const names = groups.map(({id, count}) => {
      const unit = id === 8 ? "条" : id === 9 ? "张" : "次";
      return (count > 1 ? count + " " + unit : "") + opcodeNames[id];
    });
    steps.push(["原始码值", "线性数据", "重建图像"][stage] + " · " + names.join(" → "));
  }
  text("optics", steps.join(" / ") || "无");
  const empty = !meta.lens_optional && !meta.lens_required ? "没有可用的校正指令。" :
    !o.lens && meta.lens_optional ? "可选校正已关闭。" : "此阶段没有校正指令。";
  text("correction", steps.length ? steps.join("。") +
    (meta.lens_required ? "。必选指令始终执行。" : "。") : empty);
}

function showProfile(o) {
  if (!meta) return;
  const p = meta.camera_profiles[o.cameraProfile];
  const [rows, cols, levels] = p.profile_gain_dims;
  el("profileGainRow").hidden = !levels;
  el("hueRow").hidden = !p.hue_sat_maps;
  // Only linear export can opt into preserving ratios with an SDR HueSatMap alone.
  el("lookRow").hidden = !o.hasLook || (!o.creative && o.tone !== 2);
  text("lookLabel", p.hdr ? "相机风格 · HDR" : o.creative ? "相机风格" : "保留高光色相");
  text("profileGainGrid", levels ? rows + " 行 × " + cols + " 列 · 每条曲线 " + levels + " 点" : "无可用表");
  text("baseline", o.useIcc ? "ICC 模式下停用" : signed(p.baseline_ev, 2) + " EV");
  text("profileName", [p.group, p.name || "默认", p.hdr ? "HDR" : "",
    o.useIcc ? "已切换到 ICC" : ""].filter(Boolean).join(" · "));
  text("lookInfo", [p.look_dims.length ? "风格表 " + p.look_dims.join(" × ") : "",
    p.tone_points ? p.tone_points + " 点曲线" : "",
    p.rgb_tables.length ? p.rgb_tables.length + " 张 RGB 表" : ""].filter(Boolean).join(" · ") || "无");
  el("cameraProfile").disabled = o.stage < 2 || o.useIcc;
  el("icc").disabled = o.stage !== 3;
  el("look").disabled = o.stage !== 3 || o.useIcc || (!o.creative && !o.hueSat);
  el("tone").options[0].text = o.useIcc ? "ICC 色调" :
    o.stage === 3 && o.look && p.tone_points ? "相机曲线" :
    o.stage === 3 && meta.colorimetric_reference ? "原有色调" : "自然";
}

function updateLabels(o) {
  updateLayer(o);
  if (o.plain) return;
  showProfile(o);
  text("evValue", signed(o.exposure, 2) + " EV");
  text("brightnessValue", signed(Math.round(o.brightness * 100)));
  text("saturationValue", Math.round(o.saturation * 100) + "%");
  text("temperatureValue", o.temperature ? o.temperature + " K" :
    rendered?.profile?.temperature ? "约 " + Math.round(rendered.profile.temperature) + " K" :
    rendered?.profile ? "未知" : "拍摄时");
  text("tintValue", signed(o.tint));
  const interpolation = o.mosaic === "XTrans" ? "绿色引导色差" : "按感光点位置插值";
  text("methodHint", o.linearRaw ? "LinearRaw" : !o.stage ? "单色采样" :
    !o.bayer ? interpolation : ["邻域平均", "5 × 5 梯度修正", "自适应方向"][o.algorithm]);
  const camera = meta?.color_planes === 2 ? "两个相机通道（分别以红、绿显示）" :
    o.wide ? "前三个相机通道" : "相机 RGB";
  text("description", [
    "按黑白电平归一化，每个位置显示一个感光点的亮度。",
    (o.linearRaw ? "逐通道校正电平，显示" : "插值后显示") + "未经白平衡的" + camera + "。",
    "白平衡后的" + camera + "，尚未转换到 sRGB。",
    o.useIcc ? "使用内嵌 ICC 转换到 sRGB。白平衡和相机风格由该配置接管。" :
    o.mono ? "保留单色亮度，应用相机基准曝光与色调曲线。" :
      (o.wide ? "使用全部 " + meta.color_planes + " 个通道" : "按相机标定") + "转换到 sRGB，并应用相机基准曝光。",
  ][o.stage] + (o.tone === 2 ? " 预览加 sRGB 曲线，导出保留线性值。" : ""));
  for (const button of methods) button.disabled = !o.stage || !o.bayer;
  el("saturation").disabled = !o.stage || o.mono;
  for (const id of ["white", "tint", "temperature", "profile"]) el(id).disabled = o.stage < 2 || o.mono || o.useIcc;
  el("profileGain").disabled = el("hueSat").disabled = o.stage !== 3 || o.useIcc;
  el("highlights").disabled = o.stage !== 3 || !o.bayer || o.useIcc;
  const profile = rendered?.profile;
  let message = o.stage < 2 ? "此阶段不应用白平衡。" : "";
  if (o.useIcc) {
    message = o.icc === 1 ? "拍摄时 ICC 已启用" : "当前 ICC 已启用";
  } else if (o.stage >= 2 && profile) {
    const mix = Math.round(profile.profile2_weight * 100);
    const third = Math.round(profile.profile3_weight * 100);
    const weights = [1 - profile.profile2_weight - profile.profile3_weight,
      profile.profile2_weight, profile.profile3_weight];
    message = profile.triple ? "三光源插值　" + weights.map(w => Math.round(w * 100) + "%").join(" / ") :
      profile.dual ? "双光源插值　" + (100 - mix) + "% / " + mix + "%" :
      "采用第 " + (third ? 3 : mix ? 2 : 1) + " 组标定";
  }
  text("calibration", message);
}

function defaultLook() {
  const p = meta?.camera_profiles[+el("cameraProfile").value];
  el("look").checked = !p?.hdr && +el("tone").value !== 2 && !!(p?.look_dims.length || p?.tone_points);
}

function defaults() {
  el("mask").value = -1;
  el("background").value = 0;
  el("align").checked = false;
  stages[3].checked = methods[0].checked = true;
  for (const name of sliders) el(name).value = el(name).defaultValue;
  for (const name of ["tone", "orientation", "bits", "white", "profile"]) el(name).selectedIndex = 0;
  el("profileGain").checked = el("hueSat").checked = true;
  el("icc").value = 0;
  el("cameraProfile").value = meta?.selected_profile ?? 0;
  defaultLook();
  el("bestQuality").checked = el("highlights").checked = false;
  el("sampleIndex").selectedIndex = 0;
  el("lens").checked = !!meta?.lens_optional;
  updateLabels(settings());
}

const attachments = {
  xmp: ["XMP", ".xmp"], iptc: ["IPTC", ".iptc.bin"],
  "maker-note": ["MakerNote", ".maker-note.bin"], private: ["相机私有数据", ".private.bin"],
  original: ["内嵌原件", "-original.raw"],
};

function compatibility(report) {
  const count = report.issues.length;
  text("compatSummary", "DNG " + report.file_version + (count ? " · " + count + " 项提示" : ""));
  el("compatSummary").classList.toggle("notice", count > 0);
  text("version", report.file_version);
  text("backwardVersion", report.backward_version + (report.backward_version_explicit ? "" : "（默认）"));
  text("minimumReader", report.minimum_reader);
  const names = {"masked pixels": "遮光像素", "floating-point samples": "浮点采样", "lossy JPEG": "有损 JPEG"};
  el("requirements").replaceChildren(...report.requirements.map(({feature, version}) => {
    const li = document.createElement("li");
    li.textContent = (names[feature] || feature) + " · " + version;
    return li;
  }));
  const messages = {
    DNGVersion: "以下功能在更高版本中引入",
    DNGBackwardVersion: "声明的最低版本偏低，旧软件可能无法读取主图",
    Orientation: "方向信息缺失、未知或格式有误。可在「调节」中设置画面方向",
    UniqueCameraModel: "相机型号标识缺失或格式有误",
    ColorMatrix1: "彩色相机配置缺少颜色矩阵",
    SemanticName: "语义蒙版名称缺失或格式有误",
    EnhanceParams: "增强图处理参数缺失或格式有误",
    PhotometricInterpretation: "附图的颜色类型与用途不符",
    BlackLevel: "有遮光像素，缺少黑电平估计值",
    GPSLatitude: "纬度无效，已忽略",
    GPSLongitude: "经度无效，已忽略",
    ExposureTime: "曝光时间无效，已忽略",
    FNumber: "光圈值无效，已忽略",
  };
  const sharedMessages = {
    "duplicate tag, using the last entry": "标签重复，已采用最后一项",
    "ignoring unexpected nonzero Exif NextIFD": "已忽略异常的 Exif 后续目录指针",
    "ignoring NextIFD inside a numeric tag value": "后续目录指针落在数值标签内，已忽略该指针",
    "zero over zero, using the default 0 EV": "基准曝光写成了 0/0，已采用默认值 0 EV",
    "expected RATIONAL, read SRATIONAL": "拍摄参数类型不标准，已按有符号分数读取",
    "expected DOUBLE, read rational noise coefficients": "噪声参数类型不标准，已按分数读取",
    "zero denominator in tag 50738": "抗混叠强度分母为零，已采用默认值 1",
    "expected BYTE, using 16 UNDEFINED bytes": "摘要类型不标准，已按 16 字节读取",
    "extra version bytes, using the first four": "版本号含多余字节，已读取前四个字节",
    "empty tag, treating it as absent": "已忽略空标签",
    "reset value scales at zero saturation to 1": "已修正色彩表中灰色的亮度倍率",
  };
  const groups = new Map();
  for (const {field, message} of report.issues) {
    // A padded version and a version conflict can refer to the same field.
    const summary = sharedMessages[message] || messages[field] || "元数据格式异常";
    if (!groups.has(summary)) {
      const li = document.createElement("li");
      li.textContent = summary;
      groups.set(summary, li);
    }
    const detail = document.createElement("small");
    detail.textContent = field + " · " + message;
    groups.get(summary).append(detail);
  }
  el("compatIssues").replaceChildren(...groups.values());
}

function fileMetadata(info) {
  compatibility(info.compatibility);
  const c = info.capture, t = c.exposure_time, seq = info.sequence, stats = info.image_stats;
  const line = [c.focal_length && +c.focal_length.toFixed(1) + " mm",
    c.f_number && "ƒ/" + +c.f_number.toFixed(1),
    t && (t < 0.25 ? "1/" + Math.round(1 / t) : +t.toFixed(2)) + " s",
    c.iso && "ISO " + c.iso].filter(Boolean).join("　");
  text("captureLine", line);
  el("captureLine").hidden = !line;
  const details = el("captureDetails");
  details.replaceChildren();
  function row(label, value) {
    if (!value) return;
    const key = document.createElement("dt"), data = document.createElement("dd");
    key.textContent = label;
    data.textContent = value;
    details.append(key, data);
  }
  row("镜头", c.lens_model);
  if (c.date_time_original) row("拍摄时间", c.date_time_original + (c.offset_time_original || ""));
  const [top, left, bottom, right] = info.default_user_crop;
  const percent = v => +(100 * v).toFixed(2) + "%";
  if (top || left || bottom !== 1 || right !== 1)
    row("用户裁剪", percent(right - left) + " × " + percent(bottom - top));
  if (info.masked_areas.length) row("遮光区域", info.masked_areas.length + " 处");
  if (info.hints.noise_profile.length) row("噪声模型", info.hints.noise_profile.length + " 组");
  if (seq) row("拍摄序列", seq.sequence_type + " · " + (seq.index || "?") + " / " + (seq.count || "?"));
  if (stats) row("图像统计", stats.weighted_average != null
    ? "加权均值 " + +stats.weighted_average.toPrecision(4) : "已写入");
  details.hidden = !details.childElementCount;
  const checks = [c.raw_image_digest, c.new_raw_image_digest, c.original_raw_file_digest].filter(Boolean);
  el("verify").hidden = !checks.length;
  el("checkResult").className = "";
  text("checkResult", checks.length ? checks.length + " 项摘要待校验" : "原片未写入校验摘要");
  el("packet").replaceChildren(...c.packets.map((p, index) => {
    const n = Number(p.byte_count);
    const size = n < 1024 ? n + " B" : n < 1048576 ? (n / 1024).toFixed(1) + " KiB" : (n / 1048576).toFixed(1) + " MiB";
    return new Option(attachments[p.kind][0] + " · " + size, index);
  }));
  el("attachmentRow").hidden = !c.packets.length;
}

function jpegXLDescription(info) {
  return ["JPEG XL", info.jxl_bits ? info.jxl_bits + " 位码流" : "",
    info.jxl_distance == null ? "" : info.jxl_distance === 0 ? "无损" : "有损 D " + Number(info.jxl_distance.toPrecision(4)),
    info.jxl_effort ? "编码档位 " + info.jxl_effort : "",
    info.jxl_decode_speed ? "解码速度 " + info.jxl_decode_speed : ""].filter(Boolean).join(" · ");
}

function metadata(info, time) {
  const dims = r => r.width + " × " + r.height;
  const area = r => dims(r) + "　(" + r.x + ", " + r.y + ")";
  const j = info.first_sof3;
  const cfaDct = info.compression === 7 && !j && info.bits === 12;
  const lossy = info.compression === 34892;
  const xl = info.compression === 52546;
  const floating = info.sample_format === 3;
  text("model", info.model.trim() || info.make.trim() || "未知机型");
  text("sensor", dims(info));
  const linear = info.bayer === "NoCFA", mono = info.color_planes === 1;
  const rgb = linear && info.color_planes === 3, bayer = isBayer(info);
  const sensor = mono ? "单色" : linear ? (rgb ? "RGB" : info.color_planes + " 通道") :
    info.bayer === "XTrans" ? "X-Trans" : bayer ? info.bayer : info.cfa_repeat_dim.join(" × ") + " CFA";
  text("cfa", (linear ? "LinearRaw · " : "") + sensor +
    (info.cfa_layout > 1 ? " · 布局 " + info.cfa_layout : "") +
    (!linear && info.samples_per_pixel > 1 ? " · " + info.samples_per_pixel + " 路读数" : ""));
  stages[0].parentElement.hidden = linear && !mono;
  stages[0].nextElementSibling.textContent = bayer ? "Bayer 灰度" : "传感器灰度";
  stages[1].parentElement.hidden = stages[2].parentElement.hidden = mono;
  stages[1].nextElementSibling.textContent = linear ? (rgb ? "相机 RGB" : "相机通道") : "去马赛克";
  stages[1].parentElement.title = linear ? "直接读取相机数据 (1 / 2)" : "重建相机通道 (2)";
  stages[2].parentElement.title = "平衡后的相机通道 (3)";
  stages[3].nextElementSibling.textContent = mono ? "单色成片" : "sRGB 成片";
  text("methodTitle", mono ? "单色原片" : rgb ? "三通道原片" : linear ? "多通道原片" :
    bayer ? "去马赛克算法" : sensor);
  el("methods").hidden = el("highlights").parentElement.hidden = !bayer;
  el("saturation").parentElement.hidden = el("white").closest("section").hidden = mono;
  el("sampleRow").hidden = linear || info.samples_per_pixel === 1;
  el("sampleIndex").replaceChildren(...Array.from({length: linear ? 1 : info.samples_per_pixel},
    (_, i) => new Option("第 " + (i + 1) + " 路", String(i))));
  el("qualityRow").hidden = info.best_quality_scale === 1;
  text("qualityLabel", "最佳质量尺寸 · ×" + Number(info.best_quality_scale.toPrecision(5)));
  text("rawLabel", xl || lossy ? (rgb ? "导出解码 RGB" : "导出解码 RAW") : rgb ? "导出 RGB 原码" : "导出传感器 RAW");
  text("rawType", floating ? "float32" : info.bits > 16 ? "uint32" : "uint16");
  const codes = rgb ? " R、G、B" : info.samples_per_pixel === 1 ? "单通道码值" : "全部通道的码值";
  text("rawHint", xl ? " 写入 JPEG XL 解码后的" + codes + "。" +
    (info.jxl_distance === 0 ? "" : "有损压缩丢失的细节无法恢复。") :
    cfaDct ? " 每个感光点写入 JPEG 解码后的 12 位原值，范围 0–4095，尚未应用线性化表。" :
    lossy ? " 每个像素写入 JPEG 解码后的" + codes + "，范围 0–255，尚未应用校正曲线。" :
    rgb ? " 每个像素按 R、G、B 顺序写入三个数值。" :
    info.samples_per_pixel > 1 ? " 每个像素按文件内的顺序交错写入全部 " + info.samples_per_pixel + " 路读数。" : "");
  const layout = [info.tile_count ? info.tile_count + " 块 · " + info.tile_width + " × " +
    info.tile_height : info.strip_count + " 个条带"];
  if (info.big_tiff) layout.unshift("BigTIFF");
  if (info.planar_configuration === 2) layout.push("分平面");
  if (info.sub_tile_cols > 1 || info.sub_tile_rows > 1) layout.push("子块 " + info.sub_tile_cols + " × " + info.sub_tile_rows);
  if (info.row_interleave_factor > 1) layout.push("行交错 ×" + info.row_interleave_factor);
  if (info.column_interleave_factor > 1) layout.push("列交错 ×" + info.column_interleave_factor);
  if (info.recovered_strip_size) layout.push("按整行修正长度");
  text("storage", layout.join(" · "));
  text("depth", info.bits + (floating ? " 位浮点" : " 位无符号整数") + " · " + (info.little_endian ? "小端" : "大端"));
  text("codec", info.compression === 8 ? "Deflate · 预测器 " + info.predictor :
    xl ? jpegXLDescription(info) : cfaDct ? "有损 JPEG SOF1 · 12 位 CFA" :
    lossy ? "有损 JPEG · 8 位" : j ? "无损 JPEG SOF3 · 首块 " + j.precision + " 位 / " + j.components +
    " 分量 / 预测器 " + j.predictor + " / Pt " + j.point_transform +
    (info.sof3_overrange ? " · 已保留 " + info.sof3_overrange + " 个超出标称位深的值" : "") : "未压缩");
  const black = info.black.length <= 16 ? [...new Set(info.black)].map(x => +x.toFixed(3)).join(", ") :
    "周期 " + info.black_repeat_dim.join(" × ");
  const varying = info.black_delta_h.length || info.black_delta_v.length;
  text("levels", black + (varying ? "（含行列修正，峰值 " + info.black_max.map(x => +x.toFixed(3)).join(", ") + "）" : "") +
    " / " + [...new Set(info.white_levels)].join(", "));
  text("lut", info.linearization_entries ? info.linearization_entries + " 项" : "无");
  text("active", area(info.active));
  text("crop", info.default_crop_size.join(" × ") + "　(" +
    info.default_crop_origin.map((v, i) => v + (i ? info.active.y : info.active.x)).join(", ") + ")");
  text("pixelScale", info.default_scale.map(v => Number(v.toPrecision(5))).join(" × ") +
    (info.best_quality_scale === 1 ? "" : " · 最佳质量再乘 " + Number(info.best_quality_scale.toPrecision(5))));
  text("rotation", el("orientation").options[info.orientation].text);
  el("cameraProfile").replaceChildren(...info.camera_profiles.map((p, i) =>
    new Option(p.name || "默认", i)));
  el("cameraProfile").value = info.selected_profile;
  el("cameraProfileRow").hidden = info.camera_profiles.length < 2;
  const icc = el("icc");
  icc.replaceChildren(new Option("DNG 相机配置", 0));
  const descriptions = [];
  for (const [profile, name, index] of [[info.as_shot_icc, "拍摄时", 1], [info.current_icc, "当前", 2]]) {
    if (!profile) continue;
    icc.add(new Option(name + " ICC", index));
    descriptions.push(name + " " + profile.input_space + " → " + profile.pcs + " · " + profile.transform);
  }
  el("iccRow").hidden = icc.length === 1;
  text("colorimetricReference", ["场景", "输出（ICC）", "输出（可含 HDR）"][info.colorimetric_reference]);
  text("iccInfo", [...descriptions, ...info.icc_warnings].join(" / ") || "无");
  text("decodeTime", timeText(time));
  el("lens").checked = info.lens_optional;
  el("lens").disabled = !info.lens_optional;
}

// Keep only the latest requested edit. A draft may reuse a frame only if
// geometry, reconstruction and pre-matrix operations are unchanged.
function pump() {
  if (!pending || running) return;
  running = pending;
  pending = null;
  lock();
  // Keep inactive controls in undo history, but never send a DNG white
  // balance or highlight estimate into the independent ICC path.
  const o = running.options;
  const options = o.useIcc ? {...o, temperature: 0, tint: 0, single: false, highlights: false,
    cameraProfile: -1, look: false} : {...o, icc: 0, look: o.stage === 3 && o.hasLook && o.look};
  worker.postMessage({...running, options});
}

// Store settings only. A released drag, including its final return to
// the starting value, makes at most one edit. Never cache full RGB frames.
function remember(options) {
  if (cursor >= 0 && Object.keys(options).every(k => edits[cursor][k] === options[k])) return;
  edits.length = cursor + 1;
  edits.push(options);
  if (edits.length > 65) edits.shift();
  cursor = edits.length - 1;
  historyButtons();
}

function recall(index) {
  if (!meta || exporting || !edits[index]) return;
  const o = edits[index];
  if (o.orientation !== +el("orientation").value || o.bestQuality !== el("bestQuality").checked || o.align !== el("align").checked) {
    view.clearComparison();
    view.fit();
  }
  stages[o.stage].checked = methods[o.algorithm].checked = true;
  for (const id of ["brightness", "saturation", "tint", "tone", "orientation", "bits"]) {
    el(id).value = o[id];
  }
  el("align").checked = o.align;
  el("mask").value = o.mask;
  el("background").value = o.background;
  el("ev").value = o.exposure;
  if (o.temperature) el("temperature").value = o.temperature;
  el("white").value = o.temperature ? "manual" : "shot";
  el("profile").value = o.single ? "single" : "auto";
  el("lens").checked = o.lens;
  el("cameraProfile").value = o.cameraProfile;
  el("icc").value = o.icc;
  el("look").checked = o.look;
  el("hueSat").checked = o.hueSat;
  el("profileGain").checked = o.profileGain;
  el("highlights").checked = o.highlights;
  el("sampleIndex").value = o.sample;
  el("bestQuality").checked = o.bestQuality;
  cursor = index;
  historyButtons();
  change();
}

el("undo").onclick = () => recall(cursor - 1);
el("redo").onclick = () => recall(cursor + 1);

function change(quick = false) {
  if (!meta || exporting) return;
  const options = settings();
  if (!quick) remember(options);
  updateLabels(options);
  if (!quick) showCorrections(options);
  revision++;
  ready = false;
  text("point", meta.compression === 34892 || meta.compression === 52546 ?
    meta.bayer === "NoCFA" && meta.color_planes === 3 ? "指向照片查看解码 RGB" : "指向照片查看解码值" :
    "指向照片查看原值");
  if (plain) text("point", options.align ? "指向图像查看对齐值" : "指向图像查看解码值");
  if (quick && !plain && options.mask < 0 && rendered && rendered.options.mask < 0 && running?.kind !== "render") {
    if (["stage", "orientation", "algorithm", "lens", "highlights", "sample", "bestQuality", "cameraProfile", "icc"].every(k => options[k] === rendered.options[k])) {
      pending = {kind: "draft", revision, options};
      pump();
      return;
    }
  }
  pending = {kind: "render", revision, options};
  status(plain ? "正在绘制图像…" : "正在显影全图…");
  pump();
}

function complete(data) {
  const request = running;
  running = null;
  if (data.kind === "render") {
    rendered = data.error ? null : {profile: data.profile, options: request.options};
  }
  if (data.revision !== revision) {
    // A newer slider position can already be waiting as we show this one.
    if (data.kind === "draft" && pending?.kind === "draft" && !data.error) {
      view.show(data, request.options);
    }
    if (pending?.kind === "draft" && !rendered) pending.kind = "render";
    pump();
    return;
  }
  if (data.error) {
    view.reset();
    rendered = null;
    status(errorText(data.error), true);
  } else {
    view.show(data, request.options);
    ready = data.kind === "render";
    if (ready) {
      if (data.profile?.temperature && !request.options.temperature) {
        el("temperature").value = Math.round(data.profile.temperature);
      }
      updateLabels(request.options);
    }
    status();
  }
  lock();
}

function errorText(message) {
  if (/out of memory|memory limit|allocation failed|array buffer allocation/i.test(message)) {
    return "解码这张照片需要更多内存。请关闭其他标签页后重试，或使用原生命令行工具。";
  }
  if (message.includes("SOF3")) return "主图不是支持的无损 JPEG SOF3，无法解码。";
  if (message.includes("temperature") || message.includes("tint")) {
    return "这组色温和色偏超出了相机的可用范围。请调低偏移或重置。";
  }
  if (message.includes("truncated TIFF")) return "文件不完整，无法读取 TIFF 头。";
  if (message.includes("TIFF byte order") || message.includes("TIFF magic")) {
    return "无法识别文件格式，请选择 DNG 原片。";
  }
  if (message.includes("outside file") || message.includes("truncated")) {
    return "文件不完整或数据位置有误。" + message;
  }
  if (message.includes("unsupported DNG")) return "暂不支持这份 DNG。" + message;
  if (message.includes("invalid DNG")) return "这份 DNG 的数据有误。" + message;
  return message;
}

function receive({data}) {
  const {kind, error} = data;
  if (kind === "probe") {
    if (!ready || error || data.revision !== revision) return;
    const s = data.site;
    const reading = document.createElement("span");
    if (plain) {
      let value = s.aligned != null ? "对齐值 " + s.aligned + " / " + (2 ** s.bits - 1) :
        "解码值 " + s.codes.map(v => Number(v.toPrecision(9))).join(" / ");
      if (s.distance != null) {
        const distance = typeof s.distance === "number" ? Number(s.distance.toPrecision(5)) : s.distance;
        value += " · " + distance + (fileInfo.depth?.units === 1 ? " m" : "（单位未知）");
      }
      reading.textContent = " · " + value;
      el("point").replaceChildren((s.aligned != null ? "输出" : "图像") + " (" + s.x + ", " + s.y + ")", reading);
      return;
    }
    const rgb = meta.compression === 34892 || meta.compression === 52546 ? " · 解码 RGB " : " · RGB ";
    const label = meta.compression === 52546 || meta.compression === 34892 ? " · 解码值 " : " · 原值 ";
    // Nine significant digits round-trip finite binary32, including tiny sensor values.
    const format = v => meta.sample_format !== 3 ? v : Object.is(v, -0) ? "-0" : Number(v.toPrecision(9));
    reading.textContent = s.rgb ? (s.rgb.length === 3 ? rgb : " · 通道 ") + s.rgb.map(format).join(" / ") :
      s.mono != null ? " · 单色" + label + format(s.mono) :
      " · " + ("RGBCMYW"[s.channel] || "最近采样点") + (meta.samples_per_pixel > 1 ? " 第 " + (s.sample + 1) + " 路" : "") + label + format(s.value);
    reading.title = reading.textContent.trim();
    el("point").replaceChildren((s.rgb ? (activeLayer ? "图像 (" : "主图 (") : "传感器 (") + s.x + ", " + s.y + ")", reading);
  } else if (kind === "white") {
    if (!ready || data.revision !== revision || exporting) return;
    if (error) return status("这块区域过暗、过亮或偏色太强。请重新取灰。", true);
    el("white").value = "manual";
    el("temperature").value = Math.round(data.profile.temperature);
    el("tint").value = Math.round(data.profile.tint);
    change();
  } else if (kind === "render" || kind === "draft") {
    complete(data);
  } else if (kind === "load") {
    if (error) return closePhoto(errorText(error));
    fileInfo = data.meta;
    fileMetadata(fileInfo);
    el("layer").replaceChildren(new Option("RAW 主图　" + dimensions(fileInfo), -1), ...fileInfo.auxiliary.map(layerOption));
    el("layers").hidden = !fileInfo.auxiliary.length;
    showLayer(fileInfo, data.time);
  } else if (kind === "select") {
    if (data.revision !== revision) return;
    selecting = false;
    if (error) {
      for (const id of ["maskRow", "backgroundRow", "alignRow", "layerBadge", "layerHint"]) el(id).hidden = true;
      lock();
      return status("无法读取这张图像，可切换到其他图像。" + error, true);
    }
    showLayer(data.meta, data.time);
  } else {
    exporting = false;
    lock();
    if (kind === "verify") {
      const bad = data.checks?.filter(check => !check.matches);
      const ok = !error && data.checks?.length && !bad.length;
      el("checkResult").className = ok ? "good" : "error";
      text("checkResult", ok ? data.checks.length + " 项摘要一致" :
        bad?.length ? "摘要不符 · " + bad.map(check => check.tag).join("、") : "校验失败");
      return status(error || "", !!error);
    }
    if (error) return status("导出失败 · " + error, true);
    const link = document.createElement("a");
    const type = kind === "png" ? "image/png" : "application/octet-stream";
    link.href = URL.createObjectURL(new Blob([data.bytes], {type}));
    const layer = activeLayer ? "-layer-" + indexOfLayer() : "";
    const mask = kind === "png" && rendered.options.mask >= 0 ? "-mask-" + rendered.options.mask : "";
    link.download = kind === "attachment" ? stem + attachments[fileInfo.capture.packets[data.index].kind][1]
      : stem + layer + mask + "." + kind;
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 30000);
    status();
  }
}

function panel(info) {
  el("editTab").setAttribute("aria-pressed", String(!info));
  el("infoTab").setAttribute("aria-pressed", String(info));
  el("editor").hidden = info;
  el("info").hidden = !info;
  document.querySelector(".panels").scrollTop = 0;
}

function closePhoto(error = "") {
  histories.clear();
  fileInfo = activeLayer = null;
  el("packet").replaceChildren();
  el("captureDetails").replaceChildren();
  el("compatibility").open = false;
  el("requirements").replaceChildren();
  el("compatIssues").replaceChildren();
  for (const id of ["compatSummary", "version", "backwardVersion", "minimumReader"]) text(id, "");
  text("captureLine", "");
  text("checkResult", "");
  selecting = plain = false;
  el("layers").hidden = el("layerBadge").hidden = true;
  document.querySelector(".stages").hidden = false;
  document.body.classList.remove("plainLayer", "aligned");
  edits.length = 0;
  clickStart = undefined;
  cursor = -1;
  worker?.terminate();
  worker = meta = pending = running = rendered = null;
  revision++;
  ready = exporting = false;
  view.reset();
  lock();
  document.body.classList.remove("editing");
  el("work").hidden = el("home").hidden = el("filename").hidden = true;
  document.querySelector(".export").hidden = true;
  el("welcome").hidden = false;
  status(error, !!error);
}

async function openPhoto(file) {
  if (!file) return;
  closePhoto();
  if (file.size > 256 * 1024 * 1024) return status("文件超过浏览器版的 256 MiB 上限", true);
  status("正在解码 DNG 主图…");
  stem = file.name.replace(/\.(?:dng|tiff?)$/i, "") || "photo";
  text("filename", file.name);
  el("welcome").hidden = true;
  el("work").hidden = el("home").hidden = el("filename").hidden = false;
  document.querySelector(".export").hidden = false;
  document.body.classList.add("editing");
  defaults();
  panel(false);
  el("infoTab").disabled = true;
  const session = new Worker(workerURL);
  worker = session;
  worker.onmessage = e => {
    if (session !== worker) return;
    receive(e);
  };
  worker.onerror = () => {
    if (session === worker) closePhoto("显影线程意外停止。大图可能需要更多内存，请关闭其他标签页后重试。");
  };
  // WebKit cannot reliably read a File cloned into a Blob worker on file://.
  // Transfer the bytes and ignore a late read after switching photographs.
  try {
    const buffer = await file.arrayBuffer();
    if (session === worker) session.postMessage({kind: "load", buffer}, [buffer]);
  } catch {
    if (session === worker) closePhoto("无法读取本地文件，请重新选择原片。");
  }
}

el("open").onclick = el("choose").onclick = () => el("file").click();
el("file").onchange = event => {
  openPhoto(event.target.files[0]);
  event.target.value = "";
};

const photoNames = {1043: "LG-H815", 5098: "PowerShot-S3-IS", 2671: "Canon-EOS-60D", 5961: "Pixel-6-Pro"};
function sample(id) {
  const encoded = el("raw-" + id).textContent;
  const binary = atob(encoded);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < bytes.length; i++) bytes[i] = binary.charCodeAt(i);
  openPhoto(new File([bytes], photoNames[id] + ".dng"));
}

if (el("raw-5098")) {
  const gallery = !!el("raw-1043");
  el("gallery").hidden = !gallery;
  el("credit").hidden = gallery;
  el("try").hidden = false;
  if (!gallery) el("try").querySelector("span").textContent = "试用佳能样片";
  el("try").onclick = () => sample(gallery ? 1043 : 5098);
  for (const button of document.querySelectorAll("[data-sample]")) {
    button.onclick = () => sample(button.dataset.sample);
  }
}

window.ondragover = event => {
  event.preventDefault();
  if (event.dataTransfer.types.includes("Files")) document.body.classList.add("drag");
};
window.ondragleave = event => {
  if (!event.relatedTarget) document.body.classList.remove("drag");
};
window.ondrop = event => {
  event.preventDefault();
  document.body.classList.remove("drag");
  openPhoto(event.dataTransfer.files[0]);
};
el("home").onclick = () => closePhoto();
el("about").onclick = () => el("licenses").showModal();
el("editTab").onclick = () => panel(false);
el("infoTab").onclick = () => panel(true);
el("reset").onclick = () => {
  defaults();
  view.warnings(false);
  view.clearComparison();
  view.fit();
  change();
};
for (const input of [...stages, ...methods, el("white"), el("tone"), el("bits"), el("align"), el("mask"), el("background"),
                     el("cameraProfile"), el("look"), el("icc"), el("profile"), el("lens"), el("hueSat"), el("profileGain"), el("highlights"), el("sampleIndex"), el("bestQuality"), el("orientation")]) {
  input.onchange = () => {
    if (input.id === "orientation" || input.id === "bestQuality" || input.id === "align") {
      view.clearComparison();
      view.fit();
    }
    if (input.id === "white") el("tint").value = 0;
    if (input.id === "cameraProfile" ||
        (input.id === "tone" && (+input.value === 2) !== (edits[cursor]?.tone === 2))) {
      defaultLook();
    }
    change();
  };
}
for (const name of sliders) {
  const input = el(name);
  let sliding = false;
  // A range commits its first click before the browser can recognize a
  // double click. Keep the small settings list, including any redo branch.
  input.onmousedown = event => {
    if (event.detail === 1) clickStart = {input, edits: edits.slice(), cursor};
  };
  input.oninput = () => {
    sliding = true;
    if (name === "temperature") el("white").value = "manual";
    change(true);
  };
  // Returning to the original value can end a drag without a change event.
  input.onchange = input.onlostpointercapture = input.onblur = () => {
    if (!sliding) return;
    sliding = false;
    change();
  };
  input.ondblclick = () => {
    if (clickStart?.input === input) {
      edits = clickStart.edits;
      cursor = clickStart.cursor;
      clickStart = undefined;
      historyButtons();
    }
    input.value = input.defaultValue;
    if (name === "temperature") el("white").value = "shot";
    change();
  };
}
for (const kind of ["png", "raw", "attachment", "verify"]) {
  el(kind).onclick = () => {
    exporting = true;
    lock();
    status(kind === "verify" ? "正在校验原片…" : kind === "attachment" ? "正在提取附件…" :
      "正在导出 " + kind.toUpperCase() + "…");
    worker.postMessage({kind, index: +el("packet").value});
  };
}
window.onkeydown = event => {
  if (event.altKey || el("licenses").open) return;
  const key = event.key.toLowerCase();
  if (event.ctrlKey || event.metaKey) {
    if (meta && (key === "z" || key === "y")) {
      event.preventDefault();
      if (!event.repeat) el(key === "y" || event.shiftKey ? "redo" : "undo").click();
    }
    return;
  }
  if (event.repeat) return;
  if (key === "o") el("open").click();
  if (key === "?") el("about").click();
  if (!meta || exporting || event.target.tagName === "SELECT") return;
  if (/^[1-4]$/.test(key)) stages[key === "1" && stages[0].parentElement.hidden ? 1 : +key - 1].click();
  if (key === "r") el("reset").click();
  if (key === "z") el("zoom").click();
  if (key === "c") el("compare").click();
  if (key === "j" && !el("lights").disabled) view.warnings();
  if (key === "w") el("picker").click();
  if (key === "escape" && !el("pickGuide").hidden) return picking(false);
  if (key === "escape") view.clearComparison();
};
closePhoto();
