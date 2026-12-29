// SPDX-License-Identifier: Apache-2.0
// Only the local test server inserts this script. Use the rendered controls,
// including the slider's actual pointer handlers, in the installed Safari.
(async () => {
  const {test: mode, gpu} = document.currentScript.dataset;
  const exportAll = document.currentScript.hasAttribute("data-exports");
  const sameTab = document.currentScript.hasAttribute("data-same-tab");
  const events = [];
  // Safari sends the engine bytes to each worker, while other browsers
  // compile them first. Observe the first actual engine, not a second fetch.
  let engineBytes;
  if (mode === "upgrade") {
    if (navigator.vendor.startsWith("Apple")) {
      const send = Worker.prototype.postMessage;
      Worker.prototype.postMessage = function(message, ...args) {
        if (message?.kind === "start" && message.module instanceof ArrayBuffer) {
          Worker.prototype.postMessage = send;
          engineBytes = message.module;
        }
        return send.call(this, message, ...args);
      };
    } else {
      const compile = WebAssembly.compile;
      WebAssembly.compile = function(bytes, ...args) {
        if (bytes.byteLength > 1000000) {
          WebAssembly.compile = compile;
          engineBytes = bytes;
        }
        return compile.call(this, bytes, ...args);
      };
    }
  }
  for (const event of ["contextlost", "contextrestored", "visibilitychange"]) {
    document.addEventListener(event, e => events.push({
      at: Math.round(performance.now()), event, canvas: e.target.id, state: document.visibilityState
    }), true);
  }
  const $ = selector => document.querySelector(selector);
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
  const post = async (path, body) => {
    const response = await fetch("/" + path, {method: "POST", body});
    if (!response.ok) throw Error(path + " HTTP " + response.status);
  };
  const wait = async (check, label, timeout = 120000) => {
    const end = performance.now() + timeout;
    while (performance.now() < end) {
      const value = await check();
      if (value) return value;
      await sleep(150);
    }
    throw Error("Timed out waiting for " + label);
  };
  let previous = performance.now();
  const step = async (name, details = {}) => {
    const ms = Math.round(performance.now() - previous);
    await sleep(350);
    await post("step/" + name, JSON.stringify({ms, ...details}));
    previous = performance.now();
  };
  const view = () => ({
    width: innerWidth, height: innerHeight, dpr: devicePixelRatio, ua: navigator.userAgent
  });
  const opened = name => {
    const c = $("html.open:not(.waiting) #base");
    return c && c.clientWidth && c.clientHeight && !$("#export").disabled &&
      $("#name").textContent === name && c;
  };
  const sample = async (id = "1043") => {
    $('.sample[data-sample="' + id + '"]').click();
    const name = id + ".dng";
    const c = await wait(() => opened(name), name, 240000);
    return {name: $("#name").textContent, canvas: [c.width, c.height], size: [c.clientWidth, c.clientHeight]};
  };
  const button = (group, name) => {
    const b = [...document.querySelectorAll(group + " button")].find(
      b => b.textContent.trim() === name && b.offsetWidth && !b.disabled);
    if (!b) throw Error("Missing " + group + " button " + name);
    b.click();
  };
  const exposure = () => $('#adjust .track[aria-label="Exposure"]');
  const ev = () => Number(exposure().getAttribute("aria-valuenow"));
  function drag(amount = 0.08, hold = false) {
    const target = exposure();
    const box = target.getBoundingClientRect();
    const send = (type, offset) => target.dispatchEvent(new PointerEvent(type, {
      bubbles: true, cancelable: true, pointerId: 1, pointerType: hold ? "mouse" : "touch", isPrimary: true,
      buttons: type === "pointerup" ? 0 : 1, button: 0,
      clientX: box.left + box.width * (0.5 + offset), clientY: box.top + box.height / 2,
    }));
    send("pointerdown", 0);
    for (let i = 1; i <= 8; i++) send("pointermove", i * amount / 8);
    if (hold) return () => send("pointerup", amount);
    send("pointerup", amount);
  }
  function pixels() {
    const c = $("#base");
    if (!c.width || !c.height) return "";
    const ctx = c.getContext("2d");
    const points = [0.25, 0.5, 0.75].map(x =>
      ctx.getImageData(c.width * x, c.height / 2, 3, 1).data);
    return points.every(point => point[3]) ? points.map(point => point.join(",")).join(" ") : "";
  }
  // Take small samples from the opaque images. The histogram can be
  // transparent in the middle, so check for bars anywhere in its bitmap.
  function layers() {
    return ["#base", ".presets canvas", "#histogram", ".frame.on canvas"].map(selector => {
      const c = $(selector);
      if (!c?.width || !c.height) return false;
      const ctx = c.getContext("2d");
      return selector === "#histogram"
        ? ctx.getImageData(0, 0, c.width, c.height).data.some(n => n !== 0)
        : ctx.getImageData(c.width / 2, c.height / 2, 1, 1).data[3] !== 0;
    });
  }
  // Let a delayed redraw settle. Record missing layers on the server so a
  // blank Camera tile cannot prevent the DNG and offline checks from running.
  async function waitForSwatches() {
    const end = performance.now() + 2500;
    while (!layers().every(Boolean) && performance.now() < end) await sleep(150);
  }
  async function discardAndResume(expected) {
    await wait(() => layers().every(Boolean), "layers before simulated discard", 30000);
    for (const c of document.querySelectorAll("#base, .presets canvas, #histogram, .frame.on canvas")) {
      c.width = c.width;
    }
    if (layers().some(Boolean)) throw Error("Simulated discard did not clear all layers");
    window.dispatchEvent(new Event("pageshow"));
    await wait(() => layers().every(Boolean) && pixels() === expected, "pageshow redraw", 30000);
    await step("resume", {simulated: true, layers: layers()});
  }
  async function pinchAndCrop() {
    const c = $("#base"), zoom = $("#zoom"), fitted = zoom.textContent;
    const rect = c.getBoundingClientRect();
    const x = rect.left + rect.width / 2, y = rect.top + rect.height / 2;
    const start = Math.min(55, rect.width / 6);
    const targets = [-1, 1].map(k => document.elementFromPoint(x + k * start, y));
    function pinch(type, distance) {
      targets.forEach((target, i) => target.dispatchEvent(new PointerEvent(type, {
        bubbles: true, cancelable: true, pointerType: "touch", pointerId: i + 1,
        isPrimary: i === 0, buttons: type === "pointerup" ? 0 : 1,
        clientX: x + (2 * i - 1) * distance, clientY: y
      })));
    }
    pinch("pointerdown", start);
    for (let i = 1; i <= 8; i++) pinch("pointermove", start * (1 + i / 8));
    pinch("pointerup", start * 2);
    await wait(() => zoom.textContent !== fitted && c.clientWidth > rect.width * 1.5, "pinch");
    await step("pinch", {fitted, zoom: zoom.textContent, width: c.clientWidth});
    $("#fit").click();
    await wait(() => zoom.textContent === fitted, "fit");
    button("#tabs", "Crop");
    button("#crop", "1:1");
    button("#crop", "Done");
    await wait(() => c.width && c.width === c.height && c.clientWidth === c.clientHeight, "square crop");
    await step("crop", {size: [c.width, c.height]});
    $("#undo").click();
    await wait(() => c.width > c.height && Math.abs(c.clientWidth - rect.width) < 1, "crop undo");
    await step("crop-undo", {size: [c.width, c.height]});
  }
  async function selectLocal(names) {
    $("#home").click();
    const source = await fetch("7280.dng");
    if (!source.ok) throw Error("Missing CC0 local input");
    const data = await source.arrayBuffer();
    await pick(names.map(name => new File([data], name, {type: "image/x-adobe-dng"})));
    await step("input", {method: "DataTransfer", source: "7280.dng", count: names.length});
  }
  async function pick(files) {
    const transfer = new DataTransfer();
    for (const file of files) transfer.items.add(file);
    $("#file").files = transfer.files;
    $("#file").dispatchEvent(new Event("change", {bubbles: true}));
    return wait(() => files.map(file => opened(file.name)).find(Boolean), "local input");
  }
  async function burst() {
    await selectLocal(["frame-a.dng", "frame-b.dng"]);
    $("#merge-open").click();
    const picks = document.querySelectorAll("#merge-photos .pick");
    if (picks.length !== 2) throw Error("Expected two frames");
    for (const b of picks) if (b.getAttribute("aria-pressed") !== "true") b.click();
    $("#merge-start").click();
    const c = await wait(() => {
      const name = $("#name").textContent;
      return name.endsWith("-merged.dng") && opened(name);
    }, "merge");
    await step("burst", {name: $("#name").textContent, size: [c.width, c.height]});
  }
  async function resumeSafari() {
    const original = await wait(pixels, "photo before switching apps", 30000);
    const start = events.length;
    const notify = () => {
      if (document.hidden) navigator.sendBeacon("/hidden", "");
    };
    document.addEventListener("visibilitychange", notify);
    try {
      await post("device/background");
    } finally {
      document.removeEventListener("visibilitychange", notify);
    }
    // Safari can deliver queued events just after it resumes.
    const deadline = performance.now() + 15000;
    while (!events.slice(start).some(e => e.event === "visibilitychange" && e.state === "visible") &&
           performance.now() < deadline) await sleep(150);
    await wait(() => !document.hidden && pixels() === original, "photo after switching apps", 30000);
    await waitForSwatches();
    const changes = events.slice(start);
    await step("foreground", {events: changes, layers: layers(), ...view()});
  }
  async function nativeChecks() {
    for (const direction of ["landscape", "portrait"]) {
      await post("device/" + direction);
      await wait(() => (innerWidth > innerHeight) === (direction === "landscape") &&
        opened("1043.dng") && pixels(), direction, 30000);
      await step(direction, view());
    }
    await resumeSafari();
    // Numeric-only local filenames are replaced with the capture date.
    await selectLocal(["local-7280.dng"]);
    $("#export").click();
    button("#saver", "JPEG");
    button("#saver", "Standard");
    await step("recipe", await save("recipe.json", "Save recipe"));
    const info = await save("image.jpg", "Export");
    await step("jpeg", info);
    if (!info.share) throw Error("Share not offered for the exported JPEG");
    // Web Share requires a real user activation. XCTest taps the page's
    // Share button and checks the system sheet without picking a recipient.
    await post("device/share");
  }
  // Capture the exact File at the download handoff, before the OS opens a
  // save dialog. Do not change the app's encoder, filenames or share path.
  const urls = new Map();
  const files = [];
  const create = URL.createObjectURL.bind(URL);
  URL.createObjectURL = file => {
    const url = create(file);
    if (file instanceof File) urls.set(url, file);
    return url;
  };
  const click = HTMLAnchorElement.prototype.click;
  HTMLAnchorElement.prototype.click = function () {
    if (!this.download || !urls.has(this.href)) return click.call(this);
    files.push(urls.get(this.href));
    urls.delete(this.href);
  };
  async function download(filename, action) {
    button("#saver", action);
    const file = await wait(() => files.shift(), filename, 300000);
    if (!file.size || !file.name.endsWith(filename.slice(filename.lastIndexOf(".")))) {
      throw Error("Unexpected download " + file.name + " " + file.size);
    }
    await post("file/" + filename, await file.arrayBuffer());
    return file;
  }
  async function save(filename, action) {
    const file = await download(filename, action);
    return {name: file.name, bytes: file.size, share: !!$("#notice button")};
  }
  async function smallerBayer() {
    // 1043 has OpcodeList1. Use a Bayer sample eligible for lossy JPEG XL.
    $("#home").click();
    const source = await sample("2130");
    const before = await wait(pixels, "Bayer sample");
    drag();
    await wait(() => ev() > 0.5 && pixels() && pixels() !== before, "Bayer exposure");
    const adjusted = ev();
    await step("bayer", {...source, ev: adjusted});
    $("#export").click();
    button("#saver", "DNG");
    button("#saver", "Smaller");
    button("#saver", "Include");
    const file = await download("smaller.dng", "Export");
    await step("smaller", {name: file.name, bytes: file.size, notice: $("#notice").innerText});
    $("#home").click();
    const c = await pick([file]);
    await wait(pixels, "developed smaller DNG");
    await step("smaller-open", {name: $("#name").textContent, ev: ev(), size: [c.width, c.height]});
    if (ev() !== adjusted) throw Error("Smaller DNG did not restore the edit");
  }
  // Keep the original failure. The next two screenshots answer whether
  // another edit, or only a navigation, can restore Safari's visible page.
  async function inspectTablet(failure) {
    await step("tablet-stuck", failure);
    await post("device/diagnose");
    const before = ev();
    const result = {before};
    try {
      drag(0.035);
      await sleep(2200);
      result.ev = ev();
    } catch (e) { result.error = String(e); }
    await step("tablet-slider", result);
    try { result.photo = !!pixels(); } catch (e) { result.readError = String(e); }
    sessionStorage.tabletFailure = JSON.stringify({...failure, slider: result});
    location.reload();
  }
  async function inspectReload() {
    const failure = JSON.parse(sessionStorage.tabletFailure);
    await step("tablet-refreshed", view());
    try {
      const data = await sample();
      await step("tablet-reopened", {...data, ev: ev()});
      failure.reopened = !!pixels();
    } catch (e) { failure.reopenError = String(e); }
    await post("fail", JSON.stringify(failure));
  }
  async function lostGPU(adjusted, reference) {
    const snapshot = () => {
      const details = {ev: ev(), events: events.slice(), state: document.visibilityState};
      try {
        details.match = pixels() === reference;
        details.layers = layers();
      } catch (e) {
        details.readError = String(e);
      }
      return details;
    };
    // Capture the actual screen before reading the bitmap. A read can
    // force recompositing, and an unavailable canvas can throw during reset.
    await post("device/gpu");
    await sleep(1800);
    await step("gpu-untouched", {ev: ev(), events});
    const auto = snapshot();
    await step("gpu-readback", auto);
    if (auto.ev !== adjusted) throw Error("GPU restart changed exposure");
    // Exercise one real edit and undo, even if the canvas has already
    // recovered in memory. Check the composited display in both cases.
    drag(0.035);
    await sleep(1200);
    const moved = ev() !== adjusted;
    await step("gpu-slider", {...snapshot(), moved});
    if (moved) {
      $("#undo").click();
      await sleep(1200);
      await step("gpu-undo", snapshot());
    }
    const start = events.length;
    const notify = () => { if (document.hidden) navigator.sendBeacon("/hidden", ""); };
    document.addEventListener("visibilitychange", notify);
    try {
      await post("device/background");
    } finally {
      document.removeEventListener("visibilitychange", notify);
    }
    await wait(() => !document.hidden && events.slice(start).some(
      e => e.event === "visibilitychange" && e.state === "visible"
    ), "Safari back in foreground", 30000);
    await sleep(2000);
    const final = snapshot();
    await step("gpu-foreground", final);
    if (ev() !== adjusted) throw Error("Exposure lost across backgrounding");
    $("#export").click();
    button("#saver", "JPEG");
    button("#saver", "Standard");
    await step("gpu-export", await save("restored.jpg", "Export"));
    const transitions = events.slice(start).filter(e => e.event === "visibilitychange").map(e => e.state);
    if (!transitions.includes("hidden") || !transitions.includes("visible"))
      throw Error("Missing background and foreground switch");
    if (!moved) throw Error("Slider did not respond after GPU restart");
    if (!final.match && !snapshot().match) throw Error("Photo failed to recover");
  }
  // The script URL and even a fresh fetch may not identify the copy
  // Safari executed. Read the live global function without altering app.js.
  async function scripts(version, phase) {
    const url = document.querySelector('script[src*="app.js"]').src;
    const report = {
      phase, version, url, controller: navigator.serviceWorker.controller?.scriptURL,
      executedSource: typeof inspectionCanvas === "function"
        ? Function.prototype.toString.call(inspectionCanvas) : "",
      caches: []
    };
    async function digest(bytes) {
      const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
      return Array.from(hash, b => b.toString(16).padStart(2, "0")).join("");
    }
    if (engineBytes) report.engine = await digest(engineBytes);
    for (const name of await caches.keys()) {
      const cache = await caches.open(name);
      const hashes = {};
      const doc = await cache.match("index.html");
      const footer = doc && new DOMParser().parseFromString(await doc.text(), "text/html")
        .querySelector("footer")?.textContent.trim();
      for (const request of await cache.keys()) {
        const file = request.url.split("/").pop();
        if (/^(app\.js|(?:engine|mobile)\.wasm|worker\.js)(\?|$)/.test(file))
          hashes[file] = await digest(await (await cache.match(request)).arrayBuffer());
      }
      report.caches.push({name, footer, hashes});
    }
    // Keep the exact query. Bare and versioned requests can deliberately
    // receive different builds from the same active service worker.
    if (phase !== "old") {
      try { report.fetched = await digest(await (await fetch(url, {cache: "no-store"})).arrayBuffer()); }
      catch (e) { report.error = String(e); }
    }
    await post("scripts", JSON.stringify(report));
  }
  async function checkMenu(version, phase) {
    const buttons = [...document.querySelectorAll("#saver button")]
      .filter(b => b.offsetWidth).map(b => b.textContent.trim());
    const correct = version === "0.5.2"
      ? ["old", "first"].includes(phase) && buttons.includes("RAW data") && !buttons.includes("DNG")
      : version === "0.6.0" && phase !== "old" &&
        ["DNG", "Standard", "HDR"].every(label => buttons.includes(label)) && !buttons.includes("RAW data");
    await step(phase + "-menu", {version, buttons, correct});
    await scripts(version, phase);
    if (!correct) throw Error("Export controls do not match " + version + ": " + buttons.join(", "));
  }
  async function exportFormats(after, recipe) {
    async function exportPhoto(stepName, file) {
      const info = await save(file, "Export");
      await step(stepName, {...info, events});
      // Read after taking the screenshot so that readback cannot mask
      // a lost or detached canvas in the composited page.
      if (pixels() !== after) {
        await wait(() => pixels() === after, "automatic redraw after " + stepName, 30000);
        await step("restored-" + stepName, {events});
      }
      await waitForSwatches();
      const current = pixels();
      await post("canvas", JSON.stringify({step: stepName, before: after, current, layers: layers(), events}));
    }
    await step("recipe", await save(recipe, "Save recipe"));
    await exportPhoto("jpeg", "image.jpg");
    $("#export").click();
    button("#saver", "DNG");
    button("#saver", "Lossless");
    button("#saver", "Include");
    await exportPhoto("dng", "image.dng");
    if (["tablet", "oldest", "latest", "canvas"].includes(mode)) await resumeSafari();
    if (mode === "canvas") await discardAndResume(after);
    if (["tablet", "latest", "standard", "upgrade"].includes(mode)) {
      $("#export").click();
      button("#saver", "JPEG");
      button("#saver", "HDR");
      // HDR uses the same edits and sampling as the standard JPEG.
      // Only a standard JPEG, PNG or PPM can save new recipe settings.
      if ([...document.querySelectorAll("#saver button")].some(
          b => b.textContent.trim() === "Save recipe" && b.offsetWidth))
        throw Error("HDR should not offer a misleading JPEG recipe");
      await exportPhoto("hdr", "hdr.jpg");
      if (mode === "tablet") await burst();
      if (mode === "latest") await smallerBayer();
    }
  }
  async function immediatelyExportCamera() {
    const camera = $(".presets button:has(canvas)");
    camera.click();
    if (!camera.classList.contains("busy")) throw Error("Camera fit never started");
    // Confirm before yielding back to the worker's message handler.
    $("#export").click();
    button("#saver", "JPEG");
    button("#saver", "Standard");
    const quality = $('#saver [role=slider][aria-label="Quality"]');
    quality.dispatchEvent(new KeyboardEvent("keydown", {key: "ArrowLeft"}));
    const value = Number(quality.getAttribute("aria-valuenow"));
    if (value !== 91 || !camera.classList.contains("busy")) throw Error("Quality edit was not pending");
    const first = await save("camera.jpg", "Export");
    await step("camera-first", {...first, quality: value, pressed: camera.getAttribute("aria-pressed")});
    if (camera.getAttribute("aria-pressed") !== "true") throw Error("Camera look not applied");
    $("#export").click();
    await save("camera.json", "Save recipe");
    await step("camera-again", await save("camera-again.jpg", "Export"));
  }
  async function clippedGray() {
    const data = await fetch("4169.dng");
    if (!data.ok) throw Error("Missing clipped gray sample");
    $("#home").click();
    const base = await pick([new File([await data.blob()], "4169.dng")]);
    $("#tabs button").click();
    $('#section-white [title="Pick gray"]').click();
    const box = base.getBoundingClientRect();
    const clientX = box.left + box.width * 932 / 4056;
    const clientY = box.top + box.height * 2284 / 3040;
    for (const type of ["pointerdown", "pointerup"]) {
      base.dispatchEvent(new PointerEvent(type, {
        bubbles: true, cancelable: true, pointerId: 1, pointerType: "touch", isPrimary: true,
        button: 0, buttons: type === "pointerup" ? 0 : 1, clientX, clientY
      }));
    }
    const notice = await wait(() => $("#notice").textContent.includes("This spot cannot be gray")
      && $("#notice").textContent, "clipped gray warning", 30000);
    await step("clipped-gray", {notice, name: $("#name").textContent, clientX, clientY});
    if (!$("#undo").disabled) throw Error("Clipped gray changed the photo");
  }
  async function heldExport() {
    const release = drag(0.2, true);
    const held = ev();
    if (Math.abs(held - 2) > 0.06) throw Error("Unexpected exposure while held: " + held);
    exposure().dispatchEvent(new KeyboardEvent("keydown", {bubbles: true, key: "e", metaKey: true}));
    const image = await save("held.jpg", "Export");
    release();
    if ($("#undo").disabled || ev() !== held) throw Error("Lost slider edit after export");
    $("#export").click();
    await save("held.json", "Save recipe");
    button("#saver", "Cancel");
    $("#undo").click();
    await wait(() => ev() === 0, "undo the held slider");
    await step("held-export", {...image, held, undo: ev()});
  }
  async function cancelAuto() {
    // Delay just one reply so the overview finishes while export is waiting.
    let resume;
    const send = Worker.prototype.postMessage;
    Worker.prototype.postMessage = function(...args) {
      if (args[0].kind !== "suggest") return send.apply(this, args);
      Worker.prototype.postMessage = send;
      resume = () => send.apply(this, args);
    };
    const ctx = $("#base").getContext("2d");
    ctx.clearRect(0, 0, 1, 1);
    $("#fit").click();
    $("#full").click();
    button("#section-light", "Auto");
    $("#export").click();
    button("#saver", "Export");
    await wait(() => resume && ctx.getImageData(0, 0, 1, 1).data[3], "overview while exporting");
    button("#saver", "Cancel");
    resume();
    const detail = $("#detail");
    await wait(() => !$("#saver").open && detail.offsetWidth && detail.offsetHeight &&
      detail.getContext("2d").getImageData(detail.width >> 1, detail.height >> 1, 1, 1).data[3],
      "automatic detail repaint after cancel");
    await step("cancel-auto", {size: [detail.width, detail.height], zoom: $("#zoom").textContent, ev: ev()});
    if (ev() !== 0 || files.length || !$("#undo").disabled) throw Error("Canceled Auto was applied");
    $("#fit").click();
  }
  async function switchWithoutEnter() {
    const source = await (await caches.match("samples/1043.dng")).blob();
    $("#home").click();
    const transfer = new DataTransfer();
    for (const name of ["first.dng", "second.dng"]) transfer.items.add(new File([source], name));
    $("#file").files = transfer.files;
    $("#file").dispatchEvent(new Event("change", {bubbles: true}));
    const frames = () => document.querySelectorAll("#strip .frame");
    const ready = i => frames().length === 2 && frames()[i].classList.contains("on") &&
      $("html.open:not(.waiting)") && !$("#export").disabled;
    await wait(() => ready(0), "the first of two local files");
    const field = $('#adjust input[aria-label="Exposure"]');
    field.focus();
    field.select();
    document.execCommand("insertText", false, "1.90");
    if (document.activeElement !== field || Number(field.value) !== 1.9 || ev() !== 0)
      throw Error("Number not pending: " + field.value + " / " + ev());
    frames()[1].click();
    await wait(() => ready(1), "the second photo");
    const second = ev();
    frames()[0].click();
    await wait(() => ready(0), "back to the first photo");
    await step("number-switch", {first: ev(), second});
    if (ev() !== 1.9 || second !== 0) throw Error("Exposure lost or applied to the wrong photo");
    $("#undo").click();
    await wait(() => ev() === 0, "undo the first photo's numeric edit");
  }
  async function nativeSwipes() {
    const track = exposure(), panel = $("#adjust");
    track.scrollIntoView({block: "center"});
    await sleep(500);
    const trace = [];
    for (const type of ["pointerdown", "pointermove", "pointerup", "pointercancel"]) {
      track.addEventListener(type, e => {
        if (e.isTrusted && e.pointerType === "touch")
          trace.push([type, Math.round(e.clientX), Math.round(e.clientY), ev()]);
      }, true);
    }
    async function swipe(dx, dy) {
      const label = dx ? "horizontal" : "vertical";
      const box = track.getBoundingClientRect();
      const start = panel.scrollTop, value = ev();
      trace.length = 0;
      await post("device/swipe", JSON.stringify({
        fraction: 0.5 + value / 10,
        x: box.left + box.width * (0.5 + value / 10), y: box.top + box.height / 2,
        dx, dy
      }));
      await sleep(650);
      await step(label, {trace, value, result: ev(), start, end: panel.scrollTop,
        range: panel.scrollHeight - panel.clientHeight});
      if (trace[0]?.[0] !== "pointerdown") throw Error(label + " missed the slider");
      if (dx) {
        if (new Set(trace.map(e => e[3])).size < 3 || ev() < 1 || Math.abs(panel.scrollTop - start) > 2)
          throw Error("Horizontal touch did not continuously change exposure");
      } else if (value !== ev() || Math.abs(panel.scrollTop - start) < 25) {
        throw Error("Vertical touch changed exposure or did not scroll");
      }
    }
    await swipe(exposure().getBoundingClientRect().width * 0.21, 0);
    await swipe(0, panel.scrollHeight - panel.clientHeight - panel.scrollTop > 50 ? -98 : 98);
  }
  async function upgrade() {
    const phase = localStorage.phase;
    const version = $("footer").textContent.trim().split("v").pop().trim();
    const reg = await navigator.serviceWorker.ready;
    await wait(() => navigator.serviceWorker.controller, "controlling service worker");
    const state = () => ({
      version, controller: navigator.serviceWorker.controller?.scriptURL,
      waiting: reg.waiting?.scriptURL, phase, ...view()
    });
    if (!phase) {
      if (version !== "0.5.2") throw Error("Expected 0.5.2, got " + version);
      await wait(() => caches.match("engine.wasm"), "0.5.2 offline engine");
      await step("installed", state());
      await post("deploy");
      await reg.update();
      await wait(() => reg.waiting, "new worker waiting beside 0.5.2", 45000);
      await step("waiting", state());
      localStorage.phase = "refresh";
      location.reload();
      return;
    }
    if (phase === "refresh") {
      if (version !== "0.5.2" || !reg.waiting) throw Error("Mixed versions on refresh " + JSON.stringify(state()));
      await step("old-refreshed", state());
      await step("old-photo", await sample());
      $("#export").click();
      button("#saver", "JPEG");
      await checkMenu(version, "old");
      button("#saver", "Cancel");
      localStorage.phase = "closed";
      localStorage.closeRequested = Date.now();
      if (sameTab) return post("park");
      window.close();
      await sleep(6000);
      throw Error("The 0.5.2 tab did not close");
    }
    if (phase === "closed") {
      // A hot 0.5.2 document is acceptable only when its program, engine,
      // and menu are all 0.5.2. A normal reload must yield the full 0.6.0.
      await step("reopen", {...state(), sinceClose: Date.now() - localStorage.closeRequested});
      try {
        await step("first-photo", await sample());
        $("#export").click();
        button("#saver", "JPEG");
        await checkMenu(version, "first");
        button("#saver", "Cancel");
      } catch (error) {
        localStorage.firstMismatch = error.message;
        if (!error.message.startsWith("Export controls do not match"))
          await scripts(version, "open-error");
      }
      localStorage.phase = "reload";
      location.reload();
      return;
    }
    if (phase !== "reload" && phase !== "offline") throw Error("Unexpected reload in phase " + phase);
    const offline = phase === "offline";
    localStorage.phase = offline ? "recovering" : "developing";
    await step(offline ? "offline-home" : "home", state());
    try {
      await step(offline ? "offline-sample" : "sample", await sample());
    } catch (error) {
      await scripts(version, offline ? "offline-error" : "open-error");
      throw error;
    }
    const before = await wait(pixels, "developed photo");
    const original = ev();
    if (offline && original !== Number(localStorage.onlineEV))
      throw Error("Saved exposure was not restored offline: " + original);
    if (!offline) {
      drag();
      // WebKit can quantize pointer coordinates to whole CSS pixels.
      const dragged = ev();
      if (Math.abs(dragged - 0.8) > 0.101) throw Error("Unexpected exposure drag: " + dragged);
      for (let i = 0; i < 2 && ev() !== 0.8; i++)
        exposure().dispatchEvent(new KeyboardEvent("keydown", {key: ev() < 0.8 ? "ArrowRight" : "ArrowLeft"}));
      if (ev() !== 0.8) throw Error("Unexpected exposure after adjustment: " + ev());
      await wait(() => ev() === 0.8 && pixels() && pixels() !== before, "exposure");
    }
    await sleep(800);
    const adjusted = ev(), after = pixels();
    await step(offline ? "offline-edited" : "exposure", {ev: adjusted});
    $("#export").click();
    button("#saver", "JPEG");
    await checkMenu(version, offline ? "offline" : "reload");
    if (localStorage.firstMismatch)
      throw Error(localStorage.firstMismatch + " (correct after reload)");
    button("#saver", "Standard");
    await step(offline ? "offline-dialog" : "export-dialog", view());
    if (!offline) {
      await step("online-recipe", await save("online.json", "Save recipe"));
      await step("online-jpeg", await save("online.jpg", "Export"));
      await wait(() => caches.match("samples/1043.dng"), "cached sample");
      if (exportAll) await clippedGray();
      localStorage.onlineEV = adjusted;
      localStorage.phase = "offline";
      await post("offline");
      location.reload();
      return;
    }
    if (exportAll) {
      await exportFormats(after, "recipe.json");
      await immediatelyExportCamera();
      await switchWithoutEnter();
      if (sameTab) await heldExport();
      await cancelAuto();
      if (!sameTab) await nativeSwipes();
    } else {
      await step("offline-jpeg", await save("offline.jpg", "Export"));
    }
    if (gpu === "yes") {
      if (pixels() !== after) await wait(() => pixels() === after, "photo before GPU restart", 30000);
      await lostGPU(adjusted, after);
    }
    await post("done");
  }
  async function startup() {
    if (mode !== "upgrade") return wait(() => $("html.started"), "startup");
    try {
      return await wait(() => {
        const message = $("#notice")?.textContent || "";
        if (/import studio:|import object|WebAssembly.LinkError/i.test(message))
          throw Error("Engine startup: " + message);
        return $("html.started");
      }, "startup");
    } catch (error) {
      const phase = localStorage.phase;
      const tag = phase === "closed" ? "new-startup" :
        phase === "reload" ? "reload-startup" : "failed-startup";
      const version = $("footer").textContent.trim().split("v").pop().trim();
      await step(tag, {...view(), phase, version, error: String(error),
        notice: $("#notice")?.textContent, controller: navigator.serviceWorker.controller?.scriptURL});
      await scripts(version, tag);
      if (phase !== "closed") throw error;
      localStorage.firstMismatch = error.message;
      localStorage.phase = "reload";
      location.reload();
      return false;
    }
  }
  try {
    if (!await startup()) return;
    if (!document.documentElement.lang.startsWith("en")) $("#language").click();
    if (mode === "upgrade") return await upgrade();
    if (sessionStorage.tabletFailure) return await inspectReload();
    if (sessionStorage.getItem("reopen")) {
      await step("offline-home", view());
      await step("offline-sample", await sample());
      await post("done");
      return;
    }
    const dark = matchMedia("(prefers-color-scheme: dark)").matches;
    await step("home", {...view(), dark});
    if (mode === "tablet") {
      if (!dark) throw Error("Simulator did not switch to dark appearance");
      $("#language").click();
      await wait(() => $("#choose").textContent.includes("选择照片"), "Chinese");
      await step("chinese", {language: document.documentElement.lang});
      $("#language").click();
      await wait(() => $("#choose").textContent.includes("Choose photos"), "English");
    }
    await step("sample", await sample());
    if (mode === "smoke") {
      await post("done");
      return;
    }
    if (mode === "native") {
      await nativeChecks();
      return;
    }
    if (mode === "tablet") {
      await pinchAndCrop();
      await post("device/diagnose");
    }
    const before = await wait(pixels, "first developed photo");
    drag();
    await wait(() => ev() > 0.5 && ev() < 1.1 && pixels() && pixels() !== before, "exposure");
    const adjusted = ev();
    await step("exposure", {ev: adjusted});
    const after = pixels();
    const camera = await wait(() => $(".presets button:has(canvas)"), "camera button");
    camera.click();
    await wait(() => camera.getAttribute("aria-pressed") === "true" &&
      pixels() && pixels() !== after, "camera look");
    await step("camera", {ev: ev()});
    $("#undo").click();
    await wait(() => ev() === adjusted && pixels() === after, "undo");
    await step("undo", {ev: ev()});
    $("#export").click();
    button("#saver", "JPEG");
    button("#saver", "Standard");
    await step("export-dialog", view());
    await exportFormats(after, "recipe.json");
    await wait(() => navigator.serviceWorker.controller, "offline worker");
    await wait(() => caches.match("samples/1043.dng"), "cached sample");
    sessionStorage.setItem("reopen", "yes");
    await post("offline");
    location.reload();
  } catch (e) {
    const failure = {
      error: String(e), stack: String(e.stack), state: document.documentElement.className,
      text: document.body.innerText.slice(0, 1700), notice: $("#notice")?.innerText
    };
    if (mode === "tablet" && !sessionStorage.tabletFailure && exposure()) {
      try { return await inspectTablet(failure); }
      catch (error) { failure.diagnosis = String(error); }
    }
    await post("fail", JSON.stringify(failure));
  }
})();
