#!/usr/bin/env python3
"""Audit synthetic LinearRaw profiles using dng_validate 1.7.1 and NumPy.

Run with the verify_render dependencies and --cli ./moondng --adobe ./dng_validate.
DNG pp. 62 and 81 allow renderer-specific black handling and RGB interpolation.
"""
import argparse
import json
from pathlib import Path
from struct import pack
import subprocess
import tempfile

import numpy as np
import tifffile

from render_reference import hue_sat_map, srgb_encode, tone_curve
from verify_profile_math import TO_SRGB, decode, encode, hdr_table, interpolate, write_rgb
from verify_render import read_ppm16
from verify_rgb_tables import transfer


def cases():
    for black in (None, 0, 1):
        for ev, offset in ((0, 0), (.5, -1), (-.25, .75)):
            yield f"black-{black}-{ev}", dict(black=black, ev=ev, offset=offset)
    for hdr in (False, True):
        prefix = "hdr" if hdr else "sdr"
        for kind in ("hsm", "look", "rgb"):
            for encoding in (0, 1):
                yield f"{prefix}-{kind}-{encoding}", dict(hdr=hdr, **{kind: encoding})
            if kind != "rgb":
                yield f"{prefix}-{kind}-2d", dict(hdr=hdr, levels=1, **{kind: 0})
        yield f"{prefix}-combined", dict(hdr=hdr, hsm=1, look=0, gain=2, rgb=1)
    yield "hdr-slope", dict(hdr=True, shorten=True)
    for version in (1, 2):
        yield f"gain-{version}", dict(gain=version, ev=.25, offset=-.75)


def fixture(path, pixels, hdr=False, ev=0., offset=0., black=1, levels=3,
            hsm=None, look=None, gain=None, rgb=None, shorten=False):
    # An SDR spline with nonuniform intervals; the HDR line continues past x=.5.
    end = .5 if shorten else 1.
    knots = (0., 0., end, .75*end) if hdr else (0., 0., .25, .1875, .625, .5625, 1., 1.)
    ev += 1 if hdr else 0
    # p. 63 lists RATIONAL. Adobe expects SRATIONAL but reads both.
    tags = [(274, "H", 1, 1, False), (50707, "B", 4, (1, 4, 0, 0), False),
            (50730, "2i", 1, (round(ev*100), 100), False),
            (51109, "2I" if offset > 0 else "2i", 1, (round(offset*100), 100), False),
            (50940, "f", len(knots), knots, False)]
    if black is not None:
        tags.append((51110, "I", 1, black, False))
    if hdr:
        tags.append((52551, 7, 8, pack("<HHf", 1, 1, 4.), False))

    def hsv(dims, data, encoding, mode):
        if mode is None:
            return lambda x: x
        rng = np.random.default_rng(data)
        table = rng.uniform([-25, .7, .8], [25, 1.3, 1.1], (levels, 5, 4, 3)).astype("f4")
        table[:, :, 0, 2] = 1.
        tags.extend([(dims, "I", 3, (5, 4, levels), False),
                     (data, "f", table.size, table.ravel(), False), (encoding, "I", 1, mode, False)])
        return lambda x: (hdr_table if hdr else hue_sat_map)(x, table, mode)

    calibrate = hsv(50937, 50938, 51107, hsm)
    style = hsv(50981, 50982, 51108, look)
    if gain:
        weights = [.125, .25, .0625, .1875, .375]
        header = pack("<2I4dI5f", 2, 3, .7, .4, .15, .1, 7, *weights)
        grid = np.random.default_rng(52544).uniform(.5, 1.5, (2, 3, 7)).astype("<f4")
        body = header + grid.tobytes()
        tags.append((52525, 7, len(body), body, False))
        if gain == 2:  # V2 supersedes V1. Use distinct values, gamma, and storage.
            codes = np.rint((1.5-grid)*255).astype("u1")
            grid = .5 + codes / 255
            body = header + pack("<I3f", 0, .75, .5, 1.5) + codes.tobytes()
            tags.append((52544, 7, len(body), body, False))
    if rgb is not None:
        # Only the white corner of the ProPhoto cube is white. This reduces
        # tetrahedral interpolation to min(r,g,b) and trilinear to r*g*b.
        body = pack("<IIH5B", 1, 0, 0, 2, 0, rgb, 4, 0) + bytes(21) + b"\xff"*3
        tags.append((52543, 7, len(body), body, False))

    base = calibrate(write_rgb(path, tags, pixels=pixels).clip(0, 1))
    exposure = 2**(ev+offset)
    if gain:
        h, w = pixels.shape[:2]
        y, x = np.indices((h, w))
        value = (np.dstack((base, base.min(-1), base.max(-1))) @ weights * exposure).clip(0, 1)
        base *= interpolate(grid[..., None], ((y+.5)/h-.15)/.7, ((x+.5)/w-.1)/.4,
                            7 * (value if gain == 1 else value**.75))
    if hdr:
        mapped = style(base * exposure)
        result = decode(.75 * encode(mapped))
        # The SDK limits the adjusted V in a one-plane HDR LookTable.
        # DNG p. 103 step 8 restricts that clipping to SDR.
        if look is not None and levels == 1:
            mapped /= np.maximum(1., mapped.max(-1, keepdims=True))
        x = encode(mapped)
        # p. 51 recommends slope extension. SDK 1.7.1 holds the last ordinate
        # at each extremum and retains the middle channel's relative position.
        lo, hi = x.min(-1, keepdims=True), x.max(-1, keepdims=True)
        fraction = np.divide(x-lo, hi-lo, out=np.zeros_like(x), where=hi > lo)
        adobe = decode(.75 * ((1-fraction)*np.minimum(lo, end) + fraction*np.minimum(hi, end)))
    else:
        with tifffile.TiffFile(path) as tif:
            curve = tone_curve(tif.pages[0].tags, exposure)
        white = min(1., 1/exposure)
        result = curve(style(base / white))
        # Measured on SDK grey ramps above its toe. The CLI treats Auto as a hint.
        adobe = result if black else curve(style(((base - .005) / (white - .005)).clip(0, 1)))
    if rgb is not None:
        def cube(data, combine):
            code = transfer(encode(data) if hdr else data, rgb)
            value = transfer(combine(code, axis=-1, keepdims=True), rgb, inverse=True)
            return np.repeat(decode(value) if hdr else value, 3, axis=2)

        adobe, result = cube(adobe, np.min), cube(result, np.prod)
    return adobe, result @ TO_SRGB.T, dict(hdr=hdr, baseline_ev=ev+offset,
                                          default_black_render=black or 0, profile_gain_version=gain or 0)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--adobe", required=True, type=Path)
    args = parser.parse_args(argv)
    pixels = np.random.default_rng(51110).integers(2000, 40000, (12, 16, 3), dtype="u2")
    pixels[0, :5] = [[0]*3, [65535]*3, [10000]*3, [10000, 2000, 2010], [60000, 15000, 30000]]
    cli, validator = args.cli.resolve(), args.adobe.resolve()
    sdk, sdr, hdr = [], [], []
    h, w = pixels.shape[:2]
    for label, options in cases():
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            path = root / f"{label}.dng"
            adobe, srgb, meta = fixture(path, pixels, **options)
            proc = subprocess.run([validator, "-cs3", "-32", "-1", "s1", "-2", "s2",
                                   "-3", "s3", "-tif", "out", path], cwd=root, text=True,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            if proc.returncode:
                raise ValueError(f"{label}: {proc.stdout}")
            for stage in ("s1", "s2", "s3"):
                np.testing.assert_array_equal(tifffile.imread(root / f"{stage}.tif"), pixels,
                                              err_msg=f"{label}: {stage}")
            actual = tifffile.imread(root / "out.tif").astype(float)
            if not meta["hdr"]:
                actual **= 1.8  # -cs3 emits gamma 1.8 for SDR and linear values for HDR.
            # Allow SDK color matrix rounding and rendering LUT approximations.
            np.testing.assert_allclose(actual, adobe, atol=.0003, rtol=0, equal_nan=False, err_msg=label)
            sdk.append(abs(actual-adobe).max())

            info = json.loads(subprocess.check_output([cli, "info", path]))["camera_profiles"][0]
            for key, expected in meta.items():
                if info[key] != expected:
                    raise ValueError(f"{label}: {key} expected {expected}, got {info[key]}")
            raw = path.with_suffix(".raw")
            subprocess.run([cli, "raw", path, raw], check=True)
            np.testing.assert_array_equal(np.fromfile(raw, "<u2"), pixels.ravel(), err_msg=f"{label}: raw")
            for stage in ("sensor", "demosaic"):
                out = root / f"{stage}.ppm"
                subprocess.run([cli, "develop", path, out, "--bits", "16", "--stage", stage,
                                "--tone", "linear"], check=True)
                np.testing.assert_array_equal(read_ppm16(out, w, h), pixels, err_msg=f"{label}: {stage}")
            if meta["hdr"]:
                out = path.with_suffix(".pfm")
                subprocess.run([cli, "develop", path, out, "--look", "on"], check=True)
                with out.open("rb") as f:
                    header = f"PF\n{w} {h}\n-1.0\n".encode()
                    if f.read(len(header)) != header:
                        raise ValueError(f"{label}: unexpected PFM header")
                    actual = np.frombuffer(f.read(), "<f4").reshape(pixels.shape)[::-1]
                np.testing.assert_allclose(actual, srgb, atol=1e-7, rtol=2e-7, equal_nan=False, err_msg=label)
                hdr.append(abs(actual-srgb).max())
            else:
                out = path.with_suffix(".ppm")
                subprocess.run([cli, "develop", path, out, "--bits", "16"], check=True)
                actual = read_ppm16(out, w, h)
                ideal = srgb_encode(srgb.clip(0, 1)) * 65535
                np.testing.assert_allclose(actual, ideal, atol=.500001, rtol=0, equal_nan=False, err_msg=label)
                sdr.append(abs(actual-ideal).max())
    print(f"{len(sdk)} profiles: SDK stages 1/2/3 and CLI raw/sensor/demosaic exact "
          f"({3*len(sdk)*pixels.size} samples per renderer), "
          f"max SDK linear ProPhoto error {max(sdk):.6g}")
    print(f"CLI max errors: {len(sdr)} SDR RGB16 {max(sdr):.6f} codes, {len(hdr)} HDR PFM {max(hdr):.6g}")
    print("Separate references for Auto black, RGB interpolation, one-plane HDR look and slope extension.")


if __name__ == "__main__":
    main()
