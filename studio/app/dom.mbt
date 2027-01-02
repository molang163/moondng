// SPDX-License-Identifier: Apache-2.0

///|
// The few browser functions the interface needs. Everything else in this
// package is plain MoonBit.

///|
/// Any JavaScript object: an element, an event, a file or a buffer.
#external
priv type Js

///|
extern "js" fn by_id(id : String) -> Js =
  #|(id) => document.getElementById(id)

///|
extern "js" fn page() -> Js =
  #|() => document.documentElement

///|
extern "js" fn window() -> Js =
  #|() => window

///|
extern "js" fn create(tag : String, css : String) -> Js =
  #|(tag, css) => { const e = document.createElement(tag); if (css) e.className = css; return e }

///|
extern "js" fn create_svg(tag : String) -> Js =
  #|(tag) => document.createElementNS("http://www.w3.org/2000/svg", tag)

///|
extern "js" fn Js::add(self : Js, child : Js) -> Unit =
  #|(e, child) => { e.append(child) }

///|
extern "js" fn Js::clear(self : Js) -> Unit =
  #|(e) => { e.replaceChildren() }

///|
extern "js" fn Js::say(self : Js, text : String) -> Unit =
  #|(e, text) => { if (e.textContent !== text) e.textContent = text }

///|
/// Writing an attribute costs a look at the styles, even if nothing changes.
extern "js" fn Js::attr(self : Js, name : String, value : String) -> Unit =
  #|(e, name, value) => { if (e.getAttribute(name) !== value) e.setAttribute(name, value) }

///|
extern "js" fn Js::mark(self : Js, name : String, on : Bool) -> Unit =
  #|(e, name, on) => { e.classList.toggle(name, on) }

///|
extern "js" fn Js::show(self : Js, on : Bool) -> Unit =
  #|(e, on) => { e.toggleAttribute("hidden", !on) }

///|
extern "js" fn Js::style(self : Js, name : String, value : String) -> Unit =
  #|(e, name, value) => { e.style.setProperty(name, value) }

///|
extern "js" fn Js::on(self : Js, event : String, act : (Js) -> Unit) -> Unit =
  #|(e, event, act) => { e.addEventListener(event, act, { passive: false }) }

///|
extern "js" fn Js::get(self : Js, key : String) -> Js =
  #|(e, key) => e[key]

///|
extern "js" fn Js::at(self : Js, index : Int32) -> Js =
  #|(e, i) => e[i]

///|
extern "js" fn Js::num(self : Js, key : String) -> Double =
  #|(e, key) => { const v = Number(e[key]); return Number.isFinite(v) ? v : 0 }

///|
extern "js" fn Js::str(self : Js, key : String) -> String =
  #|(e, key) => { const v = e[key]; return v === null || v === undefined ? "" : String(v) }

///|
extern "js" fn Js::flag(self : Js, key : String) -> Bool =
  #|(e, key) => Boolean(e[key])

///|
extern "js" fn Js::set_str(self : Js, key : String, value : String) -> Unit =
  #|(e, key, value) => { if (e[key] !== value) e[key] = value }

///|
extern "js" fn Js::set_flag(self : Js, key : String, value : Bool) -> Unit =
  #|(e, key, value) => { e[key] = value }

///|
/// Call a method without arguments.
extern "js" fn Js::call(self : Js, name : String) -> Unit =
  #|(e, name) => { e[name]() }

///|
/// Open a dialog without choosing one of its controls. Safari would frame
/// the first one as if somebody had come there with a keyboard.
extern "js" fn Js::open_dialog(self : Js) -> Unit =
  #|(dialog) => { dialog.tabIndex = -1; dialog.showModal(); dialog.focus() }

///|
extern "js" fn Js::matches(self : Js, selector : String) -> Bool =
  #|(e, s) => Boolean(e?.closest?.(s))

///|
/// Left, top, width and height on the screen.
extern "js" fn Js::box_left(self : Js) -> Double =
  #|(e) => e.getBoundingClientRect().left

///|
extern "js" fn Js::box_top(self : Js) -> Double =
  #|(e) => e.getBoundingClientRect().top

///|
extern "js" fn Js::box_width(self : Js) -> Double =
  #|(e) => e.getBoundingClientRect().width

///|
extern "js" fn Js::box_height(self : Js) -> Double =
  #|(e) => e.getBoundingClientRect().height

///|
/// Bring an element of a scrolling row to its middle.
extern "js" fn Js::reveal(self : Js) -> Unit =
  #|(e) => { e.scrollIntoView({ block: "nearest", inline: "center", behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth" }) }

///|
/// Keep receiving a pointer that leaves the element.
extern "js" fn Js::capture(self : Js, event : Js) -> Unit =
  #|(e, event) => { try { e.setPointerCapture(event.pointerId) } catch {} }

///|
extern "js" fn Js::release_pointer(self : Js, id : Int32) -> Unit =
  #|(e, id) => { if (e.hasPointerCapture(id)) e.releasePointerCapture(id) }

///|
extern "js" fn after(ms : Double, act : () -> Unit) -> Int32 =
  #|(ms, act) => setTimeout(act, ms)

///|
extern "js" fn cancel(timer : Int32) -> Unit =
  #|(timer) => { clearTimeout(timer) }

///|
extern "js" fn now() -> Double =
  #|() => performance.now()

///|
extern "js" fn stored(key : String) -> String =
  #|(key) => { try { return localStorage.getItem(key) ?? "" } catch { return "" } }

///|
extern "js" fn try_store(key : String, value : String) -> Bool =
  #|(key, value) => { try { localStorage.setItem(key, value); return true } catch { return false } }

///|
fn store(key : String, value : String) -> Unit {
  ignore(try_store(key, value))
}

///|
/// The tab can be killed without an error event. Remember only the size,
/// never the name or contents of a file, and only for this tab.
extern "js" fn interrupted() -> Bool =
  #|() => { try { return !!sessionStorage.getItem("moondng-processing"); } catch { return false; } }

///|
extern "js" fn store_processing(size : String) -> Unit =
  #|(size) => {
  #|  try {
  #|    if (size) sessionStorage.setItem("moondng-processing", size);
  #|    else sessionStorage.removeItem("moondng-processing");
  #|  } catch {}
  #|}

///|
/// The words that never change are in index.html, which shows them before
/// this program has arrived.
extern "js" fn show_words(chinese : Bool) -> Unit =
  #|(chinese) => showWords(chinese)

///|
/// Carry on with what somebody chose while this program was on its way.
extern "js" fn take_over(open : (Js) -> Unit) -> Unit =
  #|(open) => {
  #|  const button = takeOver(), input = document.getElementById("file");
  #|  document.documentElement.classList.remove("held");
  #|  if (input.files.length) open([...input.files]);
  #|  else button?.click();
  #|  input.value = "";
  #|}

///|
extern "js" fn on_resize(element : Js, act : () -> Unit) -> Unit =
  #|(e, act) => { new ResizeObserver(() => act()).observe(e) }

///|
/// Tell when an element scrolls or folds into view, and out of it.
extern "js" fn on_sight(element : Js, act : (Bool) -> Unit) -> Unit =
  #|(e, act) => { new IntersectionObserver(all => act(all.at(-1).isIntersecting)).observe(e) }

///|
extern "js" fn pixel_ratio() -> Double =
  #|() => window.devicePixelRatio || 1

///|
/// Processors to use for rendering. Phones get fewer to save memory.
extern "js" fn processors() -> Int32 =
  #|() => { const n = navigator.hardwareConcurrency || 4; return matchMedia("(pointer: coarse)").matches ? Math.min(3, n) : Math.max(2, Math.min(8, n - 2)) }

///|
extern "js" fn touch_screen() -> Bool =
  #|() => matchMedia("(pointer: coarse)").matches

///|
/// Picture and slider gestures stop propagation on the target.
extern "js" fn on_touch_start(act : () -> Unit) -> Unit =
  #|act => addEventListener("pointerdown", e => {
  #|  if (e.pointerType === "touch") act()
  #|}, {capture: true, passive: true})

///|
extern "js" fn stop(event : Js) -> Unit =
  #|(event) => { event.preventDefault(); event.stopPropagation() }

///|
extern "js" fn to_fixed(value : Double, digits : Int32) -> String =
  #|(value, digits) => value.toFixed(digits)

// Files

///|
/// Every file of a drop or a file dialog.
extern "js" fn files_of(event : Js) -> Js =
  #|(event) => Array.from(event.dataTransfer?.files ?? event.target?.files ?? [])

///|
/// A photograph packed into the page, or fetched next to it. A download
/// reports its share, and whether it is waiting for the connection.
extern "js" fn sample_file(
  id : String,
  name : String,
  progress : (Double, Bool) -> Unit,
  act : (Js) -> Unit,
  fail : () -> Unit,
) -> Js =
  #|(id, name, progress, act, fail) => {
  #|  const packed = document.getElementById("sample-" + id);
  #|  const url = packed ? "data:application/octet-stream;base64," + packed.textContent.trim() : "samples/" + name;
  #|  const controller = new AbortController(), {signal} = controller;
  #|  // Slow lines often stop without an error. After 15 quiet seconds, ask
  #|  // again for the bytes that are missing.
  #|  async function receive(file) {
  #|    const attempt = new AbortController(), stop = () => attempt.abort();
  #|    let timer;
  #|    const alive = () => { clearTimeout(timer); timer = setTimeout(stop, 15000); };
  #|    signal.addEventListener("abort", stop);
  #|    alive();
  #|    try {
  #|      const headers = file.got ? {Range: `bytes=${file.got}-`} : {};
  #|      // GitHub's servers give one file different ETags. A browser that checks
  #|      // its own partial copy would start over, so compare the size here.
  #|      const response = await fetch(url, {signal: attempt.signal, headers, cache: "no-store"});
  #|      const size = Number(response.headers.get("content-range")?.split("/")[1]);
  #|      if (response.status !== 206 || size !== file.total) {
  #|        // The whole file, or a part of another version after an update.
  #|        Object.assign(file, {parts: [], got: 0, total: 0});
  #|        if (response.status !== 200) return false;
  #|        if (!response.headers.get("content-encoding")) file.total = Number(response.headers.get("content-length"));
  #|      }
  #|      const reader = response.body.getReader();
  #|      for (let next; !(next = await reader.read()).done; alive()) {
  #|        file.parts.push(next.value);
  #|        file.got += next.value.length;
  #|        if (file.total) progress(Math.min(file.got / file.total, 1), false);
  #|      }
  #|      return file.got >= file.total;
  #|    } catch {
  #|      return false;
  #|    } finally {
  #|      clearTimeout(timer);
  #|      stop(); // Drop an answer that wasn't read.
  #|      signal.removeEventListener("abort", stop);
  #|    }
  #|  }
  #|  // A cloned service worker response keeps downloading after abort().
  #|  // Cache only the completed example, independent of app updates.
  #|  async function load() {
  #|    if (packed) return (await fetch(url, {signal})).blob();
  #|    let cache;
  #|    try {
  #|      cache = await caches.open("moondng-samples-" + new URL(".", document.baseURI).href);
  #|      const saved = await cache.match(url);
  #|      if (saved) return saved.blob();
  #|    } catch {} // Private browsing may disable storage.
  #|    if (signal.aborted) throw Error("cancelled");
  #|    // The part that arrived stays here, so selecting the card again continues.
  #|    let file = window.partialSample;
  #|    if (file?.url !== url) file = window.partialSample = {url, parts: [], got: 0, total: 0};
  #|    for (let best = file.got, misses = 0; !await receive(file);) {
  #|      misses = file.got > best ? 1 : misses + 1;
  #|      best = Math.max(best, file.got);
  #|      if (signal.aborted || misses > 5 || (!file.got && !navigator.onLine)) throw Error("incomplete");
  #|      progress(file.total ? file.got / file.total : 0, true);
  #|      await new Promise(resolve => setTimeout(resolve, 250 * 2 ** misses));
  #|      if (signal.aborted) throw Error("cancelled");
  #|    }
  #|    window.partialSample = null;
  #|    const blob = new Blob(file.parts);
  #|    cache?.put(url, new Response(blob)).catch(() => {});
  #|    return blob;
  #|  }
  #|  load().then(
  #|    blob => { if (!signal.aborted) act(new File([blob], name, { lastModified: 0 })); },
  #|    () => { if (!signal.aborted) fail(); });
  #|  return controller;
  #|}

///|
/// Mark the examples that are out of reach while there is no connection.
extern "js" fn watch_samples(cards : Js) -> Unit =
  #|(cards) => {
  #|  async function check() {
  #|    let cache;
  #|    try {
  #|      if (!navigator.onLine) cache = await caches.open("moondng-samples-" + new URL(".", document.baseURI).href);
  #|    } catch {}
  #|    for (const card of cards.children) {
  #|      const id = card.dataset.sample;
  #|      const here = document.getElementById("sample-" + id) || await cache?.match("samples/" + id + ".dng");
  #|      card.classList.toggle("away", !here && !navigator.onLine);
  #|    }
  #|  }
  #|  addEventListener("online", check);
  #|  addEventListener("offline", check);
  #|  check();
  #|}

///|
extern "js" fn download_file(
  parts : FixedArray[Js],
  name : String,
  kind : String,
) -> Js =
  #|(parts, name, kind) => {
  #|  const file = new File(parts, name, {type: kind});
  #|  const a = document.createElement("a");
  #|  a.href = URL.createObjectURL(file);
  #|  a.download = name;
  #|  a.click();
  #|  setTimeout(() => URL.revokeObjectURL(a.href), 5000);
  #|  return file;
  #|}

///|
extern "js" fn make_file(bytes : Js, name : String, kind : String) -> Js =
  #|(bytes, name, kind) => new File([bytes], name, {type: kind})

///|
fn save_parts(parts : FixedArray[Js], name : String, kind : String) -> Unit {
  ignore(download_file(parts, name, kind))
}

///|
extern "js" fn text_part(text : String) -> Js =
  #|text => text

///|
extern "js" fn read_text(file : Js, done : (String) -> Unit) -> Unit =
  #|(file, done) => {
  #|  file.arrayBuffer().then(buffer => {
  #|    const bytes = new Uint8Array(buffer);
  #|    const encoding = bytes[0] === 255 && bytes[1] === 254 ? "utf-16le" :
  #|                     bytes[0] === 254 && bytes[1] === 255 ? "utf-16be" : "utf-8";
  #|    return new TextDecoder(encoding).decode(bytes);
  #|  }).then(done, () => done(""));
  #|}

///|
extern "js" fn can_share(file : Js) -> Bool =
  #|file => typeof navigator.share === "function" && navigator.canShare?.({files: [file]}) === true

///|
extern "js" fn share_file(file : Js, failed : () -> Unit) -> Unit =
  #|(file, failed) => {
  #|  navigator.share({files: [file]}).catch(e => { if (e.name !== "AbortError") failed() });
  #|}

///|
extern "js" fn Js::set_png(self : Js, bytes : Js) -> Unit =
  #|(img, bytes) => {
  #|  if (img.src) URL.revokeObjectURL(img.src);
  #|  if (bytes) img.src = URL.createObjectURL(new Blob([bytes], {type: "image/png"}));
  #|  else img.removeAttribute("src");
  #|}

///|
extern "js" fn canvas(width : Int32, height : Int32) -> Js =
  #|(w, h) => { const c = document.createElement("canvas"); c.width = w; c.height = h; return c }

///|
extern "js" fn Js::resize(self : Js, width : Int32, height : Int32) -> Unit =
  #|(c, w, h) => { if (c.width !== w) c.width = w; if (c.height !== h) c.height = h }

///|
/// Show RGBA pixels with `width` columns at a position of the canvas.
extern "js" fn Js::put(
  self : Js,
  buffer : Js,
  x : Int32,
  y : Int32,
  width : Int32,
) -> Unit =
  #|(canvas, buffer, x, y, width) => {
  #|  canvas.getContext("2d").putImageData(new ImageData(new Uint8ClampedArray(buffer), width), x, y);
  #|  buffer.transfer?.(0);
  #|}

///|
/// Show RGBA pixels as the background of an element. Unlike a canvas this
/// adds no layer for the browser to blend whenever the photograph changes.
/// Retry once with the original RGBA if Safari lost the bitmap while encoding
/// the CSS image. Report that loss before releasing the temporary canvas.
extern "js" fn Js::backdrop(
  self : Js,
  buffer : Js,
  width : Int32,
  height : Int32,
) -> Bool =
  #|(e, buffer, w, h) => {
  #|  const c = document.createElement("canvas"); c.width = w; c.height = h;
  #|  const g = c.getContext("2d", { willReadFrequently: true });
  #|  const pixels = new ImageData(new Uint8ClampedArray(buffer), w);
  #|  g.putImageData(pixels, 0, 0);
  #|  let url = c.toDataURL();
  #|  const lost = g.getImageData(w >> 1, h >> 1, 1, 1).data[3] === 0;
  #|  if (lost) {
  #|    g.putImageData(pixels, 0, 0);
  #|    url = c.toDataURL();
  #|  }
  #|  e.style.backgroundImage = `url(${url})`;
  #|  return lost;
  #|}

///|
/// Turn a JPEG stream, or RGBA pixels if the size is given, into a picture
/// that can be painted.
extern "js" fn decode_picture(
  buffer : Js,
  width : Int32,
  height : Int32,
  act : (Js) -> Unit,
) -> Unit =
  #|(buffer, w, h, act) => {
  #|  if (!w) {
  #|    // WebKit can allocate a very large bitmap for a full-size JPEG.
  #|    // An image lets it pick a decode size for the canvas instead.
  #|    const url = URL.createObjectURL(new Blob([buffer], { type: "image/jpeg" }));
  #|    const image = new Image();
  #|    image.onload = () => { try { act(image); } finally { URL.revokeObjectURL(url); } };
  #|    image.onerror = () => URL.revokeObjectURL(url);
  #|    image.src = url;
  #|    return;
  #|  }
  #|  const source = new ImageData(new Uint8ClampedArray(buffer), w, h);
  #|  createImageBitmap(source).then(bitmap => {
  #|    try { act(bitmap); } finally { bitmap.close(); }
  #|  }, () => {});
  #|}

///|
/// Draw a TIFF-oriented picture directly into the destination canvas.
extern "js" fn Js::draw_turned(
  self : Js,
  source : Js,
  orientation : Int32,
  width : Int32,
  height : Int32,
  transform : FixedArray[Double],
) -> Unit =
  #|(c, s, o, width, height, transform) => {
  #|  const w = s.width, h = s.height, g = c.getContext("2d");
  #|  c.width = width; c.height = height;
  #|  g.imageSmoothingQuality = "high"; g.setTransform(...transform);
  #|  const m = [, , [-1, 0, 0, 1, w, 0], [-1, 0, 0, -1, w, h], [1, 0, 0, -1, 0, h], [0, 1, 1, 0, 0, 0], [0, 1, -1, 0, h, 0], [0, -1, -1, 0, h, w], [0, -1, 1, 0, 0, w]][o];
  #|  if (m) g.transform(...m);
  #|  g.drawImage(s, 0, 0);
  #|  g.setTransform(1, 0, 0, 1, 0, 0);
  #|}

///|
extern "js" fn Js::read_pixels(self : Js) -> FixedArray[Int32] =
  #|(c) => c.getContext("2d").getImageData(0, 0, c.width, c.height).data

///|
/// The rendered photograph is opaque, including black pixels. Safari
/// can return a transparent bitmap after a GPU restart without contextlost.
extern "js" fn Js::lost_picture(self : Js) -> Bool =
  #|c => c.getContext("2d").getImageData(c.width >> 1, c.height >> 1, 1, 1).data[3] === 0

///|
/// The histogram and mosaic may legitimately be transparent in the center.
extern "js" fn Js::empty_bitmap(self : Js) -> Bool =
  #|c => !new Uint32Array(c.getContext("2d").getImageData(0, 0, c.width, c.height).data.buffer).some(v => v !== 0)

///|
/// Small thumbnails can outlive the corresponding decoded photograph.
extern "js" fn Js::save_swatch(self : Js) -> () -> Unit =
  #|c => {
  #|  const g = c.getContext("2d"), pixels = g.getImageData(0, 0, c.width, c.height);
  #|  return () => g.putImageData(pixels, 0, 0);
  #|}

///|
extern "js" fn Js::wipe(self : Js) -> Unit =
  #|(c) => { c.getContext("2d").clearRect(0, 0, c.width, c.height) }

///|
extern "js" fn Js::paint(
  self : Js,
  source : Js,
  x : Double,
  y : Double,
  width : Double,
  height : Double,
  smooth : Bool,
) -> Unit =
  #|(c, source, x, y, w, h, smooth) => {
  #|  const g = c.getContext("2d");
  #|  g.imageSmoothingEnabled = smooth;
  #|  g.imageSmoothingQuality = "high";
  #|  g.drawImage(source, x, y, w, h);
  #|}

///|
/// Fill the canvas with a few pixels of another one, as sharp squares.
extern "js" fn Js::enlarge(
  self : Js,
  source : Js,
  x : Int32,
  y : Int32,
  columns : Int32,
  rows : Int32,
) -> Unit =
  #|(c, source, x, y, columns, rows) => {
  #|  const g = c.getContext("2d");
  #|  g.imageSmoothingEnabled = false;
  #|  g.drawImage(source, x, y, columns, rows, 0, 0, c.width, c.height);
  #|}

///|
/// Draw one or more closed or open lines given as an SVG path.
extern "js" fn Js::path(
  self : Js,
  path : String,
  fill : String,
  stroke : String,
  width : Double,
) -> Unit =
  #|(c, path, fill, stroke, width) => {
  #|  const g = c.getContext("2d"), p = new Path2D(path);
  #|  if (fill) { g.fillStyle = fill; g.fill(p, "evenodd") }
  #|  if (stroke) { g.strokeStyle = stroke; g.lineWidth = width; g.stroke(p) }
  #|}

///|
/// Pixels of a picture that fills a small box, as RGBA from 0 to 255.
extern "js" fn shrink(
  picture : Js,
  width : Int32,
  height : Int32,
) -> FixedArray[Int32] =
  #|(p, w, h) => {
  #|  const c = document.createElement("canvas"), g = (c.width = w, c.height = h, c.getContext("2d"));
  #|  const k = Math.max(w / p.naturalWidth, h / p.naturalHeight), W = p.naturalWidth * k, H = p.naturalHeight * k;
  #|  g.imageSmoothingQuality = "high";
  #|  g.drawImage(p, (w - W) / 2, (h - H) / 2, W, H);
  #|  return Array.from(g.getImageData(0, 0, w, h).data);
  #|}

///|
extern "js" fn bytes_of(values : FixedArray[Int32]) -> Js =
  #|(values) => Uint8ClampedArray.from(values).buffer

///|
extern "js" fn when_loaded(picture : Js, act : () -> Unit) -> Unit =
  #|(picture, act) => { picture.decode().then(act, () => {}) }

///|
extern "js" fn next_frame(act : () -> Unit) -> Unit =
  #|(act) => { requestAnimationFrame(() => act()) }

///|
/// The person asked for less movement on the screen.
extern "js" fn calm() -> Bool =
  #|() => matchMedia("(prefers-reduced-motion: reduce)").matches

///|
extern "js" fn Js::blend(self : Js, mode : String) -> Unit =
  #|(c, mode) => { c.getContext("2d").globalCompositeOperation = mode }

///|
extern "js" fn add_counts(sum : FixedArray[Double], buffer : Js) -> Unit =
  #|(sum, buffer) => { const v = new Int32Array(buffer); for (let i = 0; i < v.length; i++) sum[i] += v[i] }

// Workers

///|
/// Load the engine for the pool and the thumbnail worker. A download tells
/// its share and starts again after a lost connection.
extern "js" fn load_engine(
  mobile : Bool,
  progress : (Double) -> Unit,
  act : (Js) -> Unit,
  fail : (String) -> Unit,
) -> Unit =
  #|(mobile, progress, act, fail) => {
  #|  const name = mobile ? "mobile" : "engine";
  #|  const packed = document.getElementById(name + "-wasm");
  #|  async function download() {
  #|    // The head of the page has already asked for this file once.
  #|    const early = engineFiles[name];
  #|    delete engineFiles[name];
  #|    const response = await (early ?? fetch(engineNames[name], {cache: "reload"}));
  #|    if (!response.ok) throw Error(response.status);
  #|    const parts = [], reader = response.body.getReader();
  #|    let got = 0;
  #|    for (let part; !(part = await reader.read()).done;) {
  #|      parts.push(part.value);
  #|      got += part.value.length;
  #|      progress(got / engineSizes[name]);
  #|    }
  #|    // Some browsers accept and cache a file that stops halfway.
  #|    if (got !== engineSizes[name]) throw Error(got + " bytes");
  #|    return new Blob(parts).arrayBuffer();
  #|  }
  #|  async function bytes() {
  #|    if (packed && Uint8Array.fromBase64) return Uint8Array.fromBase64(packed.textContent).buffer;
  #|    if (packed) return (await fetch("data:application/wasm;base64," + packed.textContent.trim())).arrayBuffer();
  #|    for (;;) {
  #|      try { return await download() }
  #|      catch (e) { console.warn("Engine download", e) }
  #|      // The primary pointer may have changed since the last online visit.
  #|      // Both engines speak the same protocol. Never fetch the other one.
  #|      try {
  #|        const other = mobile ? "engine" : "mobile";
  #|        const saved = await globalThis.caches?.match(new URL(engineNames[other], location.href));
  #|        if (saved?.ok) {
  #|          const bytes = await saved.arrayBuffer();
  #|          if (bytes.byteLength === engineSizes[other]) return bytes;
  #|        }
  #|      } catch (e) { console.warn("Engine cache", e) }
  #|      await new Promise(again => setTimeout(again, 2000));
  #|    }
  #|  }
  #|  // WebKit can abort even after startup when several workers use the
  #|  // same compiled module. Give each worker its own bytes to compile.
  #|  bytes()
  #|    .then(b => navigator.vendor.startsWith("Apple") ? b : WebAssembly.compile(b))
  #|    .then(act, e => fail(String(e?.message ?? e)));
  #|}

///|
/// Keep the website for use without a network. This waits until the engine
/// runs, so that it does not compete with the first download.
extern "js" fn keep_offline(mobile : Bool) -> Unit =
  #|(mobile) => {
  #|  const worker = navigator.serviceWorker;
  #|  if (document.getElementById("engine-wasm") || !worker || !isSecureContext) return;
  #|  let known = worker.controller?.scriptURL;
  #|  worker.oncontrollerchange = () => {
  #|    const previous = known;
  #|    known = worker.controller?.scriptURL;
  #|    // First install and a switch of cached engines need no reload.
  #|    if (!previous || previous !== known) return;
  #|    // A file chooser can be open before the page has a photo to show.
  #|    const busy = document.querySelector("html:is(.open, .waiting, .held), dialog[open], .loading");
  #|    if (!navigator.userActivation?.hasBeenActive && !busy && document.hasFocus()) location.reload();
  #|  };
  #|  worker.register("./sw.js?" + (mobile ? "mobile" : "engine"))
  #|    .catch(e => console.warn("Offline cache", e));
  #|}

///|
/// Requests belong to their worker. A script error must complete all its
/// callbacks too, otherwise an open or export can wait forever.
extern "js" fn spawn() -> Js =
  #|() => {
  #|  const source = document.getElementById("worker-js").textContent;
  #|  const url = URL.createObjectURL(new Blob([source], { type: "text/javascript" }));
  #|  let worker;
  #|  try { worker = new Worker(url) }
  #|  catch (e) { return {failure: String(e.message || e), terminate() {}} }
  #|  finally { URL.revokeObjectURL(url) }
  #|  const pending = worker.pending = new Map();
  #|  worker.onmessage = async ({data}) => {
  #|    const request = pending.get(data.id);
  #|    if (!request) return;
  #|    if (data.kind === "read" && request.file) {
  #|      try {
  #|        const bytes = await request.file.slice(data.start, data.end).arrayBuffer();
  #|        worker.postMessage({kind: "bytes", bytes}, [bytes]);
  #|      } catch (e) { worker.postMessage({kind: "bytes", error: String(e.message || e)}) }
  #|      return;
  #|    }
  #|    if (data.kind !== "progress") pending.delete(data.id);
  #|    request.act(data);
  #|  };
  #|  worker.onerror = worker.onmessageerror = e => {
  #|    e.preventDefault();
  #|    worker.terminate();
  #|    worker.failure = e.message || "Worker stopped. Reload the page to try again.";
  #|    for (const {act} of pending.values()) act({error: worker.failure});
  #|    pending.clear();
  #|  };
  #|  return worker;
  #|}

///|
/// Send named numbers and texts as JSON fields next to an object.
extern "js" fn post(
  worker : Js,
  kind : String,
  id : Int32,
  fields : String,
  key : String,
  value : Js,
  linear : Js,
  give : Bool,
  act : (Js) -> Unit,
) -> Unit =
  #|(worker, kind, id, fields, key, value, linear, give, act) => {
  #|  if (worker.failure) return queueMicrotask(() => act({error: worker.failure}));
  #|  const m = { kind, id, ...JSON.parse(fields) };
  #|  if (key) m[key] = value;
  #|  if (linear) m.linear = linear;
  #|  // A WebKit blob worker on file: cannot read a cloned File. Let the
  #|  // page transfer only the requested range, keeping the same memory cap.
  #|  const file = location.protocol === "file:" && navigator.vendor.startsWith("Apple") && m.file;
  #|  if (file) m.file = {size: file.size, proxy: id};
  #|  try {
  #|    worker.postMessage(m, give ? [value, linear].filter(Boolean) : []);
  #|    worker.pending.set(id, {act, file, kind});
  #|  } catch (e) { queueMicrotask(() => act({error: String(e.message || e)})) }
  #|}

///|
extern "js" fn join_buffers(parts : FixedArray[Js]) -> Js =
  #|parts => {
  #|  const all = new Uint8Array(parts.reduce((n, p) => n + p.byteLength, 0));
  #|  let at = 0;
  #|  for (const p of parts) { all.set(new Uint8Array(p), at); at += p.byteLength; }
  #|  return all.buffer;
  #|}

///|
/// A gain map that is zero everywhere leaves the photograph as it is.
extern "js" fn any_gain(gain : Js) -> Bool =
  #|gain => new Uint8Array(gain).some(v => v > 0)

///|
/// A pending request on the source hand must finish before it can retire.
extern "js" fn Js::measuring(self : Js) -> Bool =
  #|worker => {
  #|  for (const {kind} of worker.pending.values()) {
  #|    if (kind === "neutral" || kind === "suggest" || kind === "cameraLook" || kind === "flat") return true;
  #|  }
  #|  return false;
  #|}

///|
extern "js" fn Js::end(self : Js) -> Unit =
  #|(worker) => { worker.terminate() }

///|
extern "js" fn nothing() -> Js =
  #|() => null

///|
/// Join complete rows in order, keeping all three Float32 channels intact.
extern "js" fn join_bands(bands : FixedArray[Js]) -> Js =
  #|bands => {
  #|  const height = bands.reduce((n, b) => n + b.height, 0);
  #|  const data = new Uint8Array(height * bands[0].width * 12);
  #|  let at = 0;
  #|  for (const b of bands) {
  #|    data.set(new Uint8Array(b.buffer), at);
  #|    at += b.buffer.byteLength;
  #|    b.buffer.transfer?.(0);
  #|  }
  #|  return {...bands[0], height, buffer: data.buffer};
  #|}
