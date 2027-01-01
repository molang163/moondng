// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

import {existsSync, readFileSync, statSync} from "node:fs";
import {basename, extname} from "node:path";
import {save} from "../save.cjs";
import {fromModule, loadModule, toModule} from "../bridge.mjs";

function usage(reason) {
  if (reason) console.error("moondng:", reason);
  console.error("node cmd/burst/main.mjs --target js|wasm-gc burst INPUT.dng ... OUTPUT.dng|OUTPUT.png|OUTPUT.raw [--bracket] [--reference FILE] [--exposure -16..16]");
  console.error("node cmd/burst/main.mjs --target js|wasm-gc denoise INPUT.dng OUTPUT.dng [--strength 0..1]");
  process.exit(2);
}

const [flag, target, op, ...argv] = process.argv.slice(2);
if (flag !== "--target" || !["js", "wasm-gc"].includes(target)) usage();

function number(option, value, low, high) {
  const n = Number(value);
  if (!/^[+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$/.test(value) || !(n >= low && n <= high))
    usage(option + " needs a value in [" + low + ", " + high + "]");
  return n;
}

function burst(api, read, report) {
  let selected, exposure, bracket = false;
  const files = [];
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--bracket") {
      if (bracket) usage();
      bracket = true;
    } else if (arg === "--reference") {
      if (selected !== undefined) usage();
      selected = argv[++i];
      if (!selected || selected.startsWith("--")) usage();
    } else if (arg === "--exposure") {
      if (exposure !== undefined) usage();
      exposure = number(arg, argv[++i], -16, 16);
    } else if (arg.startsWith("--")) usage();
    else files.push(arg);
  }
  const out = files.pop();
  if (!out || !files.length || files.length > 15) usage();
  const format = [".raw", ".png", ".dng"].indexOf(extname(out).toLowerCase());
  if (format < 0 || (format !== 1 && exposure !== undefined)) usage();
  let reference = -1;
  if (selected !== undefined) {
    const matches = path => path === selected || basename(path) === selected;
    reference = files.findIndex(matches);
    if (reference < 0 || reference !== files.findLastIndex(matches)) usage();
  }
  if (existsSync(out)) {
    throw new Error("output '" + out + "' already exists, put a new output path after the input files");
  }
  const encoder = new TextEncoder();
  for (const path of files) {
    if (!api.add_frame(read(path), toModule(api, encoder.encode(path)))) throw new Error(report());
  }
  const index = api.prepare(reference, bracket);
  if (index < 0) throw new Error(report());
  const source = format === 2 ? read(files[index]) : api.allocate(0);
  const result = fromModule(api, api.render(format, source, exposure ?? 0));
  if (!result.length) throw new Error(report());
  save(out, result);
  const info = JSON.parse(report());
  info.reference = basename(files[index]);
  console.log(JSON.stringify(info));
}

function denoiseArgs() {
  const [input, out, ...options] = argv;
  if (!input || !out || extname(out).toLowerCase() !== ".dng") usage();
  if (options.length && (options[0] !== "--strength" || options.length > 2)) usage();
  const strength = options.length ? number("--strength", options[1], 0, 1) : 1;
  return {input, out, strength};
}

try {
  const job = op === "denoise" ? denoiseArgs() : null;
  const api = await loadModule(target, "burst");
  const report = () => new TextDecoder().decode(fromModule(api, api.report()));
  const read = path => {
    if (statSync(path).size > 536870912) throw new Error("input exceeds the 512 MiB CLI limit");
    return toModule(api, readFileSync(path));
  };
  if (op === "burst") burst(api, read, report);
  else if (job) {
    const result = fromModule(api, api.denoise(read(job.input), job.strength));
    if (!result.length) throw new Error(report());
    save(job.out, result);
  } else usage();
} catch (error) {
  console.error("moondng:", error.message);
  process.exitCode = 1;
}
