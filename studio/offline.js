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
const build = prefix + "__VERSION__-";
const version = build + engines.join("-");
const assets = __ASSETS__;
assets.push(...engines);

const legacy = ["app.js", "engine.wasm", "style.css", "worker.js"];
const program = /^(?:app\.js|(?:engine|mobile)\.wasm)\?[0-9a-f]{16}$/;

// The old cache can itself contain a previous release. Keep only the
// program referenced by its index, with the exact URLs that page requests.
async function keepPrevious(cache, key) {
  const old = await caches.open(key);
  const switching = key.startsWith(build);
  const index = await old.match(root + "index.html");
  const html = index ? await index.text() : "";
  for (const request of await old.keys()) {
    if (!request.url.startsWith(root)) continue;
    const path = request.url.slice(root.length);
    if (assets.includes(path) || !(program.test(path) || legacy.includes(path))) continue;
    if (switching) {
      // Switching the primary pointer isn't a release. Keep the same
      // fallback, not the other engine from the current build.
      if (Object.values(names).includes(path)) continue;
    } else {
      // Only a direct upgrade from an unversioned page needs all four.
      const entry = legacy.includes(path) ? "app.js" : path;
      if (!html.includes('"' + entry + '"')) continue;
    }
    const response = await old.match(request);
    if (response) await cache.put(request, response);
  }
}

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
      await keepPrevious(cache, key);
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
  if (!assets.includes(path) && !program.test(path) && !legacy.includes(path)) return;
  event.respondWith((async () => {
    const cache = await caches.open(version);
    return await cache.match(root + path) || fetch(request);
  })());
});
