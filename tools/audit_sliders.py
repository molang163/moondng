#!/usr/bin/env python3
"""Check Studio's embedded WASM with synthetic LinearRaw data. No browser or downloads.

Run with Node.js 22+ and the verify_render.py environment:
    python3 tools/audit_sliders.py --html studio.html
"""
import argparse
from io import BytesIO
import json
from pathlib import Path
import subprocess

import numpy as np
import tifffile

from render_reference import adapt, locus, rgb_to_xyz, srgb_encode, tangent, xyz


# Equal camera signals after white balance, an identity display curve, and a
# muted red patch to distinguish saturation from an ineffective slider.
WIDTH = 1025
CM = np.diag([.4, 1., .5])
FM = np.array([[.436, .385, .1432], [.222, .717, .061], [.014, .097, .7139]])
NEUTRAL = np.array([.5, 1., .5])
LEVEL = 65534
AMOUNTS = dict(exposure=5, brightness=100, contrast=100, highlights=100,
               shadows=100, whites=100, blacks=100, clarity=100, dehaze=100,
               vibrance=100, saturation=100)


def fixture():
    # Quadratic spacing resolves the shadows even at +5 EV.
    half = np.rint(np.linspace(0, 1, WIDTH)**2 * (LEVEL // 2)).astype('u2')
    pixels = np.tile(half[:, None] * np.array([1, 2, 1], dtype='u2'), (8, 1, 1))
    pixels[-1, :8] = [10000, 14000, 5000]

    def ratios(matrix):
        return tuple(v for n in np.rint(matrix.ravel()*10000).astype(int) for v in (n, 10000))

    tags = [(50706, 'B', 4, (1, 4, 0, 0), False), (50708, 's', 0, 'Slider check', False),
            (50717, 'H', 3, (LEVEL,)*3, False), (50778, 'H', 1, 21, False),
            (50721, '2i', 9, ratios(CM), False), (50964, '2i', 9, ratios(FM), False),
            (50728, '2I', 3, ratios(NEUTRAL), False), (50940, 'f', 4, (0, 0, 1, 1), False)]
    buf = BytesIO()
    tifffile.imwrite(buf, pixels, photometric='rgb', subfiletype=0, metadata=None, extratags=tags)
    buf.seek(0)
    with tifffile.TiffFile(buf, mode='r+') as tif:
        tif.pages[0].tags[262].overwrite(34892)
    return buf.getvalue(), half.astype(float) * 2 / LEVEL


# Use the same file, tile and rendering entry points as studio/worker.js.
# The white sweep needs one pixel. Draft mode reuses the analysis maps,
# which do not contribute to the white-only edits.
ENGINE = r"""
const fs = require('node:fs');
const html = fs.readFileSync(process.argv[1], 'utf8');
const data = html.match(/id="engine-wasm"[^>]*>([^<]+)</);
if (!data) throw Error('expected an offline Studio HTML file with embedded engine-wasm');
const wasm = new WebAssembly.Module(Buffer.from(data[1], 'base64'));
const api = new WebAssembly.Instance(wasm, {studio: {progress() {}}}).exports;
function put(bytes) {
    if (!api.reserve(bytes.length)) throw Error('reserve failed');
    new Uint8Array(api.memory.buffer).set(bytes);
    return bytes.length;
}
const file = fs.readFileSync(0);
api.file(file.length);
api.file_part(0, put(file));
const n = api.open(1, 1, 0);
const {width, height, error} = JSON.parse(Buffer.from(api.memory.buffer, 0, n));
if (error) throw Error(error);
if (!api.tile(0, 0, width, height, 1, 0) || !api.tile_part(0, 0, width, height))
    throw Error('no scene tile');
api.tile_end();
api.scene(0, width, height, 0, 0, 1);
function render(edits, draft) {
    const request = {edits, x: draft ? (width-1)/2 : 0, y: 0, scale: 1, slot: 0, cache: 0,
                     width: draft ? 1 : width, height: draft ? 1 : height, draft: +draft};
    return api.render_rgba(put(Buffer.from(JSON.stringify(request))));
}
const grid = Buffer.alloc(261*301*4);
let i = 0;
for (let temperature = 2000; temperature <= 15000; temperature += 50) {
    for (let tint = -150; tint <= 150; tint++, i += 4) {
        const n = render({temperature, tint}, true);
        if (n === 4) {
            Buffer.from(api.memory.buffer, 0, n).copy(grid, i);
            if (grid[i+3] !== 255) throw Error('expected opaque output');
        }
        else if (n > 0) throw Error('wrong pixel size');
    }
}
process.stdout.write(grid);
for (const edits of JSON.parse(process.argv[2])) {
    const n = render(edits, false);
    if (n !== width*height*4) throw Error('render failed for ' + JSON.stringify(edits));
    process.stdout.write(Buffer.from(new Uint8Array(api.memory.buffer, 0, n)));
}
"""


def check_white(rgba, level):
    # Complex-step tangent, unlike the analytic derivative in temperature.mbt.
    k = np.arange(2000, 15001, 50)[:, None]
    tint = np.arange(-150, 151)[None, :]
    u, v = locus(k)
    du, dv = tangent(k)
    offset = tint / (3000 * np.hypot(du, dv))
    u, v = u + dv*offset, v - du*offset
    x, z = 1.5*u/v, 2/v - 5 - .5*u/v
    neutral = np.stack((x, np.ones_like(x), z), axis=-1) @ CM.T
    valid = (neutral > 0).all(axis=-1)
    np.testing.assert_array_equal(rgba[..., 3], valid*255, err_msg='white acceptance, K x tint')
    white = xyz(.3127, .329)
    primaries = rgb_to_xyz(white, (.64, .33), (.30, .60), (.15, .06))
    matrix = np.linalg.solve(primaries, adapt(FM.sum(axis=1), white) @ FM)
    gains = neutral.max(axis=-1, keepdims=True) / neutral
    camera = np.minimum(1, level * NEUTRAL * gains)
    expected = np.rint(255 * srgb_encode(np.clip(camera @ matrix.T, 0, 1)))
    error = abs(rgba[..., :3] - expected)
    print('white grid', valid.sum(), 'accepted,', (~valid).sum(), 'rejected, max RGB error', error[valid].max())
    if error[valid].max() > 1:
        i, j, c = np.unravel_index((error*valid[..., None]).argmax(), error.shape)
        raise ValueError(f'{k[i,0]} K, tint {tint[0,j]}, channel {c}: {rgba[i,j,c]} vs {expected[i,j,c]}')


def check_controls(frames, edits, levels):
    # Compare in signed code values. Clipping can flatten a ramp, never reverse it.
    np.testing.assert_array_equal(frames[..., 3], 255)
    rgb = frames[..., :3].astype(int)
    base = rgb[0]
    for e, frame in zip(edits, rgb):
        if all(v == (1 if key == 'sharpen_radius' else 0) for key, v in e.items()):
            np.testing.assert_array_equal(frame, base, err_msg=f'reset {e}')
        elif np.array_equal(frame, base) and 'noise' not in e:
            raise ValueError(f'{e} has no effect')

        # Spatial effects (vignette and grain) deliberately alter local order.
        if e.keys() - AMOUNTS.keys():
            continue
        ramp = frame[0]
        steps = np.diff(ramp, axis=0)
        if np.ptp(ramp, axis=1).max() > 1 or steps.min() < 0 or steps.max() > 5:
            raise ValueError(f'{e}: gray spread {np.ptp(ramp, axis=1).max()}, '
                             f'RGB steps {steps.min()} to {steps.max()}')
        if not e or 'exposure' in e or 'brightness' in e:
            gain = 2 ** (e.get('brightness', 0)/50)
            linear = levels * gain / (1 + (gain - 1)*levels) * 2 ** e.get('exposure', 0)
            expected = np.rint(255 * srgb_encode(np.minimum(linear, 1)))
            np.testing.assert_allclose(ramp[:, 0], expected, atol=1, err_msg=str(e))
        if len(e) != 1:
            continue
        name, amount = next(iter(e.items()))
        if not amount:
            continue
        shift = (ramp - base[0]) * np.sign(amount)
        if name in ('highlights', 'shadows', 'blacks', 'whites') and shift.min() < -1:
            raise ValueError(f'{e} moves gray tones in the wrong direction')
        if name == 'contrast' and not (shift[WIDTH//4, 0] < 0 < shift[3*WIDTH//4, 0]):
            raise ValueError(f'{e} moves contrast in the wrong direction')
        if name in ('saturation', 'vibrance'):
            patch = frame[-1, 0]
            spread = np.ptp(patch)
            if (np.abs(shift).max() > 1 or (spread - np.ptp(base[-1, 0])) * amount <= 0
                    or np.any(np.diff(patch) > 0) or (e.get('saturation') == -100 and spread > 1)):
                raise ValueError(f'{e}: expected neutral ramp and correct chroma, got {patch}')
    print(len(AMOUNTS), 'tone and color sliders, combined extremes and detail/effects resets passed')


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--html', type=Path, required=True)
    args = parser.parse_args(argv)
    dng, levels = fixture()
    edits = [{}]
    for name, limit in AMOUNTS.items():
        edits.extend({name: value} for value in (-limit, limit, 0))
    edits.append(dict(shadows=100, highlights=-100, whites=-100))
    # Detail and effects exercise rendering and reset only. This clean fixture
    # has no noise profile, so noise reduction may legitimately do nothing.
    edits.extend([dict(sharpen=150, sharpen_radius=.5), dict(sharpen=150, sharpen_radius=3, sharpen_masking=100),
                  dict(noise=100, color_noise=100), dict(vignette=-100), dict(vignette=100), dict(grain=100),
                  dict(sharpen=0, sharpen_radius=1, sharpen_masking=0, noise=0, color_noise=0, vignette=0, grain=0)])
    data = subprocess.run(['node', '--single-threaded', '-e', ENGINE, args.html, json.dumps(edits)],
                          input=dng, stdout=subprocess.PIPE, check=True, timeout=120).stdout
    values = np.frombuffer(data, dtype=np.uint8)
    split = 261*301*4
    check_white(values[:split].reshape(261, 301, 4), levels[WIDTH//2])
    check_controls(values[split:].reshape(len(edits), 8, WIDTH, 4), edits, levels)


if __name__ == '__main__':
    main()
