#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Measure a JPEG_R against the uncompressed SDR and scene from the same shot."""
import argparse
import filecmp
import json
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image, ImageChops


def decode(decoder, path, prefix):
    result = subprocess.run([decoder, path, prefix], stdout=subprocess.PIPE, check=True)
    return json.loads(result.stdout)


def metadata_variants(data):
    # Keep the APP payload lengths, GContainer and MPF offsets unchanged.
    for keep, hide in [('xmp', b'urn:iso:std:iso:ts:21496:-1\0'),
                       ('iso', b'http://ns.adobe.com/xap/1.0/\0')]:
        if data.count(hide) != 2:
            raise ValueError(f'expected both {hide!r} markers')
        yield keep, data.replace(hide, b'!' + hide[1:])


def independent_metadata(decoder, data, root):
    for keep, jpeg in metadata_variants(data):
        path = root / f'{keep}.jpg'
        path.write_bytes(jpeg)
        decode(decoder, path, root / keep)
        if not filecmp.cmp(root / f'{keep}.rgba16f', root / 'full.rgba16f', shallow=False):
            raise ValueError(f'{keep} alone produced different linear pixels')


def read_scene(path, width, height):
    with path.open('rb') as f:
        if (f.readline().strip() != b'PF' or
                list(map(int, f.readline().split())) != [width, height] or
                float(f.readline()) != -1 or
                f.tell() + width * height * 12 != path.stat().st_size):
            raise ValueError('expected matching little-endian RGB PFM')
        return np.memmap(path, '<f4', mode='r', offset=f.tell(), shape=(height, width, 3))[::-1]


def measure(scene, display, decoded, peak):
    # Work in strips. 1.0 means linear SDR white, not full-scale HDR.
    x = np.arange(256, dtype=np.float64) / 255
    linear = np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055)**2.4)
    absolute = squared = maximum = bright_error = 0.
    bright = 0
    w, h = display.size
    for y in range(0, h, 128):
        rgb = scene[y:y+128].astype(np.float64)
        light = rgb @ np.array([.2126, .7152, .0722])
        if not np.isfinite(light).all():
            raise ValueError('non-finite scene')
        highlight = light > 1
        knee = (peak + 1) / 2
        gain = np.maximum(light, 1.)
        top = light > knee
        distance = light[top] - knee
        gain[top] = knee + distance / (1 + distance / (peak - knee))
        sdr = np.asarray(display.crop((0, y, w, min(h, y+128))))
        target = linear[sdr] * gain[..., None]
        err = np.abs(decoded[y:y+128, :, :3] - target)
        if not np.isfinite(err).all():
            raise ValueError('non-finite HDR output')
        absolute += float(err.sum())
        squared += float((err * err).sum())
        maximum = max(maximum, float(err.max()))
        bright_error += float(err[highlight].sum())
        bright += int(highlight.sum())
    n = 3 * w * h
    return dict(mae=absolute/n, rmse=(squared/n)**.5, maximum=maximum,
                over_white_pixels=bright, over_white_mae=bright_error/(3*bright) if bright else None)


def gain_range(gain, rgb):
    if gain.mode != ('RGB' if rgb else 'L'):
        raise ValueError('unexpected gain map channels')
    if rgb:
        red, green, blue = gain.split()
        if ImageChops.difference(red, green).getbbox() or ImageChops.difference(red, blue).getbbox():
            raise ValueError('RGB channels must repeat the same gain')
        return red.getextrema()
    return gain.getextrema()


def verify(args, root):
    meta = decode(args.decoder, args.hdr, root / 'full')
    w, h = meta['width'], meta['height']
    data = args.hdr.read_bytes()
    if (root / 'full.base.jpg').read_bytes() + (root / 'full.gain.jpg').read_bytes() != data:
        raise ValueError('decoder did not recover both JPEGs intact')
    expected = dict(hdr_capacity_min=1, hdr_capacity_max=args.headroom, gamma=1,
                    min_content_boost=1, max_content_boost=args.headroom,
                    offset_sdr=0, offset_hdr=0, color_gamut=0, use_base_cg=1)
    for key, value in expected.items():
        if not np.allclose(meta[key], value, atol=1e-6, rtol=1e-6):
            raise ValueError(f'{key} is {meta[key]}, expected {value}')
    if args.check_both:
        independent_metadata(args.decoder, data, root)
    with Image.open(args.sdr) as plain, Image.open(args.hdr) as fallback:
        if (plain.size != (w, h) or fallback.size != (w, h) or
                ImageChops.difference(plain, fallback).getbbox() is not None):
            raise ValueError('SDR fallback pixels differ')
    with Image.open(root / 'full.gain.jpg') as gain:
        scale = args.gain_map_scale
        if gain.size != ((w+scale-1)//scale, (h+scale-1)//scale):
            raise ValueError('unexpected gain map dimensions')
        codes = gain_range(gain, args.rgb_gain_map)
    scene = read_scene(args.scene, w, h)
    decoded = np.memmap(root / 'full.rgba16f', '<f2', mode='r', shape=(h, w, 4))
    with Image.open(args.display) as display:
        if display.size != (w, h) or display.mode != 'RGB' or display.format != 'PPM':
            raise ValueError('expected matching RGB8 PPM')
        errors = measure(scene, display, decoded, args.headroom)
    if errors['over_white_pixels'] == 0 and codes != (0, 0):
        raise ValueError('nonzero gain on a scene without highlights')
    return dict(libuhdr=meta['libuhdr'], width=w, height=h, gain_codes=codes,
                sdr_bytes=args.sdr.stat().st_size, hdr_bytes=len(data), **errors)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('decoder', help='compiled tools/uhdr_ref.cpp')
    parser.add_argument('sdr', type=Path, help='plain JPEG')
    parser.add_argument('hdr', type=Path, help='Ultra HDR JPEG')
    parser.add_argument('display', type=Path, help='8-bit PPM before JPEG compression')
    parser.add_argument('scene', type=Path, help='scene-linear PFM with matching edits and profile')
    parser.add_argument('--headroom', type=float, default=4.)
    parser.add_argument('--gain-map-scale', type=int, choices=[1, 2, 4, 8], default=4)
    parser.add_argument('--rgb-gain-map', action='store_true', help='expect three identical gain channels')
    parser.add_argument('--check-both', action='store_true', help='also decode XMP and ISO separately')
    options = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        print(json.dumps(verify(options, Path(directory)), allow_nan=False))
