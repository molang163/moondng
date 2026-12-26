#!/usr/bin/env python3
"""Compare real monochrome DNG renders with LibRaw sensor values and tifffile tags."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
import tifffile

from render_reference import numbers
from verify_raw import build_reference, read_samples, sample_file
from verify_render import compare_strip, natural, render


def check(cli, reference, source, folder):
    with tifffile.TiffFile(source) as tif:
        root = tif.pages[0]
        page = next(p for p in list(tif.pages) + list(root.pages or [])
                    if p.photometric == 34892 and not p.subfiletype and p.samplesperpixel == 1)
        h, w = page.shape
        tags = page.tags
        top, left, _, _ = numbers(tags, 50829, [0, 0, h, w]).astype(int)
        x0, y0 = numbers(tags, 50719, [0, 0]).astype(int)
        width, height = numbers(tags, 50720, [w, h]).astype(int)
        orientation = int(numbers(root.tags, 274, [1])[0])
        black, = numbers(tags, 50714, [0])
        white, = numbers(tags, 50717, [2**page.bitspersample - 1])
        ev = numbers(root.tags, 50730, [0])[0] + numbers(root.tags, 51109, [0])[0]
        if any(t in tags for t in (50712, 50715, 50716, 51008, 51009, 51022)):
            raise ValueError("expected constant black and no additional corrections")
    data = subprocess.check_output([reference, source, "-"])
    values = np.frombuffer(data, np.uint16).reshape(h, w)
    outputs = render(cli, source, folder, width, height, orientation, False, False)
    worst = dict.fromkeys(outputs, 0.)
    for y in range(0, height, 96):
        row = top + y0 + y
        gray = values[row:row + min(96, height-y), left+x0:left+x0+width, None]
        gray = np.clip((gray - black) / (white - black), 0, 1)
        rgb = np.repeat(gray, 3, axis=-1)
        linear = rgb * 2**ev
        display = linear
        if ev < 0:
            display = linear + (1 - 2**ev) * np.maximum(0, (rgb - .25) / .75)**2
        ideal = dict(sensor=rgb, demosaic=rgb, balanced=rgb, srgb=linear, default=natural(display))
        compare_strip(outputs, ideal, worst, y0+y, x0, y0)
    print(f"{source.name}: {width}x{height}, 5 stages, max |code-ideal| {max(worst.values()):.6f}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--scanners", action="store_true",
                        help="check the Plustek scans from the extra regression set")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as folder:
        reference = build_reference(Path(folder))
        for sample in read_samples("compat_samples.tsv" if args.scanners else "samples.tsv"):
            if sample["expected"] == "mono":
                source = sample_file(sample, args.cache, False)
                with tempfile.TemporaryDirectory(dir=folder) as output:
                    check(args.cli.resolve(), reference, source, Path(output))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
