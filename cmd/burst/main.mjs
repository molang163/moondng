// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

import {readFileSync, statSync, writeFileSync} from "node:fs";
import {extname} from "node:path";
import {fromModule, loadModule, toModule} from "../bridge.mjs";

function usage() {
  console.error("node cmd/burst/main.mjs --target js|wasm-gc burst OUTPUT.dng|OUTPUT.png|OUTPUT.raw [--bracket] [--reference N] [--exposure EV] INPUT.dng ...");
  process.exit(2);
}

const [flag, target, op, out, ...args] = process.argv.slice(2);
if (flag !== "--target" || !["js", "wasm-gc"].includes(target) || op !== "burst" || !out) usage();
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

try {
  const api = await loadModule(target, "burst");
  const report = () => new TextDecoder().decode(fromModule(api, api.report()));
  const read = path => {
    if (statSync(path).size > 536870912) throw new Error("input exceeds the 512 MiB CLI limit");
    return toModule(api, readFileSync(path));
  };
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
} catch (error) {
  console.error("moondng:", error.message);
  process.exitCode = 1;
}
