#!/usr/bin/env python3
"""Verify required list 1 and optional list 2 shading against LibRaw sensor codes."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
import tifffile

from render_reference import numbers, opcodes, shading
from verify_raw import build_reference, read_samples, sample_file
from verify_render import compare_strip, read_ppm16


# The GR II corrects stored codes, the X100S corrects linear reference values.
SAMPLES = {"1955": (1, 0), "2644": (2, 1)}


def sensor(cli, source, folder, lens, width, height, orientation):
    ppm = folder / f"{source.stem}-{lens}.ppm"
    subprocess.run([cli, "develop", source, ppm, "--stage", "sensor", "--bits", "16",
                    "--tone", "linear", "--lens", lens], check=True)
    if orientation >= 5:
        image = read_ppm16(ppm, height, width).swapaxes(0, 1)
    else:
        image = read_ppm16(ppm, width, height)
    if orientation in (3, 4, 6, 7):
        image = image[::-1]
    if orientation in (2, 3, 7, 8):
        image = image[:, ::-1]
    return image


def check(cli, reference, source, folder):
    with tifffile.TiffFile(source) as tif:
        root = tif.pages[0]
        raw = next(p for p in root.pages if p.photometric == 32803 and not p.subfiletype)
        tags = raw.tags
        h, w = raw.shape
        top, left, bottom, right = tags.valueof("ActiveArea", (0, 0, h, w))
        x0, y0 = numbers(tags, "DefaultCropOrigin").astype(int)
        width, height = numbers(tags, "DefaultCropSize").astype(int)
        orientation = root.tags.valueof("Orientation", tags.valueof("Orientation", 1))
        black, = numbers(tags, "BlackLevel")
        white, = numbers(tags, "WhiteLevel")
        stage, expected_flags = SAMPLES[source.stem]
        (op, flags, payload), = opcodes(tags, 51008 if stage == 1 else 51009)
        if op != 3 or flags != expected_flags:
            raise ValueError(f"{source.name}: unexpected FixVignetteRadial placement or flags")

    data = subprocess.check_output([reference, source, "-", "--stored"])
    stored = np.frombuffer(data, np.uint16).reshape(h, w)
    for lens in ("off", "on"):
        label = f"#{source.stem} list {stage} --lens {lens}"
        image = sensor(cli, source, folder, lens, width, height, orientation)
        apply = lens == "on" or not flags & 1
        worst = {label: 0.}
        for start in range(y0, y0 + height, 96):
            end = min(start + 96, y0 + height)
            y, x = np.ogrid[start:end, x0:x0+width]
            codes = stored[y+top, x+left, None].astype(float)
            # List 1 uses the full raster and rounds back to unsigned integer codes.
            if stage == 1 and apply:
                gain = shading(payload, y+top, x+left, h, w)
                codes = np.floor(np.clip(codes * gain, 0, 65535) + .5)
            signal = np.clip((codes - black) / (white - black), 0, 1)
            # List 2 operates inside ActiveArea, before DefaultCrop and white balance.
            if stage == 2 and apply:
                signal *= shading(payload, y, x, bottom-top, right-left)
            compare_strip({label: image}, {label: signal}, worst, start, x0, y0)
        print(f"{label}: {width*height} pixels, max |code-ideal|={worst[label]:.6f}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--sample", choices=SAMPLES)
    args = parser.parse_args()
    samples = {s["id"]: s for s in read_samples()}
    with tempfile.TemporaryDirectory() as temp:
        folder = Path(temp)
        reference = build_reference(folder)
        for key in SAMPLES:
            if args.sample and args.sample != key:
                continue
            source = sample_file(samples[key], args.cache, False)
            with tempfile.TemporaryDirectory(dir=folder) as output:
                check(args.cli.resolve(), reference, source, Path(output))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
