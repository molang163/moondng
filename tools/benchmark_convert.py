#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Measure a verified lossy DNG copy in desktop Chrome using the Wasm-GC CLI.

Build cmd/convert --target wasm-gc --release first. Requires Playwright.
No server, network requests or output file. Timings include file input and
host copies in both directions. Module loading and final SHA-256 are excluded.
"""
import argparse
import json
from pathlib import Path
from statistics import median
from tempfile import TemporaryDirectory

from playwright.sync_api import sync_playwright


RUN = """
async distance => {
  const api = window.converter;
  function into(bytes) {
    const data = api.allocate(bytes.length);
    for (let i = 0; i < bytes.length; i += 4) {
      api.put32(data, i, bytes[i] | bytes[i+1]<<8 | bytes[i+2]<<16 | bytes[i+3]<<24);
    }
    return data;
  }
  function copy(bytes, target, offset) {
    const n = api.length(bytes), end = n & ~3;
    for (let i = 0; i < end; i += 4) target.setInt32(offset+i, api.get32(bytes, i), true);
    for (let i = end; i < n; ++i) target.setUint8(offset+i, api.get32(bytes, i));
    return offset + n;
  }
  function fail() {
    const b = api.error(), data = new Uint8Array(api.length(b));
    copy(b, new DataView(data.buffer), 0);
    throw new Error(new TextDecoder().decode(data));
  }

  const start = performance.now();
  const input = new Uint8Array(await document.querySelector("#photo").files[0].arrayBuffer());
  const size = api.begin(into(input), -1, api.allocate(0), distance);
  if (size < 0) fail();
  const chunks = [];
  for (;;) {
    const count = api.step();
    if (count === -2) break;
    if (count < 0) fail();
    for (let i = 0; i < count; ++i) chunks.push(api.chunk(i));
  }
  const header = api.finish();
  if (api.length(header) !== size) fail();
  const file = new Uint8Array(size + chunks.reduce((n, b) => n + api.length(b), 0));
  const dst = new DataView(file.buffer);
  let pos = copy(header, dst, 0);
  for (const b of chunks) pos = copy(b, dst, pos);
  chunks.length = 0;
  const encoded = performance.now();

  let count = api.startVerify(header, file.length);
  while (count >= 0) {
    const offset = api.readOffset();
    count = api.verify(into(file.subarray(offset, offset + count)));
  }
  if (count !== -2) fail();
  const end = performance.now();
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", file));
  return {input:input.length, output:file.length, encode_ms:encoded-start,
          verify_ms:end-encoded, total_ms:end-start,
          sha256:Array.from(digest, b => b.toString(16).padStart(2, "0")).join("")};
}
"""


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("photo", type=Path)
    p.add_argument("--distance", type=float, required=True)
    p.add_argument("--wasm", type=Path, default=Path("_build/wasm-gc/release/build/cmd/convert/convert.wasm"))
    p.add_argument("--before", type=Path, help="alternate with an earlier build")
    p.add_argument("--chrome", help="path to Google Chrome")
    p.add_argument("--rounds", type=int, default=5)
    args = p.parse_args()
    if not 0.1 <= args.distance <= 3 or args.rounds < 1:
        p.error("expected distance in [0.1, 3] and a positive number of rounds")
    with sync_playwright() as pw, TemporaryDirectory() as folder:
        browser = pw.chromium.launch(
            channel=None if args.chrome else "chrome", executable_path=args.chrome,
            args=["--disable-gpu", "--disable-background-networking", "--disable-extensions"],
        )
        html = Path(folder) / "run.html"
        html.write_text('<input type=file id=wasm><input type=file id=photo>')
        print(json.dumps(dict(chrome=browser.version, source=args.photo.name, distance=args.distance)))
        runs = {}
        for wasm in (args.before, args.wasm):
            if wasm is None:
                continue
            page = browser.new_page(offline=True)
            page.goto(html.as_uri())
            page.locator("#wasm").set_input_files(wasm.resolve())
            page.evaluate("""async () => {
              const bytes = await document.querySelector("#wasm").files[0].arrayBuffer();
              window.converter = (await WebAssembly.instantiate(bytes)).instance.exports;
            }""")
            page.locator("#photo").set_input_files(args.photo.resolve())
            runs[wasm] = (page, [])
        for n in range(args.rounds):
            for wasm in list(runs)[::1 if n % 2 == 0 else -1]:
                page, rows = runs[wasm]
                row = page.evaluate(RUN, args.distance)
                if rows and row["sha256"] != rows[0]["sha256"]:
                    raise ValueError(f"inconsistent output for {wasm}")
                rows.append(row)
                print(json.dumps(dict(wasm=str(wasm), run=n+1, **row)), flush=True)
        browser.close()
        for wasm, (_, rows) in runs.items():
            times = {k: round(median(r[k] for r in rows), 2)
                     for k in ("encode_ms", "verify_ms", "total_ms")}
            print(json.dumps(dict(wasm=str(wasm), median=times)))


if __name__ == "__main__":
    main()
