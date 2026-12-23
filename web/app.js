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
  el("controls").disabled = el("reset").disabled = el("bits").disabled = !meta || exporting;
  el("raw").disabled = !meta || exporting || !!pending || !!running || (!ready && !!rendered);
  el("png").disabled = el("compare").disabled = !ready || exporting;
  el("picker").disabled = !ready || exporting || !rendered?.profile;
  if (!ready || exporting) picking(false);
  for (const button of stages) button.disabled = !meta || exporting || button.parentElement.hidden;
}

const isBayer = info => ["RGGB", "GRBG", "GBRG", "BGGR"].includes(info?.bayer);
function settings() {
  const cameraProfile = +el("cameraProfile").value;
  const selected = meta?.camera_profiles[cameraProfile];
  const stage = stages.findIndex(button => button.checked);
  const icc = +el("icc").value;
  const useIcc = stage === 3 && icc !== 0;
  const creative = !!(selected?.look_dims.length || selected?.tone_points || selected?.rgb_tables.length);
  const hasLook = creative || !!(selected?.hue_sat_maps && !selected.hdr);
  return {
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
    orientation: +el("orientation").value, bits: +el("bits").value, previewEdge: 900,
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
  el("lookRow").hidden = !o.hasLook;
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
  showProfile(o);
  text("evValue", signed(o.exposure, 2) + " EV");
  text("brightnessValue", signed(Math.round(o.brightness * 100)));
  text("saturationValue", Math.round(o.saturation * 100) + "%");
  text("temperatureValue", o.temperature ? o.temperature + " K" :
    rendered?.profile ? "约 " + Math.round(rendered.profile.temperature) + " K" : "拍摄时");
  text("tintValue", signed(o.tint));
  const interpolation = o.mosaic === "XTrans" ? "绿色引导色差" : "按感光点位置插值";
  text("methodHint", o.linearRaw ? "LinearRaw" : !o.stage ? "单色采样" :
    !o.bayer ? interpolation : ["邻域平均", "5 × 5 梯度修正", "自适应方向"][o.algorithm]);
  const camera = o.wide ? "前三个相机通道" : "相机 RGB";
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

function defaults() {
  stages[3].checked = methods[0].checked = true;
  for (const name of sliders) el(name).value = el(name).defaultValue;
  for (const name of ["tone", "orientation", "bits", "white", "profile"]) el(name).selectedIndex = 0;
  el("profileGain").checked = el("hueSat").checked = true;
  el("look").checked = false;
  el("icc").value = 0;
  el("cameraProfile").value = meta?.selected_profile ?? 0;
  el("bestQuality").checked = el("highlights").checked = false;
  el("sampleIndex").selectedIndex = 0;
  el("lens").checked = !!meta?.lens_optional;
  updateLabels(settings());
}

function metadata(info, time) {
  const dims = r => r.width + " × " + r.height;
  const area = r => dims(r) + "　(" + r.x + ", " + r.y + ")";
  const j = info.first_sof3;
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
    lossy ? " 每个像素写入 JPEG 解码后的" + codes + "，范围 0–255，尚未应用校正曲线。" :
    rgb ? " 每个像素按 R、G、B 顺序写入三个数值。" :
    info.samples_per_pixel > 1 ? " 每个像素按文件内的顺序交错写入全部 " + info.samples_per_pixel + " 路读数。" : "");
  text("version", info.version);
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
  const xlInfo = xl ? ["JPEG XL", info.jxl_bits + " 位码流",
    info.jxl_distance == null ? "" : info.jxl_distance === 0 ? "无损" : "有损 D " + Number(info.jxl_distance.toPrecision(4)),
    info.jxl_effort ? "编码档位 " + info.jxl_effort : "",
    info.jxl_decode_speed ? "解码速度 " + info.jxl_decode_speed : ""].filter(Boolean).join(" · ") : "";
  text("codec", info.compression === 8 ? "Deflate · 预测器 " + info.predictor :
    xl ? xlInfo : lossy ? "有损 JPEG · 8 位" : j ? "无损 JPEG SOF3 · 首块 " + j.precision + " 位 / " + j.components +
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
  if (o.orientation !== +el("orientation").value || o.bestQuality !== el("bestQuality").checked) {
    view.clearComparison();
    view.fit();
  }
  stages[o.stage].checked = methods[o.algorithm].checked = true;
  for (const id of ["brightness", "saturation", "tint", "tone", "orientation", "bits"]) {
    el(id).value = o[id];
  }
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
  if (quick && rendered && running?.kind !== "render") {
    if (["stage", "orientation", "algorithm", "lens", "highlights", "sample", "bestQuality", "cameraProfile", "icc"].every(k => options[k] === rendered.options[k])) {
      pending = {kind: "draft", revision, options};
      pump();
      return;
    }
  }
  pending = {kind: "render", revision, options};
  status("正在显影全图…");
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
      if (data.profile && !request.options.temperature) {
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
    const rgb = meta.compression === 34892 || meta.compression === 52546 ? " · 解码 RGB " : " · RGB ";
    const label = meta.compression === 52546 || meta.compression === 34892 ? " · 解码值 " : " · 原值 ";
    // Nine significant digits round-trip finite binary32, including tiny sensor values.
    const format = v => meta.sample_format !== 3 ? v : Object.is(v, -0) ? "-0" : Number(v.toPrecision(9));
    reading.textContent = s.rgb ? (s.rgb.length === 3 ? rgb : " · 通道 ") + s.rgb.map(format).join(" / ") :
      s.mono != null ? " · 单色" + label + format(s.mono) :
      " · " + ("RGBCMYW"[s.channel] || "边界") + (meta.samples_per_pixel > 1 ? " 第 " + (s.sample + 1) + " 路" : "") + label + format(s.value);
    reading.title = reading.textContent.trim();
    el("point").replaceChildren((s.rgb ? "主图 (" : "传感器 (") + s.x + ", " + s.y + ")", reading);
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
    meta = data.meta;
    metadata(meta, data.time);
    change();
  } else {
    exporting = false;
    lock();
    if (error) return status("导出失败 · " + error, true);
    const link = document.createElement("a");
    const type = kind === "png" ? "image/png" : "application/octet-stream";
    link.href = URL.createObjectURL(new Blob([data.bytes], {type}));
    link.download = stem + "." + kind;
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
  stem = file.name.replace(/\.dng$/i, "") || "photo";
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
    if (e.data.kind === "load") el("infoTab").disabled = false;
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
for (const input of [...stages, ...methods, el("white"), el("tone"), el("bits"),
                     el("cameraProfile"), el("look"), el("icc"), el("profile"), el("lens"), el("hueSat"), el("profileGain"), el("highlights"), el("sampleIndex"), el("bestQuality"), el("orientation")]) {
  input.onchange = () => {
    if (input.id === "orientation" || input.id === "bestQuality") {
      view.clearComparison();
      view.fit();
    }
    if (input.id === "white") el("tint").value = 0;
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
for (const kind of ["png", "raw"]) {
  el(kind).onclick = () => {
    exporting = true;
    lock();
    status("正在导出 " + kind.toUpperCase() + "…");
    worker.postMessage({kind});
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
