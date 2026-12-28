#!/usr/bin/env node
// SPDX-License-Identifier: Apache-2.0
// File I/O for the targets without moonbitlang/core/async/fs.
const fs = require("node:fs");
const path = require("node:path");
const {randomUUID} = require("node:crypto");

function develop(target, input, args) {
  const dir = path.join(__dirname, "../../_build", target, "release/build/cmd/node");
  let api, bytes;
  if (target === "js") {
    api = require(path.join(dir, "node.js"));
    bytes = api.develop(args, input);
  } else {
    const module = new WebAssembly.Module(fs.readFileSync(path.join(dir, "node.wasm")));
    api = new WebAssembly.Instance(module).exports;
    const command = Buffer.from(args.join("\0"));
    const size = command.length + input.length;
    const extra = size - api.memory.buffer.byteLength;
    if (extra > 0) api.memory.grow(Math.ceil(extra / 65536));
    const view = new Uint8Array(api.memory.buffer);
    view.set(command);
    view.set(input, command.length);
    const length = api.develop(command.length, input.length);
    if (length < 0) throw Error("not enough memory to export the image");
    bytes = new Uint8Array(api.memory.buffer, 0, length);
  }
  if (api.status()) {
    process.exitCode = api.status();
    throw Error(new TextDecoder().decode(bytes));
  }
  return bytes;
}

// Publish the complete file without replacing an existing path, even when
// two processes race. The temporary and final names share a filesystem.
function save(output, data) {
  const tmp = path.join(path.dirname(output), ".moondng-" + randomUUID() + ".tmp");
  const fd = fs.openSync(tmp, "wx");
  try {
    try {
      fs.writeFileSync(fd, data);
    } finally {
      fs.closeSync(fd);
    }
    fs.linkSync(tmp, output);
  } finally {
    fs.unlinkSync(tmp);
  }
}

const [target, input, output, ...options] = process.argv.slice(2);
if (!["js", "wasm-gc"].includes(target) || !input || !output) {
  console.error("usage: node cmd/node/develop.cjs js|wasm-gc INPUT.dng OUTPUT [develop options]");
  process.exitCode = target === "--help" ? 0 : 2;
} else {
  try {
    if (options.includes("--recipe")) {
      if (options.length !== 2 || options[0] !== "--recipe" || !options[1] || options[1].startsWith("--")) {
        process.exitCode = 2;
        throw Error("develop expects --recipe FILE without other options");
      }
      const bytes = fs.readFileSync(options[1]);
      let text;
      try {
        text = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
      } catch {
        process.exitCode = 2;
        throw Error("invalid recipe: expected UTF-8");
      }
      // The Wasm-GC bridge separates arguments using NUL.
      if (text.includes("\0")) {
        process.exitCode = 2;
        throw Error("invalid recipe: unexpected NUL");
      }
      options[1] = text;
    }
    if (fs.statSync(input).size > 512 * 1024 * 1024)
      throw Error("input exceeds the 512 MiB Node CLI limit");
    const data = develop(target, fs.readFileSync(input), [output, ...options]);
    try {
      save(output, data);
    } catch (err) {
      throw Error("cannot write '" + output + "': " + err.message);
    }
  } catch (err) {
    console.error("moondng: " + err.message);
    process.exitCode ||= 1;
  }
}
