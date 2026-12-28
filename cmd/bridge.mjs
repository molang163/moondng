// SPDX-License-Identifier: Apache-2.0
// This product includes DNG technology under license by Adobe.

import {readFileSync} from "node:fs";

// JS exports typed arrays. Wasm-GC keeps array references opaque.
export async function loadModule(target, name) {
  const root = new URL(`../_build/${target}/release/build/cmd/${name}/`, import.meta.url);
  if (target === "js") return import(new URL(name + ".js", root));
  if (target !== "wasm-gc") throw new Error("expected js or wasm-gc");
  const binary = readFileSync(new URL(name + ".wasm", root));
  return (await WebAssembly.instantiate(binary)).instance.exports;
}

export function toModule(api, bytes) {
  if (api.allocate(0) instanceof Uint8Array) return bytes;
  const data = api.allocate(bytes.length);
  for (let i = 0; i < bytes.length; i += 4) {
    const word = bytes[i] | bytes[i + 1] << 8 | bytes[i + 2] << 16 | bytes[i + 3] << 24;
    api.put32(data, i, word);
  }
  return data;
}

export function fromModule(api, data, offset = 0, length = api.length(data) - offset) {
  if (data instanceof Uint8Array) return data.subarray(offset, offset + length);
  const out = Buffer.allocUnsafe((length + 3) & ~3);
  for (let i = 0; i < length; i += 4) out.writeInt32LE(api.get32(data, offset + i), i);
  return out.subarray(0, length);
}
