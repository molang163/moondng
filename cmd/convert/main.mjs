// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

// Node provides file I/O on the two targets where core/async/fs is absent.
import {fstatSync, readFileSync, readSync, statSync, writeSync} from "node:fs";
import {loadModule, toModule, fromModule} from "../bridge.mjs";
import {withOutput} from "../save.cjs";

function usage(reason) {
  if (reason) console.error("moondng: " + reason);
  console.error("node cmd/convert/main.mjs --target js|wasm-gc convert INPUT.dng OUTPUT.dng [--compression auto|jpeg|jxl|deflate|none | --lossy [--distance N]] [--recipe FILE.json]");
  console.error("auto keeps compressed images where possible. jpeg and jxl re-encode losslessly.");
  console.error("--lossy uses auto for known lossy images. Otherwise it uses Bayer/gray at 0.2 or RGB at 0.5 only if smaller than auto. Unsupported layouts use auto. --distance 0.1..3 forces lossy encoding.");
  console.error("node cmd/convert/main.mjs --target js|wasm-gc recipe INPUT.dng");
  process.exit(2);
}

function write(fd, data, position) {
  for (let i = 0; i < data.length;) {
    const n = writeSync(fd, data, i, data.length - i, position + i);
    if (!n) throw new Error("short write");
    i += n;
  }
  return position + data.length;
}

function readInput(path) {
  if (statSync(path).size > 536870912) throw new Error("input exceeds the 512 MiB CLI limit");
  return readFileSync(path);
}

function readInto(fd, position, data) {
  for (let i = 0; i < data.length;) {
    const n = readSync(fd, data, i, data.length - i, position + i);
    if (!n) throw new Error("short read");
    i += n;
  }
  return data;
}

function convert(api, path, output, code, recipe, distance) {
  const message = bytes => new TextDecoder().decode(fromModule(api, bytes));
  const edits = recipe ? readInput(recipe) : Buffer.alloc(0);
  if (recipe && !edits.length) usage("empty edit recipe");
  const input = readInput(path);
  const size = input.length;
  let first = api.begin(toModule(api, input), code, toModule(api, edits), distance);
  if (first === -2) usage("invalid recipe '" + recipe + "': " + message(api.error()));
  if (first < 0) throw new Error(message(api.error()));
  const chosen = api.lossyDistance();
  const kept = api.keptOriginal();
  const unavailable = api.lossyUnavailable();
  const rebuilt = api.previewRebuilt();
  let fallback = false;
  const attempt = fd => {
    let pos = first;
    for (;;) {
      const count = api.step();
      if (count === -2) break;
      if (count < 0) throw new Error(message(api.error()));
      for (let i = 0; i < count; ++i) pos = write(fd, fromModule(api, api.chunk(i)), pos);
    }
    const next = api.smallerLossless();
    if (next < 0) throw new Error(message(api.error()));
    if (next) {
      first = next;
      fallback = true;
      return null;
    }
    const header = api.finish();
    if (!api.length(header)) throw new Error(message(api.error()));
    if (api.length(header) !== first || pos > 0x7fffffff) throw new Error("converted image exceeds the CLI verification limit");
    // Keep large previews in the module. Transfer and verify one block at a time.
    const scratch = Buffer.allocUnsafe(Math.min(first, 1024 * 1024));
    for (let offset = 0; offset < first; offset += scratch.length) {
      const n = Math.min(first - offset, scratch.length);
      const part = fromModule(api, header, offset, n);
      write(fd, part, offset);
      const disk = readInto(fd, offset, scratch.subarray(0, n));
      if (!disk.equals(part)) throw new Error("DNG header mismatch in block at byte " + offset);
    }
    if (fstatSync(fd).size !== pos) throw new Error("output size mismatch");
    let count = api.startVerify(header, pos);
    while (count >= 0) {
      const band = readInto(fd, api.readOffset(), Buffer.allocUnsafe(count));
      count = api.verify(toModule(api, band));
    }
    if (count !== -2) throw new Error(message(api.error()));
    return pos;
  };
  let written;
  do {
    written = withOutput(output, attempt, size => size !== null);
  } while (written === null);
  if (written * 20 > size * 21) console.error("moondng: output is more than 5% larger than the input");
  if (rebuilt) console.error("moondng: unreadable camera preview, rebuilt from RAW");
  if (unavailable) console.error("moondng: this photo cannot use lossy compression, saved losslessly");
  else if (fallback) console.log("lossless is smaller here, verified decoding and digest");
  else if (kept) console.log("kept original compressed image");
  else if (chosen) console.log("lossy JPEG XL distance " + chosen + ", verified decoding and digest");
  console.log(`verified ${size} -> ${written} bytes`);
}

const [flag, target, command, source, output, ...args] = process.argv.slice(2);
if (flag !== "--target" || !["js", "wasm-gc"].includes(target) || !source) usage();
if (command === "recipe" ? output !== undefined : command !== "convert" || !output || output.startsWith("--")) usage();
const options = new Map();
for (let i = 0; i < args.length; ++i) {
  const key = args[i];
  if (options.has(key)) usage();
  if (key === "--lossy") {
    options.set(key, true);
  } else {
    if (!["--recipe", "--compression", "--distance"].includes(key) || !args[i + 1] || args[i + 1].startsWith("--")) usage();
    options.set(key, args[++i]);
  }
}
const value = options.get("--distance");
const distance = Number(value ?? "0");
const lossy = options.has("--lossy") || value !== undefined;
if (lossy && options.has("--compression")) usage();
if (value !== undefined && (!/^[+]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$/.test(value) || !(distance >= 0.1 && distance <= 3)))
  usage("--distance needs a value in [0.1, 3]");
const code = lossy ? (value === undefined ? -2 : -1)
  : new Map([["auto", 0], ["none", 1], ["jpeg", 7], ["jxl", 52546], ["deflate", 8]]).get(options.get("--compression") ?? "auto");
if (code === undefined) usage();
process.stdout.on("error", error => {
  console.error("moondng: cannot write standard output: " + error.message);
  process.exitCode = 1;
});
try {
  const api = await loadModule(target, "convert");
  if (command === "recipe") {
    const data = fromModule(api, api.readRecipe(toModule(api, readInput(source))));
    if (!data.length) throw new Error(new TextDecoder().decode(fromModule(api, api.error())));
    console.log(new TextDecoder().decode(data));
  } else {
    convert(api, source, output, code, options.get("--recipe"), distance);
  }
} catch (error) {
  const action = command === "convert" ? `converting '${source}' to '${output}': ` : "";
  console.error("moondng: " + action + error.message);
  process.exitCode = 1;
}
