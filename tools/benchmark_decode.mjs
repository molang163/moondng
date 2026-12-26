// SPDX-License-Identifier: Apache-2.0
// Compare release builds using the same input and Web adapter.
import {execFileSync} from "node:child_process";
import {hash} from "node:crypto";
import {existsSync, mkdtempSync, readFileSync as read, rmSync, unlinkSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {parseArgs} from "node:util";
import {createEngine} from "../studio/inspect/engine.mjs";

const {values, positionals} = parseArgs({
  options: {baseline: {type: "string"}, runs: {type: "string", default: "5"}, render: {type: "boolean"}},
  allowPositionals: true,
});
const runs = Number(values.runs);
if (positionals.length !== 1 || !Number.isSafeInteger(runs) || runs < 1 || values.baseline === "") {
  throw new Error("usage: node tools/benchmark_decode.mjs INPUT.dng [--baseline PATH/_build] [--runs N] [--render]");
}

const [input] = positionals;
const format = values.render ? "PPM" : "RAW";
const dng = read(input);
console.log(`${input} SHA-256 ${hash("sha256", dng)}`);
const builds = [{name: "current", dir: join(import.meta.dirname, "../_build")}];
if (values.baseline) builds.unshift({name: "baseline", dir: values.baseline});
for (const build of builds) {
  build.cli = join(build.dir, "native/release/build/cmd/moondng/moondng.exe");
  const release = join(build.dir, "wasm-gc/release/build");
  const adapter = join(release, "studio/inspect/inspect.wasm");
  // Releases up to 0.4.0 built the same API under web/.
  const wasm = read(build.name === "baseline" && !existsSync(adapter)
    ? join(release, "web/web.wasm") : adapter);
  const {instance} = await WebAssembly.instantiate(wasm);
  build.engine = createEngine(instance.exports);
}

let reference;
function benchmark(label, measure) {
  for (const build of builds) build.samples = [];
  for (let round = 0; round <= runs; round++) {
    // Alternate which build goes first. Check the warm-up too.
    for (const build of round % 2 ? builds : builds.toReversed()) {
      const {ms, bytes} = measure(build);
      const digest = hash("sha256", bytes);
      reference ??= digest;
      if (!bytes.length || digest !== reference) {
        throw new Error(`${build.name} ${label} round ${round}: empty or inconsistent ${format}`);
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
  const operation = values.render ? "develop" : "raw";
  const output = join(folder, values.render ? "image.ppm" : "sensor.raw");
  benchmark(`native ${operation} (startup + I/O)`, ({cli}) => {
    const start = performance.now();
    execFileSync(cli, [operation, input, output]);
    const ms = performance.now() - start;
    const bytes = read(output);
    unlinkSync(output);
    return {ms, bytes};
  });
} finally {
  rmSync(folder, {recursive: true, force: true});
}

if (values.render) {
  for (const {engine} of builds) engine.load(dng);
  benchmark("wasm-gc engine.render (warm, bridge included)", ({engine}) => {
    const start = performance.now();
    const {width, height, pixels} = engine.render({previewEdge: 900});
    const ms = performance.now() - start;
    if (pixels.length !== width * height * 3) throw new Error("unexpected Web RGB size");
    const header = Buffer.from(`P6\n${width} ${height}\n255\n`);
    return {ms, bytes: Buffer.concat([header, pixels])};
  });
} else {
  benchmark("wasm-gc engine.load (warm, bridge included)", ({engine}) => {
    const start = performance.now();
    const meta = engine.load(dng);
    const ms = performance.now() - start;
    const bytes = engine.raw();
    if (bytes.length !== meta.width * meta.height * meta.samples_per_pixel * 2) {
      throw new Error("unexpected Web RAW size");
    }
    return {ms, bytes};
  });
}
console.log(`${format} SHA-256 ${reference}`);
