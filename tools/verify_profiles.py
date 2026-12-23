#!/usr/bin/env python3
"""Check embedded profiles against full-resolution linear RGB16 from the native CLI.

Use the verify_render.py dependencies. Prepare the cache with verify_raw.py --fetch-only.
Run offline with python3 tools/verify_profiles.py --cache /tmp/dngs --cli ./moondng
"""
import argparse
from copy import copy
import json
import logging
from pathlib import Path
from struct import unpack
import subprocess
import sys
import tempfile

import numpy as np
import tifffile

from render_reference import (camera, camera_strip, correct_bayer, hue_sat_map, numbers,
                              profile_gain_table_map, rgb_opcodes)
from verify_raw import read_samples, sample_file
from verify_render import compare_strip, read_ppm16


def tone_curve(tags):
    """Natural cubic spline through the original, possibly nonuniform knots."""
    x, y = numbers(tags, 50940).reshape(-1, 2).T
    h = np.diff(x)
    # Solve for interior second derivatives. Both endpoints have zero curvature.
    side = np.diag(h[1:-1], 1)
    system = np.diag(2 * (h[1:] + h[:-1])) + side + side.T
    curvature = np.linalg.solve(system, 6 * np.diff(np.diff(y) / h))
    second = np.pad(curvature, 1)

    def spline(t):
        i = np.searchsorted(x[1:-1], t)
        b = (t - x[i]) / h[i]
        a = 1 - b
        correction = (a ** 3 - a) * second[i] + (b ** 3 - b) * second[i+1]
        return (a * y[i] + b * y[i+1] + correction * h[i] ** 2 / 6).clip(0, 1)

    def apply(rgb):
        # Map the two extrema and preserve the middle channel's fractional position.
        rgb = rgb.clip(0, 1)
        lo, hi = rgb.min(-1), rgb.max(-1)
        low, high = spline(lo), spline(hi)
        scale = np.divide(high - low, hi - lo, out=np.zeros_like(lo), where=hi > lo)
        return low[..., None] + (rgb - lo[..., None]) * scale[..., None]

    return apply


def look(tags, gain):
    """The reference camera's gain callback sees exposed, linear ProPhoto RGB."""
    curve = tone_curve(tags) if 50940 in tags else None
    table = None
    if 50982 in tags:
        hues, sats, levels = tags.valueof(50981)
        table = numbers(tags, 50982).reshape(levels, hues, sats, 3)
        encoding = tags.valueof(51108, 0)

    def apply(rgb, x, y):
        if gain is not None:
            rgb = gain(rgb, x, y)
        if table is not None:
            rgb = hue_sat_map(rgb, table, encoding, preserve_ratios=True)
        return curve(rgb) if curve is not None else rgb

    return apply


def pixel_calibration(tags, index):
    # Isolate a single set of matrices in memory. The ordinary reference camera
    # can then evaluate the endpoint without relying on any three-light weights.
    only = tifffile.TiffTags()
    for name in ("AnalogBalance", "AsShotWhiteXY", "BaselineExposure"):
        only.add(tags[name])
    for stem in ("CalibrationIlluminant", "CameraCalibration", "ColorMatrix", "ForwardMatrix"):
        tag = copy(tags[f"{stem}{index}"])
        tag.code = tags[f"{stem}1"].code
        only.add(tag)
    return only


def lumia_profiles(path, root):
    # Each embedded CR directory is a standalone TIFF-like profile. Its offsets
    # start at its own header, and it has no image strips or byte counts.
    logger = logging.getLogger("tifffile")

    def keep_message(record):
        return not record.getMessage().endswith(
            ("missing data offset tag", "missing data ByteCounts tag"))

    logger.addFilter(keep_message)
    try:
        for offset in root.valueof(50933):
            with tifffile.TiffFile(path, offset=offset) as cr:
                tags = cr.pages[0].tags
                for name in ("CameraCalibration1", "CameraCalibration2", "CameraCalibrationSignature",
                             "AsShotNeutral", "BaselineExposure"):
                    tags.add(root[name])
                yield tags.valueof("ProfileName"), camera(tags)
    finally:
        logger.removeFilter(keep_message)


def profiles(path, tif, raw):
    root = tif.pages[0].tags
    _, gain = profile_gain_table_map(root, raw.tags, tif.byteorder, raw.imagewidth, raw.imagelength)
    if path.stem == "2916":
        cases = {root.valueof("ProfileName"): ([], camera(root))}
        for name, transform in lumia_profiles(path, root):
            cases[name] = (["--camera-profile", name], transform)
        return cases

    # The Pixel's recorded white is within 1e-7 of its third illuminant.
    # Canon has only a LookTable, Sigma only a curve, Pixel has both plus gain.
    tags = pixel_calibration(root, 3) if path.stem == "7751" else root
    cases = {"auto": ([], camera(tags, profile_gain=gain))}
    if path.stem == "7751":
        d65 = pixel_calibration(root, 2)
        cases["D65"] = (["--profile", "single"], camera(d65, profile_gain=gain))
    cases["look"] = (["--look", "on"], camera(tags, profile_gain=look(root, gain), full_profile=True))
    return cases


def check_info(cli, path, tif, cases):
    info = json.loads(subprocess.check_output([cli, "info", path]))
    if path.stem == "7751":
        tags = tif.pages[0].tags
        kind, x, dx, y, dy = unpack(tif.byteorder + "H4I", tags.valueof(52535))
        xy = [x / dx, y / dy]
        if kind != 0 or not np.allclose(numbers(tags, 50729), xy, rtol=0, atol=1e-7):
            raise ValueError("expected a custom third illuminant matching AsShotWhiteXY")
        actual = (info["camera"].get("profile3") or {}).get("illuminant_xy")
        if actual != xy:
            raise ValueError(f"info.camera.profile3.illuminant_xy: got {actual}, expected {xy}")
    elif path.stem == "2916":
        names = [p["name"] for p in info.get("camera_profiles", [])]
        if names != list(cases):
            raise ValueError(f"info.camera_profiles: got {names}, expected {list(cases)}")


def camera_rows(raw, x0, y0, width, height):
    """All four fixtures have full active areas and orientation 1."""
    tags = raw.tags
    pixels = raw.asarray(maxworkers=1)
    black, white = numbers(tags, "BlackLevel"), numbers(tags, "WhiteLevel")
    if raw.photometric == 32803:
        if "LinearizationTable" in tags:
            pixels = np.take(np.asarray(tags.valueof("LinearizationTable")), pixels)
        signal = pixels.astype(float)
        del pixels
        for (row, col), offset in np.ndenumerate(black.reshape(2, 2)):
            signal[row::2, col::2] -= offset
        signal /= white[0] - black.max()
        np.clip(signal, 0, 1, out=signal)
        correct_bayer(signal, tags)
        cfa = np.frombuffer(tags.valueof("CFAPattern"), np.uint8).reshape(2, 2)
        warp, effects, _ = rgb_opcodes(tags)

    for start in range(y0, y0 + height, 32):
        end = min(start + 32, y0 + height)
        if raw.photometric == 32803:
            rgb, = camera_strip(signal, cfa, None, warp, effects, start, end, x0, x0 + width)
        else:
            codes = pixels[start:end, x0:x0 + width]
            rgb = np.clip((codes - black) / (white - black), 0, 1)
        yield start, rgb


def compare(cli, path, folder, raw, cases):
    x0, y0 = numbers(raw.tags, "DefaultCropOrigin").astype(int)
    w, h = numbers(raw.tags, "DefaultCropSize").astype(int)
    outputs = {}
    for i, (name, (options, _)) in enumerate(cases.items()):
        ppm = folder / f"{i}.ppm"
        subprocess.run([cli, "develop", path, ppm, "--tone", "linear", "--bits", "16",
                        *options], check=True)
        outputs[name] = read_ppm16(ppm, w, h)

    worst = dict.fromkeys(outputs, 0.)
    baseline, *others = outputs
    changed = dict.fromkeys(others, 0)
    for start, rgb in camera_rows(raw, x0, y0, w, h):
        y, x = np.ogrid[start:start + len(rgb), x0:x0 + w]
        expected = {name: render(rgb * gains, x, y) for name, (_, (gains, render)) in cases.items()}
        compare_strip(outputs, expected, worst, start, x0, y0)
        rows = slice(start - y0, start - y0 + len(rgb))
        for name in others:
            different = np.any(outputs[name][rows] != outputs[baseline][rows], axis=-1)
            changed[name] += int(np.count_nonzero(different))
    if not all(changed.values()):
        raise ValueError(f"expected a visible change from {baseline}: {changed}")
    errors = " ".join(f"{name}={error:.6f}" for name, error in worst.items())
    print(f"{w}x{h}, max |code-ideal|: {errors}, pixels changed vs {baseline}: {changed}")


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--cli", type=Path, required=True)
    ids = ("7751", "2916", "1031", "7280")
    parser.add_argument("--sample", choices=ids, action="append")
    args = parser.parse_args()
    samples = {s["id"]: s for s in read_samples()}
    for number in args.sample or ids:
        print(f"#{number}", end=" ", flush=True)
        path = sample_file(samples[number], args.cache, False)
        with tifffile.TiffFile(path) as tif, tempfile.TemporaryDirectory() as folder:
            root = tif.pages[0]
            raw = root if root.photometric == 32803 else next(
                p for p in root.pages if p.photometric in (32803, 34892) and not p.subfiletype)
            cases = profiles(path, tif, raw)
            check_info(args.cli.resolve(), path, tif, cases)
            compare(args.cli.resolve(), path, Path(folder), raw, cases)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
