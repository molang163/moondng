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
    return [0.25, 0.5, 0.75].map(x =>
      ctx.getImageData(c.width * x, c.height / 2, 3, 1).data.join(",")).join(" ");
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
    await step("home", view());
    await step("sample", await sample());
    if (mode === "smoke") {
      await post("done");
      return;
    }
    const before = pixels();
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
      const current = pixels();
      await post("canvas", JSON.stringify({step: stepName, before: after, current, events}));
      if (current !== after) {
        $("#fit").click();
        await sleep(2000);
        await step("refit-" + stepName, {restored: pixels() === after, events});
      }
    }
    $("#export").click();
    button("#saver", "JPEG");
    button("#saver", "Standard");
    await step("recipe", await save("recipe.json", "Save recipe"));
    await exportPhoto("jpeg", "image.jpg");
    $("#export").click();
    button("#saver", "DNG");
    button("#saver", "Lossless");
    button("#saver", "Include");
    await exportPhoto("dng", "image.dng");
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
