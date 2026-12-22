// SPDX-License-Identifier: Apache-2.0
// Compare release builds using the same input and Web adapter.
import {execFileSync} from "node:child_process";
import {hash} from "node:crypto";
import {mkdtempSync, readFileSync as read, rmSync, unlinkSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {parseArgs} from "node:util";
import {createEngine} from "../web/engine.mjs";

const {values, positionals} = parseArgs({
  options: {baseline: {type: "string"}, runs: {type: "string", default: "5"}},
  allowPositionals: true,
});
const runs = Number(values.runs);
if (positionals.length !== 1 || !Number.isSafeInteger(runs) || runs < 1 || values.baseline === "") {
  throw new Error("usage: node tools/benchmark_decode.mjs INPUT.dng [--baseline PATH/_build] [--runs N]");
}

const [input] = positionals;
const dng = read(input);
console.log(`${input} SHA-256 ${hash("sha256", dng)}`);
const builds = [{name: "current", dir: join(import.meta.dirname, "../_build")}];
if (values.baseline) builds.unshift({name: "baseline", dir: values.baseline});
for (const build of builds) {
  build.cli = join(build.dir, "native/release/build/cmd/moondng/moondng.exe");
  const wasm = read(join(build.dir, "wasm-gc/release/build/web/web.wasm"));
  const {instance} = await WebAssembly.instantiate(wasm);
  build.engine = createEngine(instance.exports);
}

let reference;
function benchmark(label, decode) {
  for (const build of builds) build.samples = [];
  for (let round = 0; round <= runs; round++) {
    // Alternate which build goes first. Check the warm-up too.
    for (const build of round % 2 ? builds : builds.toReversed()) {
      const {ms, raw} = decode(build);
      const digest = hash("sha256", raw);
      reference ??= digest;
      if (!raw.length || digest !== reference) {
        throw new Error(`${build.name} ${label} round ${round}: empty or inconsistent RAW`);
      }
      if (round) build.samples.push(ms);
    }
  }
  for (const {name, samples} of builds) {
    const sorted = samples.toSorted((a, b) => a - b);
    const median = (sorted[Math.floor((runs - 1) / 2)] + sorted[Math.floor(runs / 2)]) / 2;
    const list = samples.map(ms => ms.toFixed(3)).join(" ");
    console.log(`${name} ${label} median ${median.toFixed(3)} ms  [${list}]`);
  }
}

const folder = mkdtempSync(join(tmpdir(), "moondng-"));
try {
  const output = join(folder, "sensor.raw");
  benchmark("native raw (startup + I/O)", ({cli}) => {
    const start = performance.now();
    execFileSync(cli, ["raw", input, output]);
    const ms = performance.now() - start;
    const raw = read(output);
    unlinkSync(output);
    return {ms, raw};
  });
} finally {
  rmSync(folder, {recursive: true, force: true});
}

benchmark("wasm-gc engine.load (warm, bridge included)", ({engine}) => {
  const start = performance.now();
  const meta = engine.load(dng);
  const ms = performance.now() - start;
  const raw = engine.raw();
  if (raw.length !== meta.width * meta.height * 2) throw new Error("unexpected Web RAW size");
  return {ms, raw};
});
console.log(`RAW SHA-256 ${reference}`);
