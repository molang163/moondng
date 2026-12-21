// SPDX-License-Identifier: Apache-2.0
// Run from the project root after building the release targets. No npm packages.
import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {mkdtempSync, readFileSync as read, rmSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {createEngine} from "../web/engine.mjs";
import * as js from "../_build/js/release/build/web/web.js";

const files = process.argv.slice(2);
if (!files.length) throw new Error("usage: node tools/verify_backends.mjs INPUT.dng ...");
const native = ["_build/native/release/build/cmd/moondng/moondng.exe"];
const wasm = ["moonrun", "_build/wasm/release/build/cmd/moondng/moondng.wasm"];
const module = await WebAssembly.compile(read("_build/wasm-gc/release/build/web/web.wasm"));
assert.deepEqual(WebAssembly.Module.imports(module), []);
const engines = {
  "wasm-gc": createEngine((await WebAssembly.instantiate(module)).exports),
  js: createEngine(js),
};

function compare(actual, expected, label) {
  if (expected.equals(actual)) return;
  const first = expected.findIndex((v, i) => actual[i] !== v);
  throw new Error(label + " at byte " + (first < 0 ? expected.length : first) +
                  ", sizes " + actual.length + " and " + expected.length);
}

function run([command, ...args], input, dir) {
  function output(operation, name) {
    const file = join(dir, name);
    execFileSync(command, [...args, operation, input, file]);
    return read(file);
  }
  return {
    raw: output("raw", "sensor.raw"),
    color: output("develop", "default.ppm"),
  };
}

for (const path of files) {
  const folder = mkdtempSync(join(tmpdir(), "moondng-"));
  try {
    const expected = run(native, path, folder);
    // Each executable must create its own new files.
    const other = run(wasm, path, mkdtempSync(join(folder, "wasm-")));
    compare(other.raw, expected.raw, "wasm sensor");
    compare(other.color, expected.color, "wasm RGB");
    const dng = read(path);
    for (const [name, engine] of Object.entries(engines)) {
      const meta = engine.load(dng);
      assert.equal(meta.width * meta.height * 2, expected.raw.length);
      compare(engine.raw(), expected.raw, name + " sensor");
      const {width, height, pixels} = engine.render();
      const site = engine.probe(0, 0);
      const offset = (site.y * meta.width + site.x) * 2;
      assert.equal(site.value, expected.raw.readUInt16LE(offset));
      const phase = ((site.y - meta.active.y) & 1) * 2 + ((site.x - meta.active.x) & 1);
      assert.equal("RGB"[site.channel], meta.bayer[phase]);
      const ppm = Buffer.concat([Buffer.from(`P6\n${width} ${height}\n255\n`), pixels]);
      compare(ppm, expected.color, name + " RGB");

      // Reopening a bad input must not leave stale data in the worker.
      assert.throws(() => engine.load(dng.subarray(0, 7)), /truncated TIFF/);
      assert.throws(() => engine.render(), /open a DNG/);
      assert.equal(engine.png().length, 0);
      assert.equal(engine.raw().length, 0);
    }
    console.log(path + ": matching RAW and RGB8 on native, wasm, wasm-gc, js");
  } finally {
    rmSync(folder, {recursive: true, force: true});
  }
}
