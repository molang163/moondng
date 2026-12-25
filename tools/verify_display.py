#!/usr/bin/env python3
"""Compare CC0 photographs with Adobe dng_validate 1.7.1, offline.

Report color differences, fail on unreadable images, unequal geometry or
pink whites. See docs/verification.md for the limits of this comparison.
"""
import argparse
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

import numpy as np
import tifffile

from verify_jxl import SAMPLES
from verify_raw import read_samples, sample_file
from verify_render import read_ppm16


def controls(source, copy):
    # Retain all original data offsets. Point the copy's TIFF header to a new
    # IFD0 with DefaultBlackRender=None and, only if absent, an identity
    # ProfileToneCurve. This prevents the SDK from adding its own defaults.
    shutil.copyfile(source, copy)
    with copy.open("r+b") as f:
        order = {b"II": "<", b"MM": ">"}[f.read(2)]
        version, offset = struct.unpack(order + "HI", f.read(6))
        if version != 42:
            raise ValueError("this photograph survey requires Classic TIFF")
        f.seek(offset)
        count, = struct.unpack(order + "H", f.read(2))
        entries = {}
        for _ in range(count):
            raw = f.read(12)
            tag, = struct.unpack_from(order + "H", raw)
            if tag in entries:
                raise ValueError(f"duplicate tag {tag} in IFD0")
            entries[tag] = raw
        next_ifd = f.read(4)
        if f.seek(0, 2) % 2:
            f.write(b"\0")
        entries[51110] = struct.pack(order + "HHII", 51110, 4, 1, 1)
        add_curve = 50940 not in entries
        if add_curve:
            entries[50940] = struct.pack(order + "HHII", 50940, 11, 4, f.tell())
            f.write(struct.pack(order + "4f", 0, 0, 1, 1))
        new = f.tell()
        f.write(struct.pack(order + "H", len(entries)))
        for tag in sorted(entries):
            f.write(entries[tag])
        f.write(next_ifd)
        f.seek(4)
        f.write(struct.pack(order + "I", new))
    return add_curve


def blocks(image):
    h, w = (n // 16 for n in image.shape[:2])
    data = image[:16*h, :16*w].reshape(h, 16, w, 16, -1)
    return data.mean((1, 3), dtype=np.float32) / 257


def compare(cli, sdk, source, folder):
    copy = folder / "controlled.dng"
    added = controls(source, copy)
    result = subprocess.run([sdk, "-ignoreEnhanced", "-16", "-tif", folder / "ref", copy],
                            text=True, capture_output=True)
    if result.returncode or not (folder / "ref.tif").is_file():
        raise ValueError(f"#{source.stem} SDK render failed\n{result.stderr}\n{result.stdout}")
    ref = tifffile.imread(folder / "ref.tif")
    if ref.dtype != np.uint16 or not (ref.ndim == 2 or (ref.ndim == 3 and ref.shape[2] == 3)):
        raise ValueError(f"unexpected SDK result {ref.shape}, {ref.dtype}")
    height, width = ref.shape[:2]
    target = blocks(ref)
    del ref

    def develop(path, *flags):
        out = folder / "result.ppm"
        subprocess.run([cli, "develop", path, out, "--bits", "16", *flags], check=True)
        result = blocks(read_ppm16(out, width, height))
        out.unlink()
        return result

    # If the source already has its own curve, keep its exact length. Some
    # cameras need end-of-file to recover a short final StripByteCount.
    rendered = develop(copy if added else source, "--look", "on")
    diff = np.abs(rendered - target).max(axis=2)
    med, p95, tail = np.percentile(diff, [50, 95, 99.9])
    report = f"#{source.stem} median={med:.4f} p95={p95:.4f} p99.9={tail:.4f}"
    white = target.min(axis=2) >= 250
    count = int(white.sum())
    failed = False
    if count >= 20:
        for label, flags in [("default", ()), ("look", ("--look", "on"))]:
            patches = develop(source, *flags)[white]
            r, g, b = patches.T
            pink = int(np.count_nonzero((r + b) / 2 - g > 6))
            darkest = patches.min(axis=1).mean()
            report += f" {label} pink={pink}/{count} mean_min={darkest:.2f}"
            failed |= pink > 0 or darkest < 250
    print(report, flush=True)
    return (count if count >= 20 else 0), failed


def main():
    photos = {s["id"]: s for s in read_samples() + read_samples("extra_samples.tsv") + SAMPLES
              if s.get("expected") != "reject-dct"}
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--dng-validate", type=Path, required=True)
    parser.add_argument("--sample", choices=photos, action="append")
    args = parser.parse_args()
    counts, failures = [], []
    for key in args.sample or photos:
        source = sample_file(photos[key], args.cache, False)
        with tempfile.TemporaryDirectory() as tmp:
            count, failed = compare(args.cli.resolve(), args.dng_validate.resolve(), source, Path(tmp))
        counts.append(count)
        if failed:
            failures.append(key)
    print(f"{len(counts)} photos, {sum(bool(n) for n in counts)} with {sum(counts)} white blocks")
    if failures:
        raise SystemExit("pink or dim whites: " + ", ".join(failures))


if __name__ == "__main__":
    main()
