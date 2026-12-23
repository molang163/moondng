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
const profiles = process.argv[2] === "--profiles";
const files = process.argv.slice(advanced || profiles ? 3 : 2);
if (!files.length) throw new Error("usage: node tools/verify_backends.mjs [--advanced|--profiles] INPUT.dng ...");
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
function edited(path, folder, engines, info, bayer) {
  const mono = info.color_planes === 1;
  const sample = info.bayer === "NoCFA" ? 0 : info.samples_per_pixel - 1;
  const args = ["--orientation", "8", "--exposure", "-0.5", "--best-quality",
                "--sample", String(sample), "--brightness", "0.25", "--saturation", "1.2"];
  const options = {orientation: 8, exposure: -0.5, bestQuality: true, sample,
                   brightness: 0.25, saturation: 1.2, previewEdge: 480};
  if (!mono) {
    args.push("--temperature", "4500", "--tint", "17");
    Object.assign(options, {temperature: 4500, tint: 17});
  }
  const edits = bayer ? [["malvar", 1, 16], ["ahd", 2, 8]] : [["bilinear", 0, 16]];
  for (const [method, algorithm, bits] of edits) {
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
      if (mono) assert.equal(frame.profile, null);
      else {
        assert.equal(frame.profile.temperature, 4500);
        assert.equal(frame.profile.tint, 17);
        assert.equal(frame.profile.gains.length, info.color_planes);
      }
      if (sample) assert.equal(engine.probe(0, 0).sample, sample);
      assert.equal(frame.pixels.length, frame.width * frame.height * 3);
      // The page transfers the preview to another thread. Detaching that
      // buffer must not detach the image retained by the encoder.
      structuredClone(frame.pixels, {transfer: [frame.pixels.buffer]});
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

function checkProfiles(path, folder, info) {
  const modes = [];
  for (const [i, profile] of info.camera_profiles.entries()) {
    const choice = ["--camera-profile", String(i), "--look", "on"];
    modes.push([profile.name || String(i), choice, {cameraProfile: i, look: true}]);
  }
  if (info.as_shot_icc) modes.push(["shot", ["--icc", "as-shot"], {icc: 1}]);
  if (info.current_icc) modes.push(["current", ["--icc", "current"], {icc: 2}]);
  for (const [i, [label, args, settings]] of modes.entries()) {
    const options = {...settings, previewEdge: 480, exposure: 0.5};
    const output = (prefix, [cmd, ...command]) => {
      const dest = join(folder, prefix + "-" + i + ".ppm");
      execFileSync(cmd, [...command, "develop", path, dest, ...args, "--exposure", "0.5"]);
      return read(dest);
    };
    const ppm = output("native", native);
    compare(output("wasm", wasm), ppm, "wasm profile " + label);
    let draft;
    for (const [name, engine] of Object.entries(engines)) {
      const frame = engine.render(options);
      const header = Buffer.from("P6\n" + frame.width + " " + frame.height + "\n255\n");
      compare(ppm.subarray(0, header.length), header, name + " dimensions");
      compare(frame.pixels, ppm.subarray(header.length), name + " profile " + label);
      if (settings.icc) {
        assert.equal(frame.profile, null);
        assert.throws(() => engine.sampleWhite(0, 0), /neutral patch/);
      } else if (info.color_planes > 1) {
        const p = info.camera_profiles[settings.cameraProfile];
        assert.equal(frame.profile.triple, p.illuminants.length === 3);
      }
      const edit = engine.draft({...options, exposure: -0.5});
      draft ??= Buffer.from(edit.pixels);
      compare(edit.pixels, draft, name + " edited profile draft " + label);
      if (frame.width <= 480 && frame.height <= 480)
        compare(engine.draft(options).pixels, Buffer.from(frame.pixels), name + " unscaled draft " + label);
    }
  }
  for (const engine of Object.values(engines)) {
    assert.throws(() => engine.render({cameraProfile: info.camera_profiles.length}), /profile index/);
    assert.equal(engine.png().length, 0);
    if (info.as_shot_icc) assert.throws(() => engine.render({icc: 1, look: true}), /ICC/);
  }
  console.log(path + ": " + modes.length + " profile renders match, including edited drafts");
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
    const info = JSON.parse(execFileSync(native[0], ["info", path]));
    const bayer = ["RGGB", "BGGR", "GBRG", "GRBG"].includes(info.bayer);
    const size = info.sample_format === 3 || info.bits > 16 ? 4 : 2;
    const sample = pos => info.sample_format === 3 ? expected.raw.readFloatLE(pos) :
      size === 4 ? expected.raw.readUInt32LE(pos) : expected.raw.readUInt16LE(pos);
    for (const [name, engine] of Object.entries(engines)) {
      const meta = engine.load(dng);
      for (const key of ["samples_per_pixel", "color_planes", "bayer", "cfa_layout", "cfa_repeat_dim",
                         "cfa_pattern", "cfa_plane_color", "default_scale", "best_quality_scale",
                         "opcode_lists", "opcode_bounds", "required_bounds", "colorimetric_reference",
                         "camera_profiles", "selected_profile", "as_shot_profile_name",
                         "camera_calibration_signature", "as_shot_icc", "current_icc", "icc_warnings"])
        assert.deepEqual(meta[key], info[key], name + " " + key);
      for (const key of ["width", "height", "big_tiff", "bits", "sample_format", "compression",
                         "predictor", "planar_configuration", "sub_tile_rows", "sub_tile_cols"])
        assert.equal(meta[key], info[key], name + " " + key);
      assert.equal(meta.width * meta.height * meta.samples_per_pixel * size, expected.raw.length);
      compare(engine.raw(), expected.raw, name + " sensor");
      const {width, height, pixels, sensorBounds} = engine.render();
      if (!meta.opcode_bounds) assert.deepEqual(sensorBounds, meta.active);
      const site = engine.probe(0, 0);
      const offset = (site.y * meta.width + site.x) * size * meta.samples_per_pixel;
      if (info.color_planes === 1) {
        assert.equal(site.mono, sample(offset));
      } else if (info.bayer === "NoCFA") {
        assert.deepEqual(site.rgb, Array.from({length: info.color_planes}, (_, i) => sample(offset + i * size)));
      } else {
        assert.equal(site.value, sample(offset));
        const [rows, cols] = meta.cfa_repeat_dim;
        // TrimBounds in the first two lists moves the CFA origin. A third-list
        // trim applies to the reconstructed image and cannot move that origin.
        const phase = ((site.y - sensorBounds.y) % rows) * cols + (site.x - sensorBounds.x) % cols;
        // The probe and CFAPattern both use physical color codes. CFAPlaneColor
        // describes the camera's plane order, which may be GBR even for GRBG.
        assert.equal(site.channel, meta.cfa_pattern[phase], name + " CFA probe " + path);
        if (bayer) assert.equal("RGB"[site.channel], meta.bayer[phase], name + " Bayer phase " + path);
      }
      const ppm = Buffer.concat([Buffer.from(`P6\n${width} ${height}\n255\n`), pixels]);
      compare(ppm, expected.color, name + " RGB");
    }
    if (advanced) edited(path, folder, engines, info, bayer);
    if (profiles) checkProfiles(path, folder, info);
    for (const engine of Object.values(engines)) {
      // Reopening a bad input must not leave stale data in the worker.
      assert.throws(() => engine.load(dng.subarray(0, 7)), /truncated TIFF/);
      assert.throws(() => engine.render(), /open a DNG/);
      assert.throws(() => engine.draft(), /editable preview/);
      assert.equal(engine.png().length, 0);
      assert.equal(engine.raw().length, 0);
    }
    console.log(path + ": matching RAW, RGB8" + (advanced ? (!bayer ? ", edited PNG16" : ", Malvar PNG16 and AHD PNG8") : "") +
                " on native, wasm, wasm-gc, js");
  } finally {
    rmSync(folder, {recursive: true, force: true});
  }
}
