// SPDX-License-Identifier: Apache-2.0
// build.py fills these from the exact assets in this build.
const root = self.registration.scope;
const prefix = "moondng-" + root + "-";
const engine = self.location.search === "?mobile" ? "mobile.wasm" : "engine.wasm";
const version = prefix + "__VERSION__-" + engine;
const assets = __ASSETS__;
assets.push(engine);

self.addEventListener("install", event => {
  event.waitUntil(caches.open(version).then(cache =>
    // Ask the server whether each file is current. The page has just
    // loaded most of them, and an unchanged file is not sent again.
    cache.addAll(assets.map(path => new Request(root + path, {cache: "no-cache"})))));
});

self.addEventListener("activate", event => {
  event.waitUntil((async () => {
    for (const key of await caches.keys()) {
      if (key.startsWith(prefix) && key !== version) await caches.delete(key);
    }
    await self.clients.claim();
  })());
});

self.addEventListener("fetch", event => {
  const {request} = event;
  if (request.method !== "GET" || !request.url.startsWith(root)) return;
  const path = request.url.slice(root.length).split("?")[0] || "index.html";
  if (!assets.includes(path)) return;
  event.respondWith((async () => {
    const cache = await caches.open(version);
    return await cache.match(root + path) || fetch(request);
  })());
});
