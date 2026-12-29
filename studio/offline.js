// SPDX-License-Identifier: Apache-2.0
// build.py fills these from the exact assets in this build.
const root = self.registration.scope;
const prefix = "moondng-" + root + "-";
// A background update from 0.5.2 uses plain sw.js. It doesn't tell us
// which engine the first offline visit will need.
const names = __ENGINES__;
const engines = self.location.search === "?mobile" ? [names.mobile]
  : self.location.search === "?engine" ? [names.engine]
  : [names.engine, names.mobile];
const version = prefix + "__VERSION__-" + engines.join("-");
const assets = __ASSETS__;
assets.push(...engines);

// An open or browser-cached page from 0.5.2 or earlier still requests these
// without a digest. Keep its script and engine together.
const before = ["app.js", "engine.wasm", "style.css", "worker.js"];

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
      const old = await caches.open(key);
      for (const path of before) {
        const response = await old.match(root + path);
        if (response) await cache.put(root + path, response);
      }
      await caches.delete(key);
    }
    await self.clients.claim();
  })());
});

self.addEventListener("fetch", event => {
  const {request} = event;
  if (request.method !== "GET" || !request.url.startsWith(root)) return;
  const address = request.url.slice(root.length);
  const name = address.split("?")[0] || "index.html";
  const path = assets.includes(name) ? name : address;
  if (!assets.includes(path) && !before.includes(path)) return;
  event.respondWith((async () => {
    const cache = await caches.open(version);
    return await cache.match(root + path) || fetch(request);
  })());
});
