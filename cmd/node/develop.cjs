#!/usr/bin/env node
// SPDX-License-Identifier: Apache-2.0
// File I/O for the targets without moonbitlang/core/async/fs.
const fs = require("node:fs");
const path = require("node:path");
const {save} = require("../save.cjs");

function develop(target, file, args) {
  const dir = path.join(__dirname, "../../_build", target, "release/build/cmd/node");
  let api, render;
  if (target === "js") {
    api = require(path.join(dir, "node.js"));
    render = input => api.develop(args, input);
  } else {
    const module = new WebAssembly.Module(fs.readFileSync(path.join(dir, "node.wasm")));
    api = new WebAssembly.Instance(module).exports;
    const command = Buffer.from(args.join("\0"));
    render = input => {
      const size = command.length + input.length;
      const extra = size - api.memory.buffer.byteLength;
      if (extra > 0) api.memory.grow(Math.ceil(extra / 65536));
      const view = new Uint8Array(api.memory.buffer);
      view.set(command);
      view.set(input, command.length);
      const length = api.develop(command.length, input.length);
      if (length < 0) throw Error("not enough memory to export the image");
      return new Uint8Array(api.memory.buffer, 0, length);
    };
  }

  function run(input) {
    const bytes = render(input);
    if (api.status()) {
      process.exitCode = api.status();
      throw Error(new TextDecoder().decode(bytes));
    }
    return bytes;
  }

  // Validate the command with the same parser as the native CLI before I/O.
  run(Buffer.alloc(0));
  if (fs.statSync(file).size > 512 * 1024 * 1024)
    throw Error("input exceeds the 512 MiB Node CLI limit");
  const input = fs.readFileSync(file);
  if (!input.length) throw Error("empty DNG input");
  return run(input);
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
    const data = develop(target, input, [output, ...options]);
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
