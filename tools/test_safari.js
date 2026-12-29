// SPDX-License-Identifier: Apache-2.0
// Only the local test server inserts this script. Use the rendered controls,
// including the slider's actual pointer handlers, in the installed Safari.
(async () => {
  const mode = document.currentScript.dataset.test;
  const events = [];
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
  const sample = async () => {
    $('.sample[data-sample="1043"]').click();
    const c = await wait(() => opened("1043.dng"), "1043.dng", 240000);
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
  function drag() {
    const target = exposure();
    const box = target.getBoundingClientRect();
    const send = (type, offset) => target.dispatchEvent(new PointerEvent(type, {
      bubbles: true, cancelable: true, pointerId: 1, pointerType: "touch", isPrimary: true,
      buttons: type === "pointerup" ? 0 : 1, button: 0,
      clientX: box.left + box.width * (0.5 + offset), clientY: box.top + box.height / 2,
    }));
    send("pointerdown", 0);
    for (let i = 1; i <= 8; i++) send("pointermove", i * 0.01);
    send("pointerup", 0.08);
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
    const files = new DataTransfer();
    for (const name of names)
      files.items.add(new File([data], name, {type: "image/x-adobe-dng"}));
    $("#file").files = files.files;
    $("#file").dispatchEvent(new Event("change", {bubbles: true}));
    await wait(() => names.some(opened), "local input");
    await step("input", {method: "DataTransfer", source: "7280.dng", count: names.length});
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
  async function save(filename, action) {
    button("#saver", action);
    const file = await wait(() => files.shift(), filename, 300000);
    if (!file.size || !file.name.endsWith(filename.slice(filename.lastIndexOf(".")))) {
      throw Error("Unexpected download " + file.name + " " + file.size);
    }
    const result = {name: file.name, bytes: file.size, share: !!$("#notice button")};
    await post("file/" + filename, await file.arrayBuffer());
    return result;
  }
  try {
    await wait(() => $("html.started"), "startup");
    if (!document.documentElement.lang.startsWith("en")) $("#language").click();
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
    if (mode === "tablet") await pinchAndCrop();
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
    $("#export").click();
    button("#saver", "JPEG");
    button("#saver", "Standard");
    await step("export-dialog", view());
    await step("recipe", await save("recipe.json", "Save recipe"));
    await exportPhoto("jpeg", "image.jpg");
    $("#export").click();
    button("#saver", "DNG");
    button("#saver", "Lossless");
    button("#saver", "Include");
    await exportPhoto("dng", "image.dng");
    if (["tablet", "oldest", "latest", "canvas"].includes(mode)) await resumeSafari();
    if (mode === "canvas") await discardAndResume(after);
    if (mode === "tablet" || mode === "latest") {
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
    }
    await wait(() => navigator.serviceWorker.controller, "offline worker");
    await wait(() => caches.match("samples/1043.dng"), "cached sample");
    sessionStorage.setItem("reopen", "yes");
    await post("offline");
    location.reload();
  } catch (e) {
    await post("fail", JSON.stringify({
      error: String(e), stack: String(e.stack), state: document.documentElement.className,
      text: document.body.innerText.slice(0, 1700), notice: $("#notice")?.innerText
    }));
  }
})();
