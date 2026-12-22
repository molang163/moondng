// SPDX-License-Identifier: Apache-2.0
// Run from the project root after building the release targets. No npm packages.
import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {mkdtempSync, readFileSync as read, rmSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {createEngine} from "../web/engine.mjs";
import * as js from "../_build/js/release/build/web/web.js";

const advanced = process.argv[2] === "--advanced";
const files = process.argv.slice(advanced ? 3 : 2);
if (!files.length) throw new Error("usage: node tools/verify_backends.mjs [--advanced] INPUT.dng ...");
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

// The 16-bit download must be the full render even after editing a draft.
function edited(path, folder, engines) {
  const args = ["--orientation", "8", "--exposure", "-0.5", "--temperature", "4500",
                "--tint", "17", "--brightness", "0.25", "--saturation", "1.2"];
  const options = {orientation: 8, exposure: -0.5, temperature: 4500, tint: 17,
                   brightness: 0.25, saturation: 1.2, previewEdge: 480};
  for (const [method, algorithm, bits] of [["malvar", 1, 16], ["ahd", 2, 8]]) {
    const highlights = algorithm === 2;
    const command = [...args, "--algorithm", method, "--bits", String(bits),
                     "--highlights", highlights ? "on" : "off"];
    const output = (name, [cmd, ...prefix]) => {
      const dest = join(folder, name + "-" + method + ".png");
      execFileSync(cmd, [...prefix, "develop", path, dest, ...command]);
      return read(dest);
    };
    const png = output("native", native);
    assert.equal(png[24], bits);
    compare(output("wasm", wasm), png, "wasm " + method);
    let draft;
    for (const [name, engine] of Object.entries(engines)) {
      const frame = engine.render({...options, algorithm, bits, highlights});
      assert.equal(frame.profile.temperature, 4500);
      assert.equal(frame.profile.tint, 17);
      assert.equal(frame.pixels.length, frame.width * frame.height * 3);
      const edit = engine.draft({...options, exposure: 0.5});
      assert.equal(edit.width, frame.draftWidth);
      assert.equal(edit.height, frame.draftHeight);
      assert.ok(Math.max(edit.width, edit.height) <= 480);
      assert.equal(edit.pixels.length, edit.width * edit.height * 3);
      draft ??= Buffer.from(edit.pixels);
      compare(edit.pixels, draft, name + " draft " + method);
      const original = engine.draft(options);
      assert.ok(!draft.equals(original.pixels), name + ": exposure did not update the draft");
      compare(engine.png(), png, name + " PNG " + method);
    }
  }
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
    }
    if (advanced) edited(path, folder, engines);
    for (const engine of Object.values(engines)) {
      // Reopening a bad input must not leave stale data in the worker.
      assert.throws(() => engine.load(dng.subarray(0, 7)), /truncated TIFF/);
      assert.throws(() => engine.render(), /open a DNG/);
      assert.throws(() => engine.draft(), /editable preview/);
      assert.equal(engine.png().length, 0);
      assert.equal(engine.raw().length, 0);
    }
    console.log(path + ": matching RAW, RGB8" + (advanced ? ", Malvar PNG16 and AHD PNG8" : "") +
                " on native, wasm, wasm-gc, js");
  } finally {
    rmSync(folder, {recursive: true, force: true});
  }
}
