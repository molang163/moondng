// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

import {readFileSync, statSync, writeFileSync} from "node:fs";
import {extname} from "node:path";
import {fromModule, loadModule, toModule} from "../bridge.mjs";

function usage() {
  console.error("node cmd/burst/main.mjs --target js|wasm-gc burst OUTPUT.dng|OUTPUT.png|OUTPUT.raw [--bracket] [--reference N] [--exposure EV] INPUT.dng ...");
  console.error("node cmd/burst/main.mjs --target js|wasm-gc denoise INPUT.dng OUTPUT.dng [--strength 0..1]");
  process.exit(2);
}

const [flag, target, op, ...argv] = process.argv.slice(2);
if (flag !== "--target" || !["js", "wasm-gc"].includes(target)) usage();

function burst(api, read, report) {
  const [out, ...args] = argv;
  if (!out) usage();
  const format = [".raw", ".png", ".dng"].indexOf(extname(out).toLowerCase());
  let reference = -1, exposure = 0, bracket = false;
  const files = [];
  for (let i = 0; i < args.length; i++) {
    if (args[i] === "--bracket") {
      bracket = true;
    } else if (args[i] === "--reference") {
      reference = Number(args[++i]);
      if (!Number.isInteger(reference) || reference < 0) usage();
    } else if (args[i] === "--exposure") {
      exposure = Number(args[++i]);
      if (format !== 1 || !Number.isFinite(exposure)) usage();
    } else if (args[i].startsWith("--")) usage();
    else files.push(args[i]);
  }
  if (format < 0 || !files.length || files.length > 15 || reference >= files.length) usage();
  for (const path of files) {
    if (!api.add_frame(read(path))) throw new Error(report());
  }
  const index = api.prepare(reference, bracket);
  if (index < 0) throw new Error(report());
  const source = format === 2 ? read(files[index]) : api.allocate(0);
  const result = fromModule(api, api.render(format, source, exposure));
  if (!result.length) throw new Error(report());
  writeFileSync(out, result, {flag: "wx"});
  console.log(report());
}

function denoise(api, read, report) {
  const [input, out, ...options] = argv;
  if (!input || !out || extname(out).toLowerCase() !== ".dng") usage();
  if (options.length && (options.length !== 2 || options[0] !== "--strength" || !options[1].trim())) usage();
  const strength = options.length ? Number(options[1]) : 1;
  if (!Number.isFinite(strength) || strength < 0 || strength > 1) usage();
  const result = fromModule(api, api.denoise(read(input), strength));
  if (!result.length) throw new Error(report());
  writeFileSync(out, result, {flag: "wx"});
}

try {
  const api = await loadModule(target, "burst");
  const report = () => new TextDecoder().decode(fromModule(api, api.report()));
  const read = path => {
    if (statSync(path).size > 536870912) throw new Error("input exceeds the 512 MiB CLI limit");
    return toModule(api, readFileSync(path));
  };
  if (op === "burst") burst(api, read, report);
  else if (op === "denoise") denoise(api, read, report);
  else usage();
} catch (error) {
  console.error("moondng:", error.message);
  process.exitCode = 1;
}
