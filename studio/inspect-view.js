// SPDX-License-Identifier: Apache-2.0
// Display-only code. The worker owns the sensor data and all exportable pixels.
function inspectionCanvas(probe) {
  const el = id => document.getElementById("raw-" + id);
  const say = (zh, en) => document.documentElement.lang === "en" ? en : zh;
  const timeText = ms => ms < 1000 ? Math.round(ms) + " ms" : (ms / 1000).toFixed(2) + " s";

  function showHistogram(counts, shadows, lights, pixels) {
    const canvas = el("histogram");
    const {width, height} = canvas;
    const ctx = canvas.getContext("2d");
    ctx.clearRect(0, 0, width, height);
    // A square-root axis keeps midtones visible with large spikes at the ends.
    const peak = Math.max(1, ...counts);
    const hill = (level, color) => {
      ctx.beginPath();
      ctx.moveTo(0, height);
      for (let x = 0; x < 256; x++) {
        ctx.lineTo(x * width / 255, height - Math.sqrt(level(x) / peak) * (height - 2));
      }
      ctx.lineTo(width, height);
      ctx.fillStyle = color;
      ctx.fill();
    };
    ctx.globalCompositeOperation = "lighter";
    for (const [c, color] of ["#74332f", "#2a6439", "#2f4a86"].entries()) {
      hill(x => counts[c * 256 + x], color);
    }
    ctx.globalCompositeOperation = "source-over";
    hill(x => Math.min(counts[x], counts[256 + x], counts[512 + x]), "#8d8d8d");
    const ratio = n => n > 0 && n / pixels < .001 ? "<0.1%" : (100 * n / pixels).toFixed(1) + "%";
    el("shadows").textContent = say("纯黑 ", "Black ") + ratio(shadows);
    el("lights").textContent = say("纯白 ", "White ") + ratio(lights);
  }

  let currentRequest, frozen, histogram;
  function paint(canvas, data) {
    const {width, height} = data;
    const pixels = new Uint8Array(data.buffer);
    const alpha = data.alpha && new Uint8Array(data.alpha);
    if (width !== canvas.width || height !== canvas.height) {
      canvas.width = width;
      canvas.height = height;
    }
    const ctx = canvas.getContext("2d");
    const counts = new Uint32Array(3 * 256);
    let shadows = 0, lights = 0;
    // Avoid a second full-size RGBA allocation on large sensor images.
    const frame = ctx.createImageData(width, Math.min(128, height));
    const rgba = frame.data;
    for (let top = 0; top < height; top += frame.height) {
      const rows = Math.min(frame.height, height - top);
      for (let src = top * width * 3, dst = 0; dst < rows * width * 4; src += 3, dst += 4) {
        const r = pixels[src], g = pixels[src + 1], b = pixels[src + 2];
        // Checkerboard is display-only. Keep unassociated RGB in the histogram
        // and export the worker's original 8/16-bit alpha plane in the PNG.
        if (alpha) {
          const i = top * width + (dst >> 2), x = i % width, y = (i / width) | 0;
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
      ctx.putImageData(frame, 0, top, 0, 0, width, rows);
    }
    if (canvas === photo) {
      histogram = showHistogram.bind(null, counts, shadows, lights, width * height);
      histogram();
    }
  }

  const viewport = el("viewport"), surface = el("surface"), photo = el("photo");
  const reference = el("reference"), divider = el("divider");
  const handle = el("handle"), spot = el("spot"), loupe = el("loupe");
  const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));
  let fit = true, scale = 1, x = 0, y = 0, split = 0.5, caption, pinned;
  const pointers = new Map();
  let pinch, currentGeometry, frozenGeometry, picked;
  // Like the editor, count one photo pixel per device pixel as 100%.
  const unit = () => 1 / (window.devicePixelRatio || 1);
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
    surface.classList.toggle("detail", scale > unit());
    el("scale").textContent = Math.round(scale / unit() * 100) + "%";
    mark("fit", fit);
    mark("full", !fit && scale === unit());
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
    el(id).classList.toggle("on", active);
    el(id).setAttribute("aria-pressed", String(active));
  }

  function warn(id, active) {
    surface.classList.toggle(id, active);
    mark(id, active);
  }

  function warnings(active = !surface.matches(".shadows, .lights")) {
    warn("shadows", active);
    warn("lights", active);
  }

  for (const id of ["shadows", "lights"]) {
    el(id).onclick = () => warn(id, !surface.classList.contains(id));
  }

  // On a narrow portrait, keep the changed setting instead of covering the sky.
  function label(id, letter, details, brief) {
    el(id).textContent = letter + "　" + details;
    el(id).dataset.short = letter + " " + brief;
  }

  function compare(on) {
    if (on) {
      frozen = currentRequest;
      frozenGeometry = {...currentGeometry, frozen: true};
      reference.width = photo.width;
      reference.height = photo.height;
      reference.getContext("2d").drawImage(photo, 0, 0);
      pinned = caption;
      label("aLabel", "A", pinned.filter(Boolean).join(" · "), say("参照", "Reference"));
      label("bLabel", "B", say("调整参数后对比", "Adjust to compare"), say("当前", "Current"));
    } else {
      frozen = frozenGeometry = pinned = null;
      reference.width = reference.height = 0;
    }
    reference.hidden = divider.hidden = el("histogramSide").hidden = !on;

    el("compare").setAttribute("aria-pressed", String(on));
    const action = on ? say("退出分屏", "End split") : say("分屏对比", "Split view");
    el("compare-label").textContent = action;
    el("compare").title = action;
    el("compare").setAttribute("aria-label", action);
    divide(0.5);
  }

  function reset() {
    compare(false);
    warnings(false);
    pointers.clear();
    pinch = null;
    surface.classList.remove("dragging");
    fit = true;
    surface.hidden = spot.hidden = loupe.hidden = true;
    picked = null;
    photo.width = photo.height = 0;
    el("size").textContent = "";
    el("scale").textContent = el("duration").textContent = "—";
    el("point").textContent = "";
    for (const id of ["fit", "full", "out", "in", "compare"]) el(id).disabled = true;
    const graph = el("histogram");
    graph.getContext("2d").clearRect(0, 0, graph.width, graph.height);
    for (const id of ["shadows", "lights"]) el(id).disabled = true;
    el("lights").textContent = say("纯白", "White");
    el("shadows").textContent = say("纯黑", "Black");
  }

  function show(data, settings) {
    const options = JSON.parse(settings);
    currentRequest = settings;
    if (photo.width !== data.width || photo.height !== data.height) {
      fit = true;
      picked = null;
      compare(false);
    }
    paint(photo, data);
    currentGeometry = {stage: options.stage, lens: options.lens, sample: options.sample};
    el("size").textContent = data.width + " × " + data.height;
    el("duration").textContent = say("显影 ", "Rendered in ") + timeText(data.time);
    caption = options.caption;
    if (pinned) {
      const diff = caption.findIndex((v, i) => v !== pinned[i]);
      label("aLabel", "A", pinned.filter(Boolean).join(" · "), pinned[diff] || say("参照", "Reference"));
      label("bLabel", "B", caption.filter(Boolean).join(" · "), caption[diff] || say("当前", "Current"));
    }
    el("lights").disabled = el("shadows").disabled = false;
    el("fit").disabled = el("full").disabled = false;
    surface.hidden = false;
    place();
    // Stay at one place, so the steps can be compared there.
    read(...picked ?? [photo.width >> 1, photo.height >> 1], currentGeometry);
  }

  const toggle = (...at) => zoom(fit ? unit() : 0, ...at);
  el("fit").onclick = () => zoom(0);
  el("full").onclick = () => zoom(unit());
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
    toggle(e.clientX - rect.left, e.clientY - rect.top);
  };
  function read(px, py, geometry) {
    picked = [px, py];
    spot.style.left = 100 * (px + .5) / photo.width + "%";
    spot.style.top = 100 * (py + .5) / photo.height + "%";
    spot.hidden = false;
    probe(px, py, geometry);
  }
  function pick(e) {
    const r = photo.getBoundingClientRect();
    if (!r.width || !r.height) return;
    const px = Math.floor((e.clientX - r.left) * photo.width / r.width);
    const py = Math.floor((e.clientY - r.top) * photo.height / r.height);
    if (px < 0 || px >= photo.width || py < 0 || py >= photo.height) return;
    // The magnifier moves out of the way.
    const box = viewport.getBoundingClientRect(), {width, height} = loupe.getBoundingClientRect();
    if (e.clientY > box.bottom - height - 40) {
      if (e.clientX < box.left + width + 40) loupe.classList.add("right");
      else if (e.clientX > box.right - width - 40) loupe.classList.remove("right");
    }
    const d = divider.getBoundingClientRect();
    const old = frozenGeometry && e.clientX < d.left + split * d.width;
    read(px, py, old ? frozenGeometry : currentGeometry);
  }
  function fingers() {
    const [a, b] = pointers.values(), box = viewport.getBoundingClientRect();
    return {cx: (a.clientX + b.clientX) / 2 - box.left, cy: (a.clientY + b.clientY) / 2 - box.top,
      span: Math.max(1, Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY))};
  }
  surface.onpointerdown = e => {
    if (e.button !== 0 || pointers.size >= 2) return;
    pointers.set(e.pointerId, e);
    surface.setPointerCapture(e.pointerId);
    if (pointers.size === 2) {
      const {cx, cy, span} = fingers();
      pinch = {px: (cx - x) / scale, py: (cy - y) / scale, ratio: scale / span};
    } else pick(e);
    surface.classList.toggle("dragging", canPan());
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
      if (!canPan()) return pick(e);
      x += e.clientX - last.clientX;
      y += e.clientY - last.clientY;
    }
    place();
  };
  surface.onpointerup = surface.onpointercancel = surface.onlostpointercapture = e => {
    if (e.type === "lostpointercapture" && e.target !== surface) return;
    if (!pointers.delete(e.pointerId)) return;
    pinch = null;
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
  const again = () => { if (picked) read(...picked, currentGeometry); };
  return {
    show, reset, warnings, again, toggle: () => toggle(), fit: () => zoom(0), clearComparison: () => compare(false),
    get frozen() { return frozen; }, restoreReference: data => paint(reference, data), histogram: () => histogram(),
  };
}
