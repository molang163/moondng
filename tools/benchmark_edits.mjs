// SPDX-License-Identifier: Apache-2.0
// Time the same Wasm-GC calls as the browser worker, excluding canvas work.
import assert from "node:assert/strict";
import {hash} from "node:crypto";
import {readFileSync as read} from "node:fs";
import {parseArgs} from "node:util";
import {createEngine} from "../studio/inspect/engine.mjs";

const {values, positionals} = parseArgs({
  options: {algorithm: {type: "string", default: "bilinear"}, runs: {type: "string", default: "5"}},
  allowPositionals: true,
});
const runs = Number(values.runs);
const algorithm = ["bilinear", "malvar", "ahd"].indexOf(values.algorithm);
if (positionals.length !== 1 || !Number.isSafeInteger(runs) || runs < 1 || algorithm < 0) {
  throw new Error("usage: node tools/benchmark_edits.mjs INPUT.dng [--algorithm bilinear|malvar|ahd] [--runs N]");
}
const dng = read(positionals[0]);
const binary = read(new URL("../_build/wasm-gc/release/build/studio/inspect/inspect.wasm", import.meta.url));
const {instance} = await WebAssembly.instantiate(binary);
const engine = createEngine(instance.exports);
const meta = engine.load(dng);
const opts = {algorithm, previewEdge: 900};
console.log(`${meta.model} ${values.algorithm} SHA-256 ${hash("sha256", dng)}`);

function measure(label, operation) {
  const times = [], digests = new Map();
  let shape;
  for (let i = 0; i <= runs; i++) {
    const start = performance.now();
    const frame = operation(i);
    const ms = performance.now() - start;
    assert.ok(frame.width > 0 && frame.height > 0);
    assert.equal(frame.pixels.length, frame.width * frame.height * 3);
    const key = i % 2, digest = hash("sha256", frame.pixels);
    if (digests.has(key)) assert.equal(digest, digests.get(key), "inconsistent render");
    digests.set(key, digest);
    shape = `${frame.width}x${frame.height}`;
    if (i) times.push(ms);
  }
  const sorted = times.toSorted((a, b) => a - b);
  const median = (sorted[Math.floor((runs - 1) / 2)] + sorted[Math.floor(runs / 2)]) / 2;
  console.log(`${label} ${shape} median ${median.toFixed(3)} ms  [${times.map(x => x.toFixed(3)).join(" ")}]`);
  return digests;
}

const full = measure("full", () => engine.render(opts));
assert.equal(full.get(0), full.get(1), "repeated full frames differ");
const png = hash("sha256", engine.png());
const drafts = measure("draft", i => engine.draft({...opts, exposure: i % 2 ? 0.5 : -0.5}));
assert.notEqual(drafts.get(0), drafts.get(1), "draft did not respond to exposure");
assert.equal(png, hash("sha256", engine.png()), "draft replaced the full-resolution export");
console.log(`PNG SHA-256 ${png}`);
