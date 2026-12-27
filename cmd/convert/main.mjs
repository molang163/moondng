// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

// Node provides file I/O on the two targets where core/async/fs is absent.
import {closeSync, fstatSync, openSync, readFileSync, readSync, statSync, unlinkSync, writeSync} from "node:fs";
import {loadModule, toModule, fromModule} from "../bridge.mjs";

function usage() {
  console.error("node cmd/convert/main.mjs --target js|wasm-gc convert INPUT.dng OUTPUT.dng [--compression auto|jpeg|deflate|none]");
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

function convert(api, path, output, code) {
  const message = bytes => new TextDecoder().decode(fromModule(api, bytes));
  const size = statSync(path).size;
  if (size > 536870912) throw new Error("convert input exceeds the 512 MiB CLI limit");
  const first = api.begin(toModule(api, readFileSync(path)), code);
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
    const result = Buffer.allocUnsafe(pos);
    for (let i = 0; i < pos;) {
      const n = readSync(fd, result, i, pos - i, i);
      if (!n) throw new Error("short read");
      i += n;
    }
    const error = message(api.verify(toModule(api, result)));
    if (error) throw new Error(error);
    verified = true;
    console.log(`verified ${size} -> ${pos} bytes`);
  } finally {
    try { closeSync(fd); } finally { if (!verified) unlinkSync(output); }
  }
}

const [flag, target, command, source, output, ...args] = process.argv.slice(2);
if (flag !== "--target" || !["js", "wasm-gc"].includes(target) || command !== "convert" || !source || !output) usage();
if (args.length && (args.length !== 2 || args[0] !== "--compression")) usage();
const code = new Map([["auto", 0], ["none", 1], ["jpeg", 7], ["deflate", 8]]).get(args[1] ?? "auto");
if (code === undefined) usage();
try {
  const api = await loadModule(target, "convert");
  convert(api, source, output, code);
} catch (error) {
  console.error("moondng: " + error.message);
  process.exitCode = 1;
}
