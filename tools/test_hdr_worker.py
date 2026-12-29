#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Export the sample on two offline studio workers and read it back with libultrahdr."""
import argparse
import base64
from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np
from PIL import Image, ImageChops
from playwright.sync_api import sync_playwright

from verify_ultra_hdr import decode, gain_range, independent_metadata, metadata_variants

ROOT = Path(__file__).resolve().parents[1]
EXPORT = """
async input => {
  const [script, wasm, file] = input.files;
  const url = URL.createObjectURL(new Blob([script], {type: "text/javascript"}));
  const module = await WebAssembly.compile(await wasm.arrayBuffer());
  function hand() {
    const worker = new Worker(url);
    return (kind, args = {}) => new Promise((resolve, reject) => {
      worker.onerror = e => reject(Error(e.message));
      worker.onmessage = ({data}) => data.error ? reject(Error(data.error)) : resolve(data);
      worker.postMessage({kind, id: 1, ...args}, [args.buffer, args.linear].filter(Boolean));
    });
  }
  async function expectError(promise, message) {
    try { await promise; } catch (e) {
      if (e.message.includes(message)) return;
      throw e;
    }
    throw Error("expected rejection: " + message);
  }
  const source = hand(), replica = hand(), hands = [source, replica];
  for (const ask of hands) await ask("start", {module});
  const {info, blocks} = await source("open", {file, pixels: true});
  await replica("open", {file, pixels: false});
  for (let index = 0; index < blocks; index++)
    await source("decode", {file, index, keep: true, send: false});
  const {width, height} = JSON.parse(info), strip = 128;
  async function tile(y, height, step, ultraHdr = false) {
    const rect = {x: 0, y, width, height};
    const {parts} = await source("tile", {...rect, step, ahd: step === 1, parts: [rect], ultraHdr});
    return parts[0];
  }
  for (const ask of hands) await ask("scene", {slot: 0, ...await tile(0, height, 4)});
  const start = (ask, options) => ask("output", {request: JSON.stringify({
    format: "ultra-hdr", width, height, quality: 92, strip, edits: {exposure: 1}, ...options
  })});
  await expectError(start(source, {gain_map_scale: 3}), "gain map scale");
  await expectError(start(source, {headroom: 1}), "headroom");
  await expectError(start(source, {rgb_gain_map: 1}), "rgb_gain_map");
  await start(replica, {});
  const detail = {slot: 1, ...await tile(0, strip, 1)};
  await expectError(replica("scene", {...detail, buffer: detail.buffer.slice(0),
                                       linear: new ArrayBuffer(1)}), "invalid linear tile");
  await replica("scene", detail);
  const request = JSON.stringify({x: 0, y: 0, width, height: strip, slot: 1, cache: 1, scale: 1});
  await expectError(replica("strip", {index: 0, request}), "missing linear tile");
  async function photo(options, scale) {
    const [{buffer: header}] = await Promise.all(hands.map(ask => start(ask, options)));
    const scans = [], gains = [];
    // Alternate local RAW decoding and remote tiles, with the partial strip first.
    for (let index = Math.ceil(height/strip)-1; index >= 0; index--) {
      const ask = hands[index % 2], y = index * strip, rows = Math.min(strip, height-y);
      const rect = {x: 0, y, width, height: rows, slot: 1, cache: 1, scale: 1};
      if (ask === source)
        Object.assign(rect, {raw_x: 0, raw_y: y, raw_width: width, raw_height: rows, raw_step: 1});
      else
        await ask("scene", {slot: 1, ...await tile(y, rows, 1, !!scale)});
      const part = await ask("strip", {index, request: JSON.stringify(rect)});
      scans[index] = part.buffer;
      if (scale) {
        if (part.gain.byteLength !== Math.ceil(width/scale)*Math.ceil(rows/scale))
          throw Error("incorrect gain strip length");
        gains[index] = part.gain;
      } else if (part.gain) throw Error("stale gain on ordinary JPEG");
    }
    let output = [header, ...scans];
    if (scale) {
      if (header.byteLength) throw Error("premature header");
      const scanSize = scans.reduce((n, bytes) => n + bytes.byteLength, 0);
      const buffer = await new Blob(gains).arrayBuffer();
      await expectError(replica("finish", {scanSize, buffer: buffer.slice(1)}), "gain map size");
      const empty = !new Uint8Array(buffer).some(Boolean);
      if (empty) {
        await expectError(replica("finish", {scanSize: 0, buffer: buffer.slice(0)}), "scan size");
        const last = new Uint8Array(buffer.slice(0));
        last[last.length-1] = 1;
        const kept = await replica("finish", {scanSize, buffer: last.buffer});
        if (!kept.gain.byteLength) throw Error("lost the only gain code in the last band");
      }
      const both = await replica("finish", {scanSize, buffer});
      if (!(both.gain instanceof ArrayBuffer) || (both.gain.byteLength === 0) !== empty)
        throw Error("incorrect secondary JPEG for gain codes");
      output = [both.buffer, ...scans, both.gain];
    } else {
      await expectError(source("finish", {scanSize: 1, buffer: new ArrayBuffer(0)}), "no Ultra HDR");
    }
    const jpeg = new Blob(output, {type: "image/jpeg"});
    const bitmap = await createImageBitmap(jpeg);
    if (bitmap.width !== width || bitmap.height !== height) throw Error("bad JPEG size");
    bitmap.close();
    const reader = new FileReader();
    reader.readAsDataURL(jpeg);
    return new Promise(resolve => reader.onload = () => resolve(reader.result.split(",")[1]));
  }
  const hdr = await photo({}, 4);
  const rgb = await photo({rgb_gain_map: true}, 4);
  const plain = await photo({format: "jpg"});
  const custom = {headroom: 3.5, gain_map_scale: 2, quality: 85};
  const scaled = await photo(custom, 2);
  const dim = {quality: 85, edits: {exposure: -5}};
  const dark = await photo({...custom, ...dim}, 2);
  if (dark !== await photo({...dim, format: "jpg"})) throw Error("empty gain changed the JPEG");
  return {hdr, rgb, plain, dark, scaled};
}
"""

# Ask Chromium to draw each JPEG itself. Its default canvas has zero stops
# above SDR white, even when the display advertises a high dynamic range.
CANVAS = """
async photos => {
  const peaks = {};
  let fallback;
  for (const name of ["plain", "hdr", "rgb", "dark"]) {
    const bright = name === "hdr" || name === "rgb";
    const img = new Image();
    img.src = "data:image/jpeg;base64," + photos[name];
    await img.decode();
    const canvas = document.createElement("canvas");
    canvas.width = img.width;
    canvas.height = img.height;
    const ctx = canvas.getContext("2d", {colorType: "float16", willReadFrequently: true});
    if (!("globalHDRHeadroom" in ctx)) throw Error("canvas HDR headroom is unavailable");
    let base;
    peaks[name] = [];
    for (const stops of [0, 1, 2]) {
      ctx.globalHDRHeadroom = stops;
      ctx.drawImage(img, 0, 0);
      const rgb = ctx.getImageData(0, 0, img.width, img.height, {pixelFormat: "rgba-float16"}).data;
      if (!(rgb instanceof Float16Array)) throw Error("expected float16 canvas pixels");
      if (stops === 0) base = rgb;
      if (name === "plain" && stops === 0) fallback = rgb;
      let peak = 0;
      for (let i = 0; i < rgb.length; i++) {
        if (i % 4 === 3) continue;
        if (bright && stops === 0 && rgb[i] !== fallback[i])
          throw Error("canvas SDR fallback pixels differ");
        if (!bright && Math.abs(rgb[i] - base[i]) > 0.001)
          throw Error("unexpected canvas gain on " + name);
        peak = Math.max(peak, rgb[i]);
      }
      // The default canvas color space is sRGB, including above 1.0.
      peaks[name].push(peak <= 0.04045 ? peak/12.92 : ((peak + 0.055)/1.055)**2.4);
    }
  }
  for (const [low, mid, high] of [peaks.hdr, peaks.rgb])
    if (!(low <= 1 && mid > 1 && high > mid)) throw Error("missing canvas highlights");
  return peaks;
}
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('decoder', help='compiled tools/uhdr_ref.cpp')
    parser.add_argument('--cli', help='also compare gain bytes with moondng develop --algorithm ahd')
    parser.add_argument('--check-canvas', action='store_true',
                        help='test Chromium experimental float16 canvas at 0, 1 and 2 stops')
    parser.add_argument('--browser', help='Chromium executable')
    parser.add_argument('--engine', type=Path,
                        default=ROOT / '_build/wasm-gc/release/build/studio/engine/engine.wasm')
    args = parser.parse_args()
    flags = ['--disable-gpu']
    if args.check_canvas:
        flags.append('--enable-blink-features=CanvasGlobalHDRHeadroom')
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=args.browser or shutil.which('google-chrome-stable'),
                                     args=flags)
        page = browser.new_page(offline=True)
        page.set_content('<input type="file" multiple>')
        files = page.locator('input')
        files.set_input_files([ROOT / 'studio/worker.js', args.engine, ROOT / 'examples/7280.dng'])
        result = files.evaluate(EXPORT)
        if args.check_canvas:
            peaks = page.evaluate(CANVAS, result)
            print(f'Chromium {browser.version} linear RGB peaks at 0/1/2 stops: {peaks}')
            variants = {name: dict(metadata_variants(base64.b64decode(result[name])))
                        for name in ('hdr', 'rgb')}
            for keep in ('xmp', 'iso'):
                photos = result.copy()
                for name, files in variants.items():
                    photos[name] = base64.b64encode(files[keep]).decode('ascii')
                if page.evaluate(CANVAS, photos) != peaks:
                    raise ValueError(f'{keep} alone changed the canvas peaks')
                print(f'{keep} alone reproduced the same peaks on both gain map formats')
        browser.close()
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        for name, b64 in result.items():
            (root / f'{name}.jpg').write_bytes(base64.b64decode(b64))
        with Image.open(root / 'plain.jpg') as plain, Image.open(root / 'hdr.jpg') as hdr:
            if not plain.getexif() or plain.getexif() != hdr.getexif():
                raise ValueError('missing or changed Exif')
            if ImageChops.difference(plain, hdr).getbbox():
                raise ValueError('SDR fallback pixels differ')
        with Image.open(root / 'dark.jpg') as dark:
            if not dark.getexif() or b'MPF\0' in (root / 'dark.jpg').read_bytes():
                raise ValueError('expected ordinary JPEG with Exif for an empty gain map')
        for name, scale, headroom in [('hdr', 4, 4.), ('rgb', 4, 4.), ('scaled', 2, 3.5)]:
            jpeg = root / f'{name}.jpg'
            meta = decode(args.decoder, jpeg, root / 'full')
            independent_metadata(args.decoder, jpeg.read_bytes(), root)
            if not np.isclose(meta['hdr_capacity_max'], headroom):
                raise ValueError('incorrect display boost')
            with Image.open(root / 'full.gain.jpg') as gain:
                if gain.size != (1920//scale, 1080//scale):
                    raise ValueError('incorrect gain map')
                codes = gain_range(gain, name == 'rgb')
            if name == 'hdr':
                gray_result = (root / 'full.rgba16f').read_bytes()
            if name == 'rgb' and (root / 'full.rgba16f').read_bytes() != gray_result:
                raise ValueError('RGB encoding changed the decoded linear image')
            peak = np.fromfile(root / 'full.rgba16f', '<f2').reshape(-1, 4)[:, :3].max()
            if codes[1] == 0 or peak <= 1:
                raise ValueError(f'unexpected highlights for {name}')
            if (args.check_canvas and name in peaks and
                    not np.isclose(peaks[name][-1], float(peak), rtol=0.03)):
                raise ValueError('canvas highlight peak differs from libultrahdr by more than 3%')
            if name == 'hdr' and args.cli:
                reference = root / 'cli.jpg'
                subprocess.run([args.cli, 'develop', ROOT / 'examples/7280.dng', reference,
                                '--algorithm', 'ahd', '--exposure', '1', '--ultra-hdr'], check=True)
                decode(args.decoder, reference, root / 'cli')
                if (root / 'cli.gain.jpg').read_bytes() != (root / 'full.gain.jpg').read_bytes():
                    raise ValueError('worker gain map differs from CLI float development')
            print(f'{name} {jpeg.stat().st_size} bytes, gain {codes}, linear RGB peak {peak:.4f}')


if __name__ == '__main__':
    main()
