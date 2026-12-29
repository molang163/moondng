// SPDX-License-Identifier: Apache-2.0
// Run from the project root after building the release targets. No npm packages.
import assert from "node:assert/strict";
import {execFileSync, spawnSync} from "node:child_process";
import {hash} from "node:crypto";
import {existsSync, mkdtempSync, readFileSync as read, rmSync, writeFileSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {createEngine} from "../studio/inspect/engine.mjs";
import * as js from "../_build/js/release/build/studio/inspect/inspect.js";

const advanced = process.argv[2] === "--advanced";
const profiles = process.argv[2] === "--profiles";
const auxiliary = process.argv[2] === "--auxiliary";
const metadata = process.argv[2] === "--metadata";
const reject = process.argv[2] === "--reject";
const samples = process.argv[2] === "--samples";
const nativeReference = process.argv[2] === "--native-reference";
if (nativeReference && process.argv.length !== 6)
  throw new Error("usage: node tools/verify_backends.mjs --native-reference RAW PPM INPUT.dng");
const files = nativeReference ? [process.argv[5]]
  : process.argv.slice(advanced || profiles || auxiliary || metadata || reject || samples ? 3 : 2);
if (!files.length) throw new Error("usage: node tools/verify_backends.mjs [--advanced|--profiles|--auxiliary|--metadata|--reject|--samples] INPUT.dng ...");
const native = ["_build/native/release/build/cmd/moondng/moondng.exe"];
const wasm = ["moonrun", "_build/wasm/release/build/cmd/moondng/moondng.wasm"];
const module = await WebAssembly.compile(read("_build/wasm-gc/release/build/studio/inspect/inspect.wasm"));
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

// #1110 used to develop a pink fringe in the draft. At -2 EV, this bright
// 5×5 patch stays in gamut and uses only the power-law section of sRGB.
function checkDraftEdge(engine) {
  const options = {tone: 1, exposure: -2};
  const full = engine.render({...options, previewEdge: 900});
  const draft = engine.draft(options);
  for (let c = 0; c < 3; ++c) {
    let sum = 0;
    for (let y = 1690; y < 1695; ++y) {
      for (let x = 2335; x < 2340; ++x) {
        const v = full.pixels[(y * full.width + x) * 3 + c];
        assert.ok(v > 10 && v < 255, "expected a bright, unclipped patch");
        sum += ((v / 255 + .055) / 1.055) ** 2.4;
      }
    }
    const mean = Math.round(255 * (1.055 * (sum / 25) ** (1 / 2.4) - .055));
    const value = draft.pixels[(338 * draft.width + 467) * 3 + c];
    assert.ok(Math.abs(value - mean) <= 1, `Nexus 5X draft channel ${c}: ${value} vs ${mean}`);
  }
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

function checkMetadata(path, folder) {
  const input = read(path);
  function json([cmd, ...args], op) {
    return JSON.parse(execFileSync(cmd, [...args, op, path], {maxBuffer: 8 * 1024 * 1024}));
  }
  const info = json(native, "info");
  const tags = json(native, "tags");
  assert.deepEqual(json(wasm, "tags"), tags);
  const digests = tags.filter(t => t.directory === "ifd0" && t.count !== "0" &&
    [50972, 50973, 51111].includes(t.tag)).map(t => t.tag).sort();
  function verify([cmd, ...args], file = path) {
    const result = spawnSync(cmd, [...args, "verify", file], {encoding: "utf8"});
    assert.equal(result.status, file === path && digests.length ? 0 : 1, result.stderr);
    if (!digests.length) assert.match(result.stderr, /no stored digests/);
    if (file !== path) assert.match(result.stderr, /digest mismatch/);
    const checks = JSON.parse(result.stdout);
    assert.deepEqual(checks.map(c => c.tag).sort(), digests);
    assert.equal(checks.every(c => c.matches), file === path);
    return checks;
  }
  const checks = verify(native);
  assert.deepEqual(verify(wasm), checks);
  const keys = ["compatibility", "capture", "sequence", "image_stats", "default_user_crop", "masked_areas", "hints"];
  const other = json(wasm, "info");
  for (const k of keys) assert.deepEqual(other[k], info[k], "wasm " + k);
  const packets = info.capture.packets.map((p, i) => {
    const op = p.kind === "original" ? ["original", path] : ["tag", path, p.directory, String(p.tag)];
    function get([cmd, ...args]) {
      const dest = join(folder, cmd.split("/").pop() + "-" + i);
      execFileSync(cmd, [...args, ...op, dest]);
      return read(dest);
    }
    const expected = get(native);
    compare(get(wasm), expected, "wasm " + p.kind);
    return expected;
  });
  const damaged = checks.length ? Buffer.from(input) : null;
  if (damaged) {
    const index = damaged.indexOf(Buffer.from(checks[0].expected, "hex"));
    assert.ok(index >= 0);
    damaged[index] ^= 1;
    const bad = join(folder, "bad-digest.dng");
    writeFileSync(bad, damaged);
    assert.deepEqual(verify(wasm, bad), verify(native, bad));
  }
  for (const [name, engine] of Object.entries(engines)) {
    if (damaged) {
      engine.load(damaged);
      assert.ok(engine.verify().some(c => !c.matches), name + " missed a damaged checksum");
    }
    const m = engine.load(input);
    for (const k of keys) assert.deepEqual(m[k], info[k], name + " " + k);
    if (info.sequence?.id === "sequence") {
      // verify_digests.write_packet_file uses sensor [7,17) at half size.
      const frame = engine.render({stage: 0, tone: 2, orientation: 1, bits: 16});
      assert.equal(frame.width, 5);
      assert.deepEqual(Array.from({length: 5}, (_, x) => engine.probe(x, 0).x), [8, 10, 12, 14, 16]);
    }
    assert.deepEqual(engine.verify(), checks);
    packets.forEach((expected, i) => compare(engine.attachment(i), expected, name + " packet " + i));
    assert.throws(() => engine.attachment(packets.length));
    assert.throws(() => engine.load(input.subarray(0, 7)));
    assert.deepEqual(engine.verify(), []);
    assert.throws(() => engine.attachment(0));
  }
  console.log(path + ": metadata, " + packets.length + " packets and " + checks.length + " checksums match on all four targets");
}

function checkAuxiliary(path, folder) {
  const info = JSON.parse(execFileSync(native[0], ["info", path]));
  assert.ok(info.auxiliary.length, "no auxiliary images in " + path);
  const input = read(path);
  for (const engine of Object.values(engines)) {
    const m = engine.load(input);
    assert.deepEqual(m.auxiliary, info.auxiliary);
    assert.deepEqual(m.compatibility, info.compatibility);
    assert.equal(m.preferred_preview, info.preferred_preview);
    assert.deepEqual(m.depth, info.depth);
  }

  function reference(op, args, suffix = "png") {
    function get([command, ...prefix]) {
      const dest = join(folder, "output." + suffix);
      const index = op === "extract" ? [args[0]] : [];
      execFileSync(command, [...prefix, op, path, ...index, dest, ...args.slice(index.length)]);
      const bytes = read(dest);
      rmSync(dest);
      return bytes;
    }
    const result = get(native);
    compare(get(wasm), result, "wasm " + op + " " + args.join(" "));
    return result;
  }

  // Exercise the real bridge, including download state, not just its decoder.
  for (const a of info.auxiliary) {
    const index = String(a.index);
    const camera = [32803, 34892].includes(a.photometric);
    const align = !camera && !a.preview;
    const bits = a.bits > 8 || align ? 16 : 8;
    const decoded = reference("extract", [index], "raw");
    const options = ["--bits", String(bits), ...(align ? ["--align"] : [])];
    const png = reference("extract", [index, ...options]);
    for (const [name, engine] of Object.entries(engines)) {
      const m = engine.select(a.index);
      assert.equal(m.width, a.width);
      assert.equal(m.height, a.height);
      if (!camera) assert.equal(m.role, a.role);
      assert.equal(engine.png().length, 0);
      compare(engine.raw(), decoded, name + " samples " + index);
      const frame = engine.render({bits, align});
      assert.equal(frame.alpha, null);
      assert.equal(frame.pixels.length, frame.width * frame.height * 3);
      compare(engine.png(), png, name + " layer PNG " + index);
      const site = engine.probe(0, 0);
      if (align) {
        assert.equal(site.bits, bits);
        assert.ok(site.aligned >= 0 && site.aligned < 2 ** bits);
      } else if (!camera) {
        const i = (site.y * a.width + site.x) * a.samples_per_pixel;
        const at = j => a.sample_format === 3 ? decoded.readFloatLE(4 * j) :
          a.bits > 16 ? decoded.readUInt32LE(4 * j) : decoded.readUInt16LE(2 * j);
        assert.deepEqual(site.codes, Array.from({length: a.samples_per_pixel}, (_, c) => at(i + c)));
      }
    }
    console.log(path + " layer " + index + " " + a.role + ": samples and PNG" + bits + (align ? " aligned" : "") + " match");
  }
  for (const engine of Object.values(engines)) {
    assert.throws(() => engine.select(info.auxiliary.length), /index/);
    assert.equal(engine.png().length, 0);
    assert.equal(engine.raw().length, 0);
    assert.equal(engine.select(-1).width, info.width);
  }
  for (const a of info.auxiliary.filter(a => ["transparency", "semantic"].includes(a.role))) {
    const mask = a.index;
    const background = a.role === "transparency" ? 2 : 0;
    const png = reference("develop", ["--mask", String(mask), "--bits", "16",
      "--background", background ? "white" : "transparent"]);
    for (const [name, engine] of Object.entries(engines)) {
      const frame = engine.render({bits: 16, mask, background});
      if (background) assert.equal(frame.alpha, null);
      else assert.equal(frame.alpha.length, frame.width * frame.height);
      compare(engine.png(), png, name + " composite " + mask);
    }
  }
  console.log(path + ": all layers, composites and recovery match on native, wasm, wasm-gc, js");
}


// verify_compression.py checks native RAW and sensor PNG against independent
// references first. Full decoding can report padding that header-only info
// cannot see, so only compare the decoded results here.
function checkSamples(path, folder) {
  const input = read(path);
  const base = path.slice(0, -4);
  const expected = read(base + ".raw");
  const png = existsSync(base + ".png") ? read(base + ".png") : null;
  const [cmd, ...args] = wasm;
  const out = join(folder, "sensor");
  execFileSync(cmd, [...args, "raw", path, out + ".raw"]);
  compare(read(out + ".raw"), expected, path + " wasm RAW");
  if (png) {
    execFileSync(cmd, [...args, "develop", path, out + ".png", "--stage", "sensor", "--tone", "linear", "--bits", "16"]);
    compare(read(out + ".png"), png, path + " wasm sensor");
  }
  for (const [name, engine] of Object.entries(engines)) {
    engine.load(input);
    compare(engine.raw(), expected, path + " " + name + " RAW");
    if (png) {
      engine.render({stage: 0, tone: 2, bits: 16});
      compare(engine.png(), png, path + " " + name + " sensor");
    }
  }
}

for (const path of files) {
  const folder = mkdtempSync(join(tmpdir(), "moondng-"));
  try {
    if (samples) {
      checkSamples(path, folder);
      continue;
    }
    if (reject) {
      const dng = read(path);
      const reason = dng.readUInt16BE(0) === 0xffd8 ? /invalid TIFF byte order/ : /SOF3/;
      for (const [cmd, ...args] of [native, wasm]) {
        const result = spawnSync(cmd, [...args, "info", path], {encoding: "utf8"});
        assert.equal(result.status, 1);
        assert.equal(result.stdout, "");
        assert.match(result.stderr, reason);
      }
      for (const engine of Object.values(engines)) {
        assert.throws(() => engine.load(dng), reason);
        assert.equal(engine.raw().length, 0);
      }
      console.log(path + ": rejected on native, wasm, wasm-gc, js");
      continue;
    }
    if (metadata) {
      checkMetadata(path, folder);
      continue;
    }
    if (auxiliary) {
      checkAuxiliary(path, folder);
      continue;
    }
    // regress.py has already produced both native files for this photo.
    const expected = nativeReference
      ? {raw: read(process.argv[3]), color: read(process.argv[4])}
      : run(native, path, folder);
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
      for (const key of ["compatibility", "samples_per_pixel", "color_planes", "bayer", "cfa_layout", "cfa_repeat_dim",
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
        const warped = info.opcode_lists.slice(0, 2).some(list =>
          list.some(op => op.applied && [1, 2, 14].includes(op.id)));
        assert.equal(site.channel, warped ? -1 : meta.cfa_pattern[phase], name + " CFA probe " + path);
        if (bayer && !warped) assert.equal("RGB"[site.channel], meta.bayer[phase], name + " Bayer phase " + path);
      }
      const ppm = Buffer.concat([Buffer.from(`P6\n${width} ${height}\n255\n`), pixels]);
      compare(ppm, expected.color, name + " RGB");
    }
    if (advanced) {
      if (hash("sha256", dng) === "006bb472cf71157b1c2562263d9306714acb284a7adaab9e9fda6b231c0077c9") {
        for (const engine of Object.values(engines)) checkDraftEdge(engine);
        console.log(path + ": Nexus 5X draft matches the linear-light average");
      }
      edited(path, folder, engines, info, bayer);
    }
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
