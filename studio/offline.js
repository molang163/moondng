// SPDX-License-Identifier: Apache-2.0
// build.py fills these from the exact assets in this build.
const root = self.registration.scope;
const prefix = "moondng-" + root + "-";
// A background update from 0.5.2 uses plain sw.js. It doesn't tell us
// which engine the first offline visit will need.
const engines = self.location.search === "?mobile" ? ["mobile.wasm"]
  : self.location.search === "?engine" ? ["engine.wasm"]
  : ["engine.wasm", "mobile.wasm"];
const version = prefix + "__VERSION__-" + engines.join("-");
const assets = __ASSETS__;
assets.push(...engines);

self.addEventListener("install", event => {
  // A 0.5.2 tab may still need its matching engine after loading app.js.
  // Even a forced reload can install our new worker while that tab is open.
  if (self.registration.active?.scriptURL !== root + "sw.js") self.skipWaiting();
  event.waitUntil(caches.open(version).then(cache =>
    // Ask the server whether each file is current. The page has just
    // loaded most of them, and an unchanged file is not sent again.
    cache.addAll(assets.map(path => new Request(root + path, {cache: "no-cache"})))));
});

self.addEventListener("activate", event => {
  event.waitUntil((async () => {
    const cache = await caches.open(version);
    for (const key of await caches.keys()) {
      if (!key.startsWith(prefix) || key === version) continue;
      // Pages up to 0.5.2 load their worker again after closing the photos.
      const worker = await (await caches.open(key)).match(root + "worker.js");
      if (worker) await cache.put(root + "worker.js", worker);
      await caches.delete(key);
    }
    await self.clients.claim();
  })());
});

self.addEventListener("fetch", event => {
  const {request} = event;
  if (request.method !== "GET" || !request.url.startsWith(root)) return;
  const path = request.url.slice(root.length).split("?")[0] || "index.html";
  if (!assets.includes(path) && path !== "worker.js") return;
  event.respondWith((async () => {
    const cache = await caches.open(version);
    return await cache.match(root + path) || fetch(request);
  })());
});
