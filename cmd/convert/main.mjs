// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

// Node provides file I/O on the two targets where core/async/fs is absent.
import {closeSync, fstatSync, openSync, readFileSync, readSync, statSync, unlinkSync, writeSync} from "node:fs";
import {loadModule, toModule, fromModule} from "../bridge.mjs";

function usage() {
  console.error("node cmd/convert/main.mjs --target js|wasm-gc convert INPUT.dng OUTPUT.dng [--compression auto|jpeg|jxl|deflate|none] [--edits FILE.json]");
  console.error("node cmd/convert/main.mjs --target js|wasm-gc edits INPUT.dng");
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

function readRange(fd, position, length) {
  const data = Buffer.allocUnsafe(length);
  for (let i = 0; i < length;) {
    const n = readSync(fd, data, i, length - i, position + i);
    if (!n) throw new Error("short read");
    i += n;
  }
  return data;
}

function convert(api, path, output, code, recipe) {
  const message = bytes => new TextDecoder().decode(fromModule(api, bytes));
  const edits = recipe ? readInput(recipe) : Buffer.alloc(0);
  if (recipe && !edits.length) throw new Error("empty edit recipe");
  const input = readInput(path);
  const size = input.length;
  const first = api.begin(toModule(api, input), code, toModule(api, edits));
  if (first < 0) throw new Error(message(api.error()));
  const fd = openSync(output, "wx+");
  let verified = false;
  try {
    let pos = first;
    for (;;) {
      const count = api.step();
      if (count === -2) break;
      if (count < 0) throw new Error(message(api.error()));
      for (let i = 0; i < count; ++i) pos = write(fd, fromModule(api, api.chunk(i)), pos);
    }
    const header = fromModule(api, api.finish());
    if (!header.length) throw new Error(message(api.error()));
    if (header.length !== first || pos > 0x7fffffff) throw new Error("converted image exceeds the CLI verification limit");
    write(fd, header, 0);
    if (fstatSync(fd).size !== pos) throw new Error("output size mismatch");
    let count = api.verify(toModule(api, readRange(fd, 0, first)), pos);
    while (count >= 0) {
      const band = readRange(fd, api.readOffset(), count);
      count = api.verify(toModule(api, band), 0);
    }
    if (count !== -2) throw new Error(message(api.error()));
    verified = true;
    console.log(`verified ${size} -> ${pos} bytes`);
  } finally {
    try { closeSync(fd); } finally { if (!verified) unlinkSync(output); }
  }
}

const [flag, target, command, source, output, ...args] = process.argv.slice(2);
if (flag !== "--target" || !["js", "wasm-gc"].includes(target) || !source) usage();
if (command === "edits" ? output !== undefined : command !== "convert" || !output) usage();
const options = new Map();
for (let i = 0; i < args.length; i += 2) {
  const key = args[i];
  if (!["--edits", "--compression"].includes(key) || options.has(key) || !args[i + 1]) usage();
  options.set(key, args[i + 1]);
}
const code = new Map([["auto", 0], ["none", 1], ["jpeg", 7], ["jxl", 52546], ["deflate", 8]]).get(options.get("--compression") ?? "auto");
if (code === undefined) usage();
try {
  const api = await loadModule(target, "convert");
  if (command === "edits") {
    const data = fromModule(api, api.readEdits(toModule(api, readInput(source))));
    if (!data.length) throw new Error(new TextDecoder().decode(fromModule(api, api.error())));
    console.log(new TextDecoder().decode(data));
  } else {
    convert(api, source, output, code, options.get("--edits"));
  }
} catch (error) {
  console.error("moondng: " + error.message);
  process.exitCode = 1;
}
