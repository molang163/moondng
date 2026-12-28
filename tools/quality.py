#!/usr/bin/env python3
"""Controlled re-mosaicing tests on full-color CC0 photographs.

Only tifffile and imagecodecs read the LinearRaw references. The CLI reads
the original test mosaics made below.
"""
from argparse import ArgumentParser
import hashlib
from pathlib import Path
from statistics import median
import subprocess
from tempfile import TemporaryDirectory
from time import perf_counter

import numpy as np
import tifffile

from verify_raw import read_samples, sample_file
from render_reference import numbers
from verify_render import read_ppm16

REFERENCES = ("1031", "4264", "6728", "6734")
# CFAPattern of the Fujifilm sample #2644, starting at the raw origin.
XTRANS = "RGRBGBGBGGRGGRGGBGBGBRGRGRGGBGGBGGRG"


def load_reference(path):
    with tifffile.TiffFile(path) as tif:
        root = tif.pages[0]
        page = root if root.photometric == 34892 else next(
            p for p in root.pages if p.photometric == 34892 and p.subfiletype == 0)
        neutral = numbers(root.tags, "AsShotNeutral")
        black = numbers(page.tags, "BlackLevel").reshape(-1, 3)
        white = numbers(page.tags, "WhiteLevel")
        if not np.all(black == black[0]):
            raise ValueError("this experiment needs constant black per channel")
        values = page.asarray(maxworkers=1)
        if "LinearizationTable" in page.tags:
            table = np.asarray(page.tags.valueof("LinearizationTable"), dtype=np.uint16)
            values = np.take(table, values, mode="clip")
        rgb = (values - black[0]) / (white - black[0])
    # Fully sampled balanced camera RGB. Quantize once before discarding two
    # channels per site, so the reference and simulated CFA agree exactly.
    return np.rint(np.clip(rgb * neutral.max() / neutral, 0, 1) * 65535).astype(np.uint16)


def score(target, rgb, cfa, label):
    height, width = rgb.shape[:2]
    result = read_ppm16(target, width, height)
    step = len(cfa)
    for (y, x), c in np.ndenumerate(cfa):
        if not np.array_equal(result[y::step, x::step, c], rgb[y::step, x::step, c]):
            raise ValueError(f"{label} changed a measured site")
    delta = (result.astype(float) - rgb) / 65535
    psnr = -10 * np.log10(np.mean(delta**2))
    # RMS error of red-green and blue-green differences in linear code units.
    chroma = np.sqrt(np.mean(np.diff(delta, axis=2)**2))
    print(f"{label:15}  PSNR {psnr:.3f} dB  chroma RMSE {chroma:.6f}", flush=True)


def measure(cli, rgb, phase, folder, compare=None, *, timed=False):
    height, width = rgb.shape[:2]
    step = 6 if phase == XTRANS else 2
    cfa = np.array(["RGB".index(c) for c in phase]).reshape(step, step)
    raw = np.empty((height, width), np.uint16)
    for (y, x), c in np.ndenumerate(cfa):
        raw[y::step, x::step] = rgb[y::step, x::step, c]
    path = folder / "simulated.dng"
    tifffile.imwrite(path, raw, photometric=32803, metadata=None, extratags=[
        (50706, "B", 4, (1, 4, 0, 0), False), (33421, "H", 2, cfa.shape, False),
        (33422, "B", cfa.size, tuple(cfa.ravel()), False),
    ])
    target = folder / "result.ppm"
    develop = [cli, "develop", path, target, "--stage", "demosaic", "--tone", "linear", "--bits", "16"]
    if phase == XTRANS:
        # The 6x6 CFA selects moondng's color-difference interpolation automatically.
        methods = {"X-Trans moondng": develop, "X-Trans markesteijn": [compare, "markesteijn", path, target]}
    else:
        methods = {f"{phase} {m}": [*develop, "--algorithm", m] for m in ("bilinear", "malvar", "ahd")}
        if compare:
            methods.update({f"{phase} {m}": [compare, m, path, target] for m in ("rcd", "lmmse")})

    # The quality run doubles as a warm-up. Rotate who runs first, and
    # verify every timed result against the exact file we scored.
    labels = list(methods)
    times = {label: [] for label in labels}
    hashes = {}
    for trial in range(6 if timed else 1):
        for label in labels:
            start = perf_counter()
            subprocess.run(methods[label], check=True)
            elapsed = perf_counter() - start
            if trial == 0:
                score(target, rgb, cfa, label)
            if timed:
                with target.open("rb") as f:
                    digest = hashlib.file_digest(f, "sha256").digest()
                if trial == 0:
                    hashes[label] = digest
                elif digest != hashes[label]:
                    raise ValueError(f"{label} output changed on trial {trial}")
                else:
                    times[label].append(elapsed)
            target.unlink()
        labels = labels[1:] + labels[:1]
    if timed:
        for label, runs in times.items():
            print(f"{label:15}  median {median(runs) * 1000:.1f} ms ({len(runs)} runs)", flush=True)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--cache", required=True, type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--fetch-only", action="store_true")
    mode.add_argument("--cli", type=Path)
    parser.add_argument("--compare", type=Path, metavar="RTPROCESS",
                        help="also compare RCD, LMMSE and three-pass X-Trans with the external helper")
    args = parser.parse_args()
    if args.compare and not args.cli:
        parser.error("--compare requires --cli")
    if args.fetch_only:
        args.cache.mkdir(exist_ok=True, parents=True)
    manifest = {s["id"]: s for s in read_samples()}
    paths = [sample_file(manifest[i], args.cache, args.fetch_only) for i in REFERENCES]
    if args.cli:
        cli = args.cli.resolve()
        compare = args.compare.resolve() if args.compare else None
        with TemporaryDirectory() as folder:
            folder = Path(folder)
            for path in paths:
                rgb = load_reference(path)
                print(f"#{path.stem} {rgb.shape[1]} x {rgb.shape[0]} linear RGB, full frame")
                for phase in ("RGGB", "GRBG", "GBRG", "BGGR"):
                    measure(cli, rgb, phase, folder, compare, timed=bool(compare) and phase == "RGGB")
                if compare:
                    measure(cli, rgb, XTRANS, folder, compare, timed=True)
                del rgb
            # A separate, deliberately difficult synthetic scene. Keeping the
            # saturated spokes exposes failures of directional interpolation.
            y, x = np.ogrid[-384:384, -384:384]
            green = 0.5 + 0.4 * np.tanh(7 * np.sin(48 * np.arctan2(y, x)))
            fan = np.stack([0.25 + green * 0.4, green, 0.35 + green * 0.25], axis=2)
            print("Synthetic colored spokes, full frame")
            rgb = np.rint(fan * 65535).astype(np.uint16)
            measure(cli, rgb, "RGGB", folder, compare)
            if compare:
                measure(cli, rgb, XTRANS, folder, compare)


if __name__ == "__main__":
    main()
