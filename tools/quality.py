#!/usr/bin/env python3
"""Controlled re-mosaicing tests on full-color CC0 photographs.

Only tifffile and imagecodecs read the LinearRaw references. The CLI reads
the original test mosaics made below.
"""
from argparse import ArgumentParser
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

import numpy as np
import tifffile

from verify_raw import read_samples, sample_file
from render_reference import numbers
from verify_render import read_ppm16

REFERENCES = ("1031", "4264", "6728", "6734")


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


def measure(cli, rgb, phase, folder):
    height, width = rgb.shape[:2]
    cfa = np.array(["RGB".index(c) for c in phase]).reshape(2, 2)
    raw = np.empty((height, width), np.uint16)
    for (y, x), c in np.ndenumerate(cfa):
        raw[y::2, x::2] = rgb[y::2, x::2, c]
    path = folder / "simulated.dng"
    tifffile.imwrite(path, raw, photometric=32803, metadata=None, extratags=[
        (50706, "B", 4, (1, 4, 0, 0), False), (33421, "H", 2, (2, 2), False),
        (33422, "B", 4, tuple(cfa.ravel()), False),
    ])
    for method in ("bilinear", "malvar", "ahd"):
        target = folder / (method + ".ppm")
        subprocess.run([cli, "develop", path, target, "--stage", "demosaic",
                        "--tone", "linear", "--bits", "16", "--algorithm", method], check=True)
        result = read_ppm16(target, width, height)
        for (y, x), c in np.ndenumerate(cfa):
            if not np.array_equal(result[y::2, x::2, c], raw[y::2, x::2]):
                raise ValueError(f"{phase} {method} changed a measured site")
        delta = (result.astype(float) - rgb) / 65535
        psnr = -10 * np.log10(np.mean(delta**2))
        # RMS error of red-green and blue-green differences in linear code units.
        chroma = np.sqrt(np.mean(np.diff(delta, axis=2)**2))
        print(f"{phase} {method:10}  PSNR {psnr:.3f} dB  chroma RMSE {chroma:.6f}", flush=True)
        del result, delta
        target.unlink()


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--cache", required=True, type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--fetch-only", action="store_true")
    mode.add_argument("--cli", type=Path)
    args = parser.parse_args()
    if args.fetch_only:
        args.cache.mkdir(exist_ok=True, parents=True)
    manifest = {s["id"]: s for s in read_samples()}
    paths = [sample_file(manifest[i], args.cache, args.fetch_only) for i in REFERENCES]
    if args.cli:
        with TemporaryDirectory() as folder:
            for path in paths:
                rgb = load_reference(path)
                print(f"#{path.stem} {rgb.shape[1]} x {rgb.shape[0]} linear RGB, full frame")
                for phase in ("RGGB", "GRBG", "GBRG", "BGGR"):
                    measure(args.cli.resolve(), rgb, phase, Path(folder))
                del rgb
            # A separate, deliberately difficult synthetic scene. Keeping the
            # saturated spokes exposes failures of directional interpolation.
            y, x = np.ogrid[-384:384, -384:384]
            green = 0.5 + 0.4 * np.tanh(7 * np.sin(48 * np.arctan2(y, x)))
            fan = np.stack([0.25 + green * 0.4, green, 0.35 + green * 0.25], axis=2)
            print("Synthetic colored spokes, full frame")
            measure(args.cli.resolve(), np.rint(fan * 65535).astype(np.uint16), "RGGB", Path(folder))


if __name__ == "__main__":
    main()
