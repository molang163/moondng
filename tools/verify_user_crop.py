#!/usr/bin/env python3
"""DefaultUserCrop (DNG 1.7.1 p. 62), pixel scaling and aligned layers.

Run: python3 tools/verify_user_crop.py --cli ./moondng [--cache /tmp/dngs]
The optional CC0 #3009 variant changes only geometry tags on a temporary copy.
"""
import argparse
from fractions import Fraction
from math import floor
from pathlib import Path
import shutil
import tempfile

import numpy as np
import tifffile

from render_reference import numbers
from verify_auxiliary import compare, orient, output, write_auxiliary
from verify_raw import read_samples, sample_file
from verify_sensor import resample_ramp


SENSOR = ("--stage", "sensor", "--tone", "linear", "--bits", 16)


def axis(origin, size, low, high, scale):
    # Compute each edge and half-up round the size in exact TIFF rationals.
    a, b = origin + size * low, origin + size * high
    count = floor((b - a) * scale + Fraction(1, 2))
    return float(a), float(b - a), count


def scaled(data, x, y):
    # Integrate each row/column by cumulative sums, interpolate when enlarging.
    data = np.apply_along_axis(resample_ramp, 1, data, *x)
    return np.apply_along_axis(resample_ramp, 0, data, *y)


def aligned(canvas, x, y):
    # Map output centers to the full mask over ActiveArea (3,1) + (20,16).
    for dim, (start, size, count), offset, span in ((1, x, 3, 20), (0, y, 1, 16)):
        centers = start + (np.arange(count) + .5) * size / count
        sites = offset + (np.arange(canvas.shape[dim]) + .5) * span / canvas.shape[dim]
        canvas = np.apply_along_axis(lambda line: np.interp(centers, sites, line), dim, canvas)
    return canvas


def layers(cli, path, crop, scale, orientations, best=False):
    data = write_auxiliary(path, extra=[(51125, "2I", 4, crop, False),
                                       (50718, "2I", 2, scale, False),
                                       (50780, "2I", 1, (3, 2), False)])
    values = crop + scale
    t, l, b, r, sx, sy = map(Fraction, values[::2], values[1::2])
    factor = Fraction(3, 2) if best else 1
    x = axis(5, 14, l, r, sx * factor)
    y = axis(4, 10, t, b, sy * factor)
    rgb = scaled(data["raw"] / 65535, x, y)
    alpha = scaled(data["alpha"] / 255, x, y)
    depth = aligned(data["depth"] / 65535, x, y)
    # MaskSubArea (top=1, left=2, full width=10, full height=8).
    mask = aligned(np.pad(data["person_a"] / 65535, ((1, 3), (2, 3))), x, y)
    if output(cli, path, "raw", suffix="raw") != data["raw"].astype("<u2").tobytes():
        raise AssertionError("crop changed stored RAW samples")
    for orientation in orientations:
        flags = [] if orientation == 6 else ["--orientation", orientation]
        if best:
            flags.append("--best-quality")
        compare(output(cli, path, "develop", *SENSOR, *flags), orient(rgb, orientation))
        compare(output(cli, path, "develop", "--image", 1, *SENSOR, *flags), orient(1-rgb, orientation))
        for index, plane in ((5, alpha), (6, depth), (7, mask)):
            if not best:  # extract --align uses default quality.
                actual = output(cli, path, "extract", index, "--align", "--bits", 16, *flags)
                compare(actual, orient(plane, orientation))
            if index != 6:
                rgba = output(cli, path, "develop", *SENSOR, "--mask", index, *flags)
                compare(rgba[..., 3:4], orient(plane[..., None], orientation))
    print(f"{path.stem}: {x[2]}x{y[2]} before orientation, image and layer comparisons passed")


def camera(cli, folder, cache):
    sample = next(s for s in read_samples() if s["id"] == "3009")
    path = folder / "3009.dng"
    shutil.copyfile(sample_file(sample, cache, False), path)
    with tifffile.TiffFile(path, mode="r+") as tif:
        root = tif.pages[0]
        raw = root.pages[0]
        root.tags[274].overwrite(6)
        raw.tags[51125].overwrite((1700, 3640, 2610, 5464, 1732, 3640, 2738, 5464))
        raw.tags[50718].overwrite((2, 1, 1, 1))
        # Active origin (96,0) + default (4,4) + user (2610,1700).
        codes = raw.asarray(maxworkers=1)[1704:1736, 2710:2838]
        black = numbers(raw.tags, "BlackLevel").reshape(2, 2)
    signal = np.clip((codes - np.tile(black, (16, 64))) / (65535 - black.max()), 0, 1)
    expected = np.apply_along_axis(resample_ramp, 1, signal, 0, 128, 256)
    compare(output(cli, path, "develop", *SENSOR), orient(expected, 6))
    print("#3009 modified crop, scale and orientation: all 32x256 sensor pixels match")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--cache", type=Path)
    args = parser.parse_args()
    cli = [args.cli.resolve()]
    with tempfile.TemporaryDirectory() as directory:
        folder = Path(directory)
        frac = (1, 8, 1, 4, 7, 8, 3, 4)
        layers(cli, folder / "fractional.dng", frac, (3, 2, 2, 3), range(1, 9))
        layers(cli, folder / "best.dng", frac, (3, 2, 2, 3), [6], best=True)
        layers(cli, folder / "half.dng", (0, 1, 2, 10, 1, 1, 7, 10), (3, 2, 1, 1), [6])
        layers(cli, folder / "integer.dng", (0, 1, 1, 14, 1, 1, 9, 14), (2, 1, 1, 1), [1])
        if args.cache:
            camera(cli, folder, args.cache)


if __name__ == "__main__":
    main()
