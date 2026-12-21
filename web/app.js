// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.
const el = id => document.getElementById(id);
const photo = el("photo");
const filePicker = el("file");
const stageButtons = document.querySelectorAll('input[name="stage"]');
const pointHint = "指向照片可读出传感器原值";
const workerURL = URL.createObjectURL(new Blob([el("worker").textContent], {type: "text/javascript"}));
let worker, meta, stem, timer;
let revision = 0;
let rendering = false;

function status(text = "", error = false) {
  el("status").hidden = !text;
  el("status").textContent = text;
  el("status").classList.toggle("error", error);
}

function controls(locked) {
  el("controls").disabled = el("reset").disabled = !meta || locked;
  el("raw").disabled = !meta || locked;
  el("png").disabled = el("zoom").disabled = photo.hidden || locked;
}

function viewZoom(actual) {
  photo.classList.toggle("actual", actual);
  el("zoom").textContent = actual ? "适应窗口" : "100%";
}

function settings() {
  const stage = +document.querySelector('input[name="stage"]:checked').value;
  const exposure = +el("ev").value;
  el("evValue").textContent = (exposure > 0 ? "+" : "") + exposure.toFixed(1) + " EV";
  el("description").textContent = [
    "按黑白电平归一化，每个像素只显示一个感光点的亮度。",
    "从相邻感光点补齐红、绿、蓝三种颜色，保留相机原有色调。",
    "按拍摄时的白平衡校正偏色，仍在相机色彩空间中。",
    "转换到 sRGB，应用相机和配置文件的曝光补偿。",
  ][stage];
  return {stage, exposure, tone: +el("tone").value, orientation: +el("orientation").value};
}

function defaults() {
  stageButtons[3].checked = true;
  el("ev").value = el("tone").value = el("orientation").value = "0";
  settings();
  viewZoom(false);
}

function draw() {
  rendering = true;
  worker.postMessage({kind: "render", revision, options: settings()});
}

function change(delay = 0) {
  if (!meta) return;
  settings();
  revision++;
  clearTimeout(timer);
  el("png").disabled = el("raw").disabled = true;
  el("point").textContent = pointHint;
  status("正在显影…");
  // Once the in-flight frame finishes, render only the most recent edit.
  if (!rendering) timer = setTimeout(draw, delay);
}

function showFrame({width, height, pixels, time}) {
  if (width !== photo.width || height !== photo.height) {
    viewZoom(false);
    photo.width = width;
    photo.height = height;
  }
  const ctx = photo.getContext("2d", {alpha: false});
  const frame = ctx.createImageData(width, height);
  const rgba = frame.data;
  for (let src = 0, dst = 0; src < pixels.length; src += 3, dst += 4) {
    rgba[dst] = pixels[src];
    rgba[dst + 1] = pixels[src + 1];
    rgba[dst + 2] = pixels[src + 2];
    rgba[dst + 3] = 255;
  }
  ctx.putImageData(frame, 0, 0);
  el("size").textContent = width + " × " + height;
  el("duration").textContent = (time / 1000).toFixed(2) + " s";
  el("welcome").hidden = true;
  photo.hidden = false;
  controls(false);
  status();
}

function previewError(message) {
  photo.hidden = true;
  el("welcome").hidden = false;
  el("size").textContent = "";
  el("duration").textContent = "—";
  controls(false);
  if (message.includes("compression 7 in")) {
    message = "暂不支持 JPEG 压缩的 RAW 主图（compression 7）";
  }
  status(message, true);
}

function receive({data}) {
  const {kind, error} = data;
  if (kind === "probe") {
    if (error || data.revision !== revision || photo.hidden) return;
    const s = data.site;
    el("point").textContent = "传感器 (" + s.x + ", " + s.y + ")  ·  " +
      "RGB"[s.channel] + "  ·  原值 " + s.value;
    return;
  }
  if (kind === "render") {
    rendering = false;
    if (data.revision !== revision) return draw();
  }
  if (error) {
    if (kind === "png" || kind === "raw") {
      controls(false);
      status("导出失败 · " + error, true);
    } else {
      previewError(error);
    }
    return;
  }
  if (kind === "load") {
    meta = data.meta;
    el("model").textContent = meta.model || meta.make || "未知机型";
    el("sensor").textContent = meta.width + " × " + meta.height;
    el("cfa").textContent = meta.bayer;
    el("levels").textContent = [...new Set(meta.black)].join(", ") + " / " + meta.white;
    controls(false);
    change();
  } else if (kind === "render") {
    showFrame(data);
  } else {
    const link = document.createElement("a");
    const type = kind === "png" ? "image/png" : "application/octet-stream";
    link.href = URL.createObjectURL(new Blob([data.bytes], {type}));
    link.download = stem + "." + kind;
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 30000);
    controls(false);
    status();
  }
}

function openPhoto(file) {
  if (!file) return;
  clearTimeout(timer);
  if (worker) worker.terminate();
  meta = null;
  revision++;
  rendering = false;
  defaults();
  stem = file.name.replace(/\.dng$/i, "") || "photo";
  el("filename").textContent = file.name;
  el("point").textContent = pointHint;
  for (const id of ["model", "sensor", "cfa", "levels"]) el(id).textContent = "—";
  photo.width = photo.height = 0;
  previewError("");
  if (file.size > 256 * 1024 * 1024) return previewError("文件超过浏览器版的 256 MiB 上限");
  status("正在读取传感器数据…");
  worker = new Worker(workerURL);
  worker.onmessage = receive;
  worker.onerror = () => {
    meta = null;
    rendering = false;
    previewError("显影线程意外停止，请重新打开原片");
  };
  worker.postMessage({kind: "load", file});
}

el("open").onclick = el("choose").onclick = () => filePicker.click();
filePicker.onchange = () => {
  openPhoto(filePicker.files[0]);
  filePicker.value = "";
};
const example = el("example").textContent;
if (example) {
  el("sample").hidden = el("credit").hidden = false;
  el("sample").onclick = () => {
    const binary = atob(example);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < bytes.length; ++i) bytes[i] = binary.charCodeAt(i);
    openPhoto(new File([bytes], "PowerShot-S3-IS.dng"));
  };
}
window.ondragover = event => {
  event.preventDefault();
  document.body.classList.add("drag");
};
window.ondragleave = event => {
  if (!event.relatedTarget) document.body.classList.remove("drag");
};
window.ondrop = event => {
  event.preventDefault();
  document.body.classList.remove("drag");
  openPhoto(event.dataTransfer.files[0]);
};
el("about").onclick = () => el("licenses").showModal();
el("reset").onclick = () => { defaults(); change(); };
el("zoom").onclick = () => viewZoom(!photo.classList.contains("actual"));
for (const input of [...stageButtons, el("orientation"), el("tone")]) {
  input.onchange = () => change();
}
el("ev").oninput = () => change(110);
for (const kind of ["png", "raw"]) {
  el(kind).onclick = () => {
    controls(true);
    status("正在导出 " + kind.toUpperCase() + "…");
    worker.postMessage({kind});
  };
}
photo.onpointermove = photo.onpointerdown = event => {
  if (!meta || el("png").disabled) return;
  const r = photo.getBoundingClientRect();
  const x = Math.floor((event.clientX - r.left) * photo.width / r.width);
  const y = Math.floor((event.clientY - r.top) * photo.height / r.height);
  worker.postMessage({kind: "probe", revision, x, y});
};
defaults();
