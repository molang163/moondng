// SPDX-License-Identifier: Apache-2.0
// Display-only code. The worker owns the sensor data and all exportable pixels.
function showHistogram(counts, shadows, lights, pixels) {
  const canvas = el("histogram");
  const {width, height} = canvas;
  const ctx = canvas.getContext("2d");
  ctx.clearRect(0, 0, width, height);
  // A square-root axis keeps midtones visible with large spikes at the ends.
  const peak = Math.max(1, ...counts);
  ctx.globalCompositeOperation = "screen";
  for (const [c, color] of ["#ff5b61", "#4fc493", "#608dff"].entries()) {
    ctx.beginPath();
    ctx.moveTo(0, height);
    for (let x = 0; x < 256; x++) {
      const value = Math.sqrt(counts[c * 256 + x] / peak);
      ctx.lineTo(x * width / 255, height - value * (height - 2));
    }
    ctx.lineTo(width, height);
    ctx.fillStyle = color + "96";
    ctx.fill();
    ctx.strokeStyle = color;
    ctx.lineWidth = 1.7;
    ctx.stroke();
  }
  const ratio = n => n > 0 && n / pixels < .001 ? "<0.1%" : (100 * n / pixels).toFixed(1) + "%";
  el("shadows").textContent = "纯黑 " + ratio(shadows);
  el("lights").textContent = "纯白 " + ratio(lights);
}

function paint(canvas, {width, height, pixels, alpha}) {
  if (width !== canvas.width || height !== canvas.height) {
    canvas.width = width;
    canvas.height = height;
  }
  const ctx = canvas.getContext("2d", {alpha: false});
  const frame = ctx.createImageData(width, height);
  const rgba = frame.data;
  const counts = new Uint32Array(3 * 256);
  let shadows = 0, lights = 0;
  for (let src = 0, dst = 0; src < pixels.length; src += 3, dst += 4) {
    const r = pixels[src], g = pixels[src + 1], b = pixels[src + 2];
    // Checkerboard is display-only. Keep unassociated RGB in the histogram
    // and export the worker's original 8/16-bit alpha plane in the PNG.
    if (alpha) {
      const i = dst >> 2, x = i % width, y = (i / width) | 0;
      const bg = ((x >> 5) ^ (y >> 5)) & 1 ? 70 : 50;
      const a = alpha[i] / 255;
      rgba[dst] = bg + a * (r - bg);
      rgba[dst + 1] = bg + a * (g - bg);
      rgba[dst + 2] = bg + a * (b - bg);
    } else {
      rgba[dst] = r;
      rgba[dst + 1] = g;
      rgba[dst + 2] = b;
    }
    rgba[dst + 3] = 255;
    counts[r]++;
    counts[256 + g]++;
    counts[512 + b]++;
    if ((r | g | b) === 0) shadows++;
    if ((r & g & b) === 255) lights++;
  }
  ctx.putImageData(frame, 0, 0);
  showHistogram(counts, shadows, lights, width * height);
}

function createView(probe, sampleWhite) {
  const viewport = el("viewport"), surface = el("surface"), photo = el("photo");
  const reference = el("reference"), draft = el("draft"), divider = el("divider");
  const handle = el("handle");
  const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));
  let fit = true, scale = 1, x = 0, y = 0, split = 0.5, caption, pinned;
  const pointers = new Map();
  let pinch, grayTap, currentGeometry, frozenGeometry;
  const fitScale = () => Math.min(1, viewport.clientWidth / photo.width, viewport.clientHeight / photo.height);
  const canPan = () => photo.width * scale > viewport.clientWidth || photo.height * scale > viewport.clientHeight;

  function divide(fraction) {
    split = clamp(fraction, 0, 1);
    if (divider.hidden) return;
    const w = photo.width * scale, h = photo.height * scale;
    const left = Math.max(x, 0), top = Math.max(y, 0);
    const visible = Math.min(x + w, viewport.clientWidth) - left;
    const end = Math.min(y + h, viewport.clientHeight);
    divider.style.inset = top + "px " + (viewport.clientWidth - left - visible) +
      "px " + (viewport.clientHeight - end) + "px " + left + "px";
    handle.style.left = (100 * split) + "%";
    handle.setAttribute("aria-valuenow", Math.round(100 * split));
    reference.style.clipPath = "inset(0 " + (100 - 100 * (left + visible * split - x) / w) + "% 0 0)";
  }

  function place() {
    if (surface.hidden || !viewport.clientWidth || !viewport.clientHeight) return;
    const vw = viewport.clientWidth, vh = viewport.clientHeight;
    scale = fit ? fitScale() : Math.max(fitScale(), scale);
    const w = photo.width * scale, h = photo.height * scale;
    x = w <= vw ? (vw - w) / 2 : clamp(x, vw - w, 0);
    y = h <= vh ? (vh - h) / 2 : clamp(y, vh - h, 0);
    surface.style.width = w + "px";
    surface.style.height = h + "px";
    surface.style.transform = "translate(" + x + "px," + y + "px)";
    surface.classList.toggle("pan", canPan());
    surface.classList.toggle("detail", scale > 1);
    el("scale").textContent = Math.round(scale * 100) + "%";
    el("zoom").textContent = !fit && scale === 1 ? "适应窗口" : "100%";
    el("in").disabled = scale >= 8;
    el("out").disabled = scale <= fitScale();
    divide(split);
  }

  function zoom(level, cx = viewport.clientWidth / 2, cy = viewport.clientHeight / 2) {
    if (surface.hidden) return;
    fit = level <= fitScale();
    const next = clamp(level, fitScale(), 8);
    x = cx - (cx - x) * next / scale;
    y = cy - (cy - y) * next / scale;
    scale = next;
    place();
  }

  function mark(id, active) {
    surface.classList.toggle(id, active);
    el(id).setAttribute("aria-pressed", String(active));
  }

  function warnings(active = !surface.matches(".shadows, .lights")) {
    mark("shadows", active);
    mark("lights", active);
  }

  for (const id of ["shadows", "lights"]) {
    el(id).onclick = () => mark(id, !surface.classList.contains(id));
  }

  // On a narrow portrait, keep the changed setting instead of covering the sky.
  function label(id, letter, details, brief) {
    el(id).textContent = letter + "　" + details;
    el(id).dataset.short = letter + " " + brief;
  }

  function compare(on) {
    if (on) {
      frozenGeometry = currentGeometry;
      reference.width = photo.width;
      reference.height = photo.height;
      reference.getContext("2d", {alpha: false}).drawImage(photo, 0, 0);
      pinned = caption;
      label("aLabel", "A", pinned.full, "参照");
      label("bLabel", "B", "调整参数后对比", "当前");
    } else {
      frozenGeometry = pinned = null;
      reference.width = reference.height = 0;
    }
    reference.hidden = divider.hidden = el("histogramSide").hidden = !on;
    if (!el("pickGuide").hidden) picking(true);
    el("compare").setAttribute("aria-pressed", String(on));
    el("compare").querySelector("span").textContent = on ? "退出对比" : "对比";
    divide(0.5);
  }

  function reset() {
    compare(false);
    warnings(false);
    pointers.clear();
    pinch = grayTap = null;
    surface.classList.remove("dragging");
    fit = true;
    surface.hidden = draft.hidden = el("frameLabel").hidden = true;
    photo.width = photo.height = draft.width = draft.height = 0;
    el("size").textContent = "";
    el("scale").textContent = el("duration").textContent = "—";
    el("point").textContent = "指向照片查看原值";
    el("zoom").textContent = "100%";
    for (const id of ["zoom", "out", "in", "compare"]) el(id).disabled = true;
    const graph = el("histogram");
    graph.getContext("2d").clearRect(0, 0, graph.width, graph.height);
    for (const id of ["shadows", "lights"]) el(id).disabled = true;
    el("lights").textContent = "纯白";
    el("shadows").textContent = "纯黑";
  }

  function show(data, options) {
    const quick = data.kind === "draft";
    if (quick) {
      paint(draft, data);
      el("frameLabel").textContent = "快速预览 · " + timeText(data.time);
    } else {
      if (photo.width !== data.width || photo.height !== data.height) {
        fit = true;
        compare(false);
      }
      paint(photo, data);
      currentGeometry = {stage: options.stage, lens: options.lens, sample: options.sample};
      el("size").textContent = data.width + " × " + data.height;
      el("duration").textContent = "显影 " + timeText(data.time);
      const stage = [options.bayer ? "Bayer" : "传感器灰度",
        options.linearRaw ? (options.wide ? "相机通道" : "相机 RGB") : "去马赛克", "白平衡", ""][options.stage];
      const algorithm = options.stage && options.bayer ? ["双线性", "Malvar", "AHD"][options.algorithm] : "";
      const local = options.stage === 3 && options.hasProfileGain ? (options.profileGain ? "补偿开" : "补偿关") : "";
      const ev = options.exposure + " EV";
      const reading = options.multi ? "第 " + (options.sample + 1) + " 路" : "";
      const profile = options.useIcc ? (options.icc === 1 ? "拍摄时 ICC" : "当前 ICC") :
        options.stage >= 2 ? options.profileName : "";
      let look = "";
      if (options.stage === 3 && !options.useIcc && options.hasLook) {
        if (options.creative) look = options.look ? "风格开" : "风格关";
        else if (options.hueSat) look = options.look ? "保留高光色相" : "高光先裁切";
      }
      const full = (options.plain ? [options.layerName, options.align ? "已对齐" : "", timeText(data.time)] :
        [options.layerName, stage, reading, algorithm, profile, look, local, options.maskLabel, ev, timeText(data.time)]).filter(Boolean).join(" · ");
      caption = {full, maskLabel: options.maskLabel, stage: stage || "成片", reading, algorithm, profile, look, local, ev};
      if (pinned) {
        const diff = ["stage", "reading", "algorithm", "profile", "look", "local", "maskLabel", "ev"].find(k => pinned[k] !== caption[k]);
        label("aLabel", "A", pinned.full, pinned[diff] || "参照");
        label("bLabel", "B", full, caption[diff] || "当前");
      }
      el("lights").disabled = el("shadows").disabled = false;
      el("zoom").disabled = false;
      surface.hidden = false;
    }
    draft.hidden = !quick;
    el("frameLabel").hidden = !quick || !divider.hidden;
    if (quick && !divider.hidden) label("bLabel", "B", el("frameLabel").textContent, "预览");
    place();
  }

  el("zoom").onclick = () => zoom(!fit && scale === 1 ? 0 : 1);
  el("out").onclick = () => zoom(scale / 1.5);
  el("in").onclick = () => zoom(scale * 1.5);
  el("compare").onclick = () => compare(divider.hidden);
  viewport.onwheel = e => {
    if (surface.hidden || e.ctrlKey || e.metaKey) return;
    e.preventDefault();
    const rect = viewport.getBoundingClientRect();
    zoom(scale * (e.deltaY > 0 ? 0.8 : 1.25), e.clientX - rect.left, e.clientY - rect.top);
  };
  surface.ondblclick = e => {
    const rect = viewport.getBoundingClientRect();
    zoom(!fit && scale === 1 ? 0 : 1, e.clientX - rect.left, e.clientY - rect.top);
  };
  function pick(e, sample = false) {
    const r = photo.getBoundingClientRect();
    if (!r.width || !r.height) return;
    const px = Math.floor((e.clientX - r.left) * photo.width / r.width);
    const py = Math.floor((e.clientY - r.top) * photo.height / r.height);
    if (px < 0 || px >= photo.width || py < 0 || py >= photo.height) return;
    if (frozenGeometry) {
      const d = divider.getBoundingClientRect();
      if (e.clientX < d.left + split * d.width) {
        if (sample) {
          el("pickGuide").textContent = "请在右侧调整图上取灰";
          return;
        }
        return probe(px, py, frozenGeometry);
      }
    }
    if (sample) sampleWhite(px, py);
    else probe(px, py, currentGeometry);
  }
  function fingers() {
    const [a, b] = pointers.values(), box = viewport.getBoundingClientRect();
    return {cx: (a.clientX + b.clientX) / 2 - box.left, cy: (a.clientY + b.clientY) / 2 - box.top,
      span: Math.max(1, Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY))};
  }
  surface.onpointerdown = e => {
    if (e.button !== 0 || pointers.size >= 2) return;
    const picking = !el("pickGuide").hidden;
    if (picking && e.pointerType !== "touch") return pick(e, true);
    pointers.set(e.pointerId, e);
    surface.setPointerCapture(e.pointerId);
    // Wait for touch-up to distinguish a gray sample from the start of a pinch.
    grayTap = picking && pointers.size === 1 ? e : null;
    if (pointers.size === 2) {
      const {cx, cy, span} = fingers();
      pinch = {px: (cx - x) / scale, py: (cy - y) / scale, ratio: scale / span};
    } else if (!picking) pick(e);
    surface.classList.toggle("dragging", canPan() && !picking);
  };
  surface.onpointermove = e => {
    const last = pointers.get(e.pointerId);
    if (!last) {
      if (!pointers.size) pick(e);
      return;
    }
    pointers.set(e.pointerId, e);
    if (pinch) {
      const {cx, cy, span} = fingers();
      scale = clamp(pinch.ratio * span, fitScale(), 8);
      fit = scale === fitScale();
      x = cx - pinch.px * scale;
      y = cy - pinch.py * scale;
    } else {
      if (grayTap && Math.hypot(e.clientX - grayTap.clientX, e.clientY - grayTap.clientY) > 6) {
        grayTap = null;
      }
      if (grayTap || !canPan()) return;
      x += e.clientX - last.clientX;
      y += e.clientY - last.clientY;
    }
    place();
  };
  surface.onpointerup = surface.onpointercancel = surface.onlostpointercapture = e => {
    if (e.type === "lostpointercapture" && e.target !== surface) return;
    if (!pointers.delete(e.pointerId)) return;
    if (grayTap && e.type === "pointerup" && !el("pickGuide").hidden) pick(e, true);
    pinch = grayTap = null;
    if (!pointers.size) surface.classList.remove("dragging");
  };
  handle.onpointerdown = e => handle.setPointerCapture(e.pointerId);
  handle.onpointermove = e => {
    if (!handle.hasPointerCapture(e.pointerId)) return;
    const r = divider.getBoundingClientRect();
    divide((e.clientX - r.left) / r.width);
  };
  handle.onkeydown = e => {
    if (e.key === "ArrowLeft" || e.key === "ArrowRight") {
      e.preventDefault();
      divide(split + (e.key === "ArrowLeft" ? -0.03 : 0.03));
    }
  };
  new ResizeObserver(place).observe(viewport);
  return {show, reset, warnings, fit: () => zoom(0), clearComparison: () => compare(false)};
}
