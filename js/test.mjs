// SPDX-License-Identifier: Apache-2.0
// Called by tools/test_js_api.py, which supplies independent native CLI output.
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import * as api from "../_build/js-api/moondng.mjs";

const { open, DngError } = api;
const read = name => readFileSync(join(process.argv[2], name));
const same = (bytes, name) => assert(Buffer.from(bytes).equals(read(name)), name);
const fails = (fn, code) => assert.throws(fn, e =>
  e instanceof DngError && e instanceof Error && e.code === code && !!e.message);
assert.deepEqual(Object.keys(api), ["DngError", "open"]);

const sigma = open(readFileSync(new URL("../examples/7280.dng", import.meta.url)));
assert.deepEqual(sigma.info, {
  make: "SIGMA", model: "SIGMA fp", version: "1.4.0.0", width: 1920, height: 1080,
  exposureTime: 0.02, iso: 3200, dateTime: "2024:02:29 19:10:21",
});
assert.equal(sigma.preview(), null);
const { pixels, ...sensor } = sigma.raw();
assert.deepEqual(sensor, {
  width: 1936, height: 1090, bits: 8, channels: 1, orientation: 1,
  cfa: ["RG", "GB"], black: Array(4).fill(256.0390625), white: [4095],
});
assert(pixels instanceof Uint16Array);
const stored = read("sigma.raw");
assert.equal(pixels.length * 2, stored.length);
for (let i = 0; i < pixels.length; i++) assert.equal(pixels[i], stored.readUInt16LE(i * 2));
const small = sigma.develop({ maxSize: 256 });
assert.deepEqual([small.width, small.height, small.bits], [240, 135, 8]);

for (const bits of [8, 16]) {
  const recipe = read("style" + bits + ".json").toString();
  const image = sigma.develop({ recipe });
  assert.equal(image.bits, bits);
  assert.equal(Math.max(image.width, image.height), bits === 8 ? 1600 : 480);
  writeFileSync(join(process.argv[2], "style" + bits + ".png"), image.png());
  for (const opt of [{ exposure: 0 }, { maxSize: 512 }, { bits: 8 }])
    fails(() => sigma.develop({ recipe, ...opt }), "invalid_option");
}
for (const recipe of [null, {}, "", "{}", "invalid JSON"])
  fails(() => sigma.develop({ recipe }), "invalid_option");
const saved = JSON.parse(read("style8.json"));
for (const partial of [saved.edits, { ...saved, format: undefined }, { ...saved, version: 2 }])
  fails(() => sigma.develop({ recipe: JSON.stringify(partial) }), "invalid_option");

// Offset input view, mutation after open(), independent files and returned arrays.
const view = Buffer.concat([Buffer.of(9), read("ramp.dng"), Buffer.of(5)]).subarray(1, -1);
const ramp = open(view);
view.fill(0);
assert.deepEqual([ramp.info.width, ramp.info.height], [3, 4]);
assert(!("iso" in ramp.info));
const raw = ramp.raw();
assert.deepEqual([raw.width, raw.height, raw.orientation, raw.cfa], [4, 3, 6, ["BG", "GR"]]);
raw.pixels.fill(0);
assert.deepEqual([...ramp.raw().pixels], Array.from({ length: 12 }, (_, i) => i * 257));
for (const [name, kind] of [["uint", Uint32Array], ["float", Float32Array]]) {
  const { pixels, bits } = open(Uint8Array.from(read(name + ".dng")).buffer).raw();
  assert.equal(bits, 32);
  assert(pixels instanceof kind);
  assert.deepEqual([...pixels], Array.from({ length: 12 }, (_, i) =>
    kind === Uint32Array ? 0xffffffff - i : i / 8));
}

assert.deepEqual(open(read("xtrans.dng")).raw().cfa,
  ["RGRBGB", "GBGGRG", "GRGGBG", "BGBRGR", "GRGGBG", "GBGGRG"]);
const aux = open(read("aux.dng"));
assert.deepEqual([aux.info.width, aux.info.height], [10, 14]);
assert.equal(aux.raw().cfa, null);
const png = aux.preview();
assert.deepEqual([png.type, png.width, png.height], ["image/png", 5, 7]);
same(png.bytes, "preview.png");
const jpeg = open(read("jpeg.dng"));
const embedded = jpeg.preview();
assert.deepEqual([embedded.type, embedded.width, embedded.height], ["image/jpeg", 7, 5]);
same(embedded.bytes, "preview.jpg");
embedded.bytes.fill(0);
same(jpeg.preview().bytes, "preview.jpg");

const rgb = ramp.develop();
assert(rgb.pixels instanceof Uint8Array);
same(rgb.png(), "ramp.png");
same(ramp.develop({ maxSize: 4 }).png(), "ramp.png");
assert.equal(ramp.develop({ maxSize: 1 }).pixels.length, 3);
const rgba = rgb.rgba();
assert(rgba instanceof Uint8ClampedArray);
assert.equal(rgba.length, 4 * rgb.width * rgb.height);
for (let i = 0; i < rgba.length; i++)
  assert.equal(rgba[i], i % 4 === 3 ? 255 : rgb.pixels[i - Math.floor(i / 4)]);
const deep = ramp.develop({ bits: 16, exposure: 0.75, temperature: 5200, tint: -10, saturation: 0.6 });
assert(deep.pixels instanceof Uint16Array);
assert(!("rgba" in deep));
same(deep.png(), "edit.png");
const codes = read("edit.ppm").subarray(-deep.pixels.byteLength);
for (let i = 0; i < deep.pixels.length; i++) assert.equal(deep.pixels[i], codes.readUInt16BE(i * 2));
for (const image of [rgb, deep]) {
  image.pixels[0] = image.bits === 8 ? 173 : 0xbeef;
  writeFileSync(join(process.argv[2], "modified" + image.bits + ".png"), image.png());
  assert.equal(image.pixels[0], image.bits === 8 ? 173 : 0xbeef);
  structuredClone(image.pixels, { transfer: [image.pixels.buffer] });
  fails(() => image.png(), "invalid_option");
  fails(() => open(image.pixels.buffer), "invalid");
}
same(ramp.develop().png(), "ramp.png");

fails(() => open(new Uint8Array(3)), "invalid");
fails(() => open(read("unsupported.dng")), "unsupported");
fails(() => open("test.dng"), "invalid_option");
const damaged = open(read("damaged.dng"));
assert.equal(damaged.info.width, 3);
fails(() => damaged.raw(), "invalid");
fails(() => damaged.develop(), "invalid");
for (const options of [null, [], { bits: 12 }, { exposure: Infinity }, { exposure: 17 },
  { saturation: NaN }, { saturation: -1 }, { temperature: 1666 }, { tint: 151 },
  { maxSize: 0 }, { maxSize: 2.5 }, { maxSize: 2 ** 31 }, { brightness: 1 }])
  fails(() => ramp.develop(options), "invalid_option");
console.log("JS metadata, previews, raw samples, RGB8/16, options and typed errors passed");
