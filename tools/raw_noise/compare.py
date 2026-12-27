# SPDX-License-Identifier: Apache-2.0
"""Measure camera-linear error and wall time on the six held-out crops."""

import argparse
import json
import math
import os
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

import numpy as np
import tifffile

MODES = (
    "none",
    "edit0",
    "edit",
    "raw",
    "estimate",
    "lib-none",
    "lib-fbdd1",
    "lib-fbdd2",
    "lib-wavelet",
)


def run(args, src, dst, mode):
    exe = args.libraw if mode.startswith("lib-") else args.moon
    start = time.perf_counter_ns()
    proc = subprocess.run(
        [exe, src, dst, mode.removeprefix("lib-")], stderr=subprocess.PIPE, check=False
    )
    ms = (time.perf_counter_ns() - start) / 1e6
    if proc.returncode:
        raise RuntimeError(f"{proc.args}: {proc.stderr.decode()}")
    data = dst.read_bytes()
    dst.unlink()
    header = b"P6\n256 256\n65535\n"
    if not data.startswith(header):
        raise ValueError(f"unexpected PPM from {proc.args}")
    return np.frombuffer(data, ">u2", offset=len(header)).reshape(256, 256, 3), ms


def metrics(img, ref):
    err = (img.astype(float) - ref)[16:-16, 16:-16] / 65535
    psnr = -10 * math.log10(np.mean(err**2))
    chroma = 1000 * np.sqrt(np.mean(np.diff(err, axis=2) ** 2))
    return psnr, chroma


def compare(args, row, tmp):
    if row["input_frame"] in row["reference_frames"]:
        raise ValueError("input used in reference")
    src = args.samples / row["input"]
    ref = args.samples / row["ref"]
    dst = tmp / "render.ppm"
    moon = run(args, ref, dst, "none")[0]
    lib = run(args, ref, dst, "lib-none")[0]
    images = {mode: run(args, src, dst, mode)[0] for mode in MODES}
    np.testing.assert_array_equal(images["none"], images["edit0"])
    # Hide only NoiseProfile in a private copy. Automatic fallback must match
    # the forced estimate. Keep the measured input and the original untouched.
    with tifffile.TiffFile(src) as tf:
        tag = tf.pages[0].tags[51041]
        offset, order = tag.offset, tf.byteorder
    buf = bytearray(src.read_bytes())
    buf[offset : offset + 2] = (65000).to_bytes(2, "little" if order == "<" else "big")
    missing = tmp / "missing.dng"
    missing.write_bytes(buf)
    np.testing.assert_array_equal(images["estimate"], run(args, missing, dst, "raw")[0])
    if np.array_equal(images["raw"], images["estimate"]):
        raise ValueError("NoiseProfile has no effect")
    times = {mode: [] for mode in MODES}
    for n in range(args.rounds):
        i = n % len(MODES)
        for mode in MODES[i:] + MODES[:i]:
            img, ms = run(args, src, dst, mode)
            np.testing.assert_array_equal(images[mode], img)
            times[mode].append(ms)
    for mode, img in images.items():
        own = lib if mode.startswith("lib-") else moon
        psnr, chroma = metrics(img, own)
        common = metrics(img, moon)[0]
        ms = statistics.median(times[mode]) if times[mode] else float("nan")
        print(f"{row['id']}\t{mode}\t{psnr:.4f}\t{chroma:.4f}\t{common:.4f}\t{ms:.3f}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("samples", type=Path)
    parser.add_argument("moon", type=Path)
    parser.add_argument("libraw", type=Path)
    parser.add_argument("--rounds", type=int, default=len(MODES))
    args = parser.parse_args()
    os.environ["OMP_NUM_THREADS"] = "1"
    print("crop\tmode\tpsnr_db\tchroma_x1000\tcommon_db\tmedian_ms")
    with tempfile.TemporaryDirectory() as d:
        for row in json.loads((args.samples / "manifest.json").read_text()):
            compare(args, row, Path(d))
