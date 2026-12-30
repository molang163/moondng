#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Compare the isolated Native codecs to libjpeg-turbo and libjxl on Linux."""

import hashlib
import os
from pathlib import Path
import shutil
import statistics
import subprocess
from tempfile import TemporaryDirectory

import imagecodecs
import numpy as np

from interop import HERE, compare, driver, moon, prepare, read_pnm


def expected(channels):
    y, x = np.ogrid[:1536, :2048]
    noise = ((x * 151 + y * 731) ^ (x * y * 11)) & 255
    return np.stack([((x * 29 + y * 17 + c * 257) ^ noise).astype("u2")
                     for c in range(channels)], axis=2)


def verify(op, path, pixels):
    # The decode programs check each sample in memory after stopping the timer.
    if op == "encode":
        actual = imagecodecs.jpeg8_decode(path.read_bytes(), colorspace="UNKNOWN",
                                         outcolorspace="UNKNOWN")
    else:
        pnm = subprocess.check_output([
            "djxl", path, "-", "--output_format=pnm", "--quiet",
            "--bits_per_sample=0", "--num_threads=1",
        ])
        h, w, c = pixels.shape
        actual = read_pnm(pnm, w, h, c, 16)
    compare(actual, pixels, path.name)


def run(root, channels, native, ref):
    pixels = expected(channels)
    # Feed each pair of decoders the same file from the reference encoder.
    inputs = {"decode": root / f"encode-C-{channels}.jpg",
              "read-jxl": root / f"jxl3-C3-{channels}.jxl"}
    for ops in [
        {"MoonBit": "encode", "C": "encode"},
        {"MoonBit": "decode", "C": "decode"},
        {"MoonBit": "jxl", "C3": "jxl3", "C7": "jxl7"},
        {"MoonBit": "read-jxl", "C": "read-jxl"},
    ]:
        times = {label: [] for label in ops}
        peaks = {label: [] for label in ops}
        files = {}
        for i in range(6):  # warm-up plus five measured runs in separate processes
            labels = list(ops)
            shift = i % len(labels)
            for label in labels[shift:] + labels[:shift]:
                op = ops[label]
                exe = native if label == "MoonBit" else ref
                path = root / f"{op}-{label}-{channels}.jpg"
                if op in inputs:
                    path = inputs[op]
                elif op.startswith("jxl"):
                    path = path.with_suffix(".jxl")
                text = subprocess.check_output([exe, op, str(channels), path], text=True)
                us, memory = text.splitlines()
                name, peak, unit = memory.split()
                if name != "VmHWM:" or unit != "kB" or int(peak) <= 0 or not float(us) > 0:
                    raise ValueError(text)
                result = (path.stat().st_size, hashlib.sha256(path.read_bytes()).digest())
                if i == 0:
                    if op not in inputs:
                        verify(op, path, pixels)
                    files[label] = result
                else:
                    if result != files[label]:
                        raise ValueError(f"{path.name} changed on run {i}")
                    times[label].append(float(us) / 1000)
                    peaks[label].append(int(peak))
                if op not in inputs and (i < 5 or path not in inputs.values()):
                    path.unlink()
        for label, op in ops.items():
            print(channels, op, label, f"{statistics.median(times[label]):.2f} ms",
                  f"{max(peaks[label]) / 1024:.2f} MiB", f"{files[label][0]:,} bytes", flush=True)


def main():
    cpu = min(os.sched_getaffinity(0))
    os.sched_setaffinity(0, {cpu})
    print("CPU", cpu, "libjpeg / libjxl versions:", flush=True)
    subprocess.run(["pkg-config", "--modversion", "libjpeg", "libjxl"], check=True)
    with TemporaryDirectory() as tmp:
        root = Path(tmp).resolve()
        app = prepare(root)
        shutil.copytree(HERE / "bench", app / "bench")
        moon(app, "build", "bench", "--target", "native", "--release", "--frozen", "-j", "1")
        native, = driver(root, "native", "bench")
        ref = root / "reference"
        flags = subprocess.check_output(
            ["pkg-config", "--cflags", "--libs", "libjpeg", "libjxl"], text=True
        ).split()
        subprocess.run(["cc", "-std=c11", "-O3", "-o", ref, HERE / "reference.c", *flags], check=True)
        for channels in (1, 3):
            run(root, channels, native, ref)


if __name__ == "__main__":
    main()
