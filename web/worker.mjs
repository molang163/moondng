// SPDX-License-Identifier: Apache-2.0
// The build puts engine.mjs and a base64-encoded Wasm-GC module in this worker.
let engine;

self.onmessage = async ({data}) => {
  const {kind, revision} = data;
  try {
    if (kind === "load") {
      const binary = Uint8Array.from(atob(wasmBase64), ch => ch.charCodeAt(0));
      const {instance} = await WebAssembly.instantiate(binary);
      engine = createEngine(instance.exports);
      const bytes = new Uint8Array(data.buffer);
      const start = performance.now();
      const meta = engine.load(bytes);
      postMessage({kind, meta, time: performance.now() - start});
    } else if (kind === "select") {
      const start = performance.now();
      const meta = engine.select(data.index);
      postMessage({kind, revision, meta, time: performance.now() - start});
    } else if (kind === "render" || kind === "draft") {
      const start = performance.now();
      const frame = engine[kind](data.options);
      const time = performance.now() - start;
      const transfer = [frame.pixels.buffer];
      if (frame.alpha) transfer.push(frame.alpha.buffer);
      postMessage({kind, revision, time, ...frame}, transfer);
    } else if (kind === "white") {
      postMessage({kind, revision, profile: engine.sampleWhite(data.x, data.y, data.single)});
    } else if (kind === "probe") {
      postMessage({kind, revision, site: engine.probe(data.x, data.y, data.geometry)});
    } else if (kind === "verify") {
      postMessage({kind, checks: engine.verify()});
    } else if (kind === "png" || kind === "raw" || kind === "attachment") {
      const bytes = kind === "attachment" ? engine.attachment(data.index) : engine[kind]();
      if (!bytes.length) throw new Error("No image to export");
      postMessage({kind, index: data.index, bytes}, [bytes.buffer]);
    }
  } catch (e) {
    postMessage({kind, revision, error: e instanceof WebAssembly.CompileError
      ? "此浏览器未能加载 Wasm-GC，请使用支持 Wasm-GC 的新版浏览器" : e.message});
  }
};
