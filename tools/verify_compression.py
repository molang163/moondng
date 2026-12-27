#!/usr/bin/env python3
"""Compare synthetic DNGs to independent encoders and decoders on four targets.

From the repository root, run moon build --release --target all, then
python3 tools/verify_compression.py [--full]. Requires NumPy, tifffile,
imagecodecs, libjpeg-turbo's cjpeg, Node and moonrun. The full suite also
uses djxl for floating-point output. No photos or downloads.
"""
import argparse
import io
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np
import tifffile

import audit_jxl
import audit_lossy
import audit_numeric
import audit_sof3


CLI = Path("_build/native/release/build/cmd/moondng/moondng.exe")


def check_rounding(path, actual):
    # djxl's fast 8-bit path and rounding its floating output can
    # disagree. Require the latter to match exactly for this image.
    with tifffile.TiffFile(path) as tif:
        page = tif.pages[0]
        tif.filehandle.seek(page.dataoffsets[0])
        stream = tif.filehandle.read(page.databytecounts[0])
    data = subprocess.check_output(
        ["djxl", "-", "-", "--output_format=npy", "--num_threads=0", "--quiet"],
        input=stream)
    floats = np.load(io.BytesIO(data))
    rounded = np.rint(np.clip(floats, 0, 1) * 255).astype("<u2")
    if rounded.tobytes() != actual:
        raise ValueError(f"{path.name}: different from rounded djxl float output")
    print(f"{path.name}: {rounded.size} codes match rounded djxl float output")


def compare(path, expected, *, full=False):
    out = path.with_suffix(".raw")
    subprocess.run([CLI, "raw", path, out], check=True)
    actual = out.read_bytes()
    if len(actual) != len(expected):
        raise ValueError(f"{path.name}: {len(actual)} bytes, expected {len(expected)}")
    # Only the 8-bit lossy XYB fixture permits a one-code rounding difference
    # from libjxl. All MoonBit targets must still agree byte for byte.
    if path.name == "jxl-lossy-rgb8.dng":
        if full:
            check_rounding(path, actual)
        delta = np.frombuffer(actual, "<u2").astype(int) - np.frombuffer(expected, "<u2")
        peak = np.abs(delta).max()
        print(f"{path.name}: {np.count_nonzero(delta)}/{delta.size} codes differ, max {peak}")
        if peak == 1:
            return False
    if actual == expected:
        return True
    i = next(i for i, (a, b) in enumerate(zip(actual, expected)) if a != b)
    raise ValueError(f"{path.name} byte {i}: got {actual[i]:#04x}, expected {expected[i]:#04x}")


def check_hints(path):
    info = json.loads(subprocess.check_output([CLI, "info", path]))
    with tifffile.TiffFile(path) as tif:
        fields = tif.pages[0].tags
        for tag, key in [(52553, "jxl_distance"), (52554, "jxl_effort"), (52555, "jxl_decode_speed")]:
            if info.get(key) != fields.valueof(tag):
                raise ValueError(f"{path.name}: incorrect {key}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--full", action="store_true", help="expand layouts, sampling and precision combinations")
    full = parser.parse_args().full
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        suites = {"SOF3": audit_sof3.cases(folder, full), "DCT": audit_lossy.cases(folder, full),
                  "JPEG XL": audit_jxl.cases(folder, full), "Numeric": audit_numeric.cases(folder, full),
                  "Levels": audit_numeric.levels(folder, full, CLI)}
        paths = []
        for name, cases in suites.items():
            exact = count = 0
            for path, expected in cases:
                if name == "JPEG XL":
                    check_hints(path)
                exact += compare(path, expected, full=full)
                count += 1
                paths.append(path)
            if not count:
                raise ValueError(f"{name}: no cases")
            print(f"{name}: {exact}/{count} exact vs reference", flush=True)
        for i in range(0, len(paths), 256):
            subprocess.run(["node", "tools/verify_backends.mjs", "--samples", *paths[i:i+256]], check=True)
        print(f"{len(paths)} DNGs matched on native, wasm, wasm-gc and js")


if __name__ == "__main__":
    main()
