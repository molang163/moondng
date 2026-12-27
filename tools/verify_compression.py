#!/usr/bin/env python3
"""Compare synthetic DNGs to independent encoders and decoders on four targets.

From the repository root, run moon build --release --target all, then
python3 tools/verify_compression.py [--full]. Requires NumPy, tifffile,
imagecodecs, libjpeg-turbo's cjpeg, Node and moonrun. The full suite also
uses djxl for floating-point output. No photos or downloads.
"""
import argparse
from collections import Counter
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


def adobe_stage1(validator, path, counts):
    """Compare the optional SDK output with the already verified native bytes."""
    with tifffile.TiffFile(path) as tif:
        page = tif.pages[0]
        bits = page.bitspersample
        dtype = "<f4" if page.sampleformat == 3 else "<u4" if bits == 32 else "<u2"
        group = {1: "Levels" if path.name.startswith("levels-") else "Uncompressed",
                 7: "SOF3", 8: "Deflate", 34892: "DCT", 52546: "JPEG XL"}[page.compression]
        stride = {34892: 2, 34893: 4, 34894: 2, 34895: 4}.get(page.predictor, 1)
        short_group = not page.is_tiled and page.imagewidth % stride != 0
        planar = page.planarconfig == 2
    sdk = subprocess.run([validator, "-1", path.with_suffix(""), path], capture_output=True, text=True)
    output = path.with_suffix(".tif")
    if sdk.returncode == 106 and not output.exists():
        if planar and "Unsupported PlanarConfiguration" in sdk.stderr:
            counts[group, "rejected planar storage"] += 1
            return
        if group == "Levels" and "LinearizationTable count" in sdk.stderr:
            counts[group, "rejected table length"] += 1
            return
        if path.stem in ("sof3-shared", "sof3-multiscan", "sof3-components-5", "sof3-components-255"):
            counts[group, "rejected shared tables or multiple scans"] += 1
            return
    if sdk.returncode or "*** Error" in sdk.stderr + sdk.stdout:
        raise ValueError(f"{path.name}: {sdk.stderr} {sdk.stdout}")
    actual = np.fromfile(path.with_suffix(".raw"), dtype)
    ref = tifffile.imread(output, maxworkers=1).astype(dtype).ravel()
    if actual.size != ref.size:
        raise ValueError(f"{path.name}: Adobe returned {ref.size} values, expected {actual.size}")
    if ref.tobytes() == actual.tobytes():
        counts[group, "exact"] += 1
        return
    if path.stem == "sof3-predictor-5" or path.stem.startswith("sof3-pt-"):
        shift = 2 if path.stem == "sof3-predictor-5" else bits - 1
        if np.array_equal(ref.astype("u4") << shift, actual):
            counts[group, "exact after point transform"] += 1
            return
    if group == "JPEG XL" and 8 < bits < 16:
        if np.array_equal(np.rint(ref.astype(float) * ((1 << bits) - 1) / 65535), actual):
            counts[group, "exact after rescaling"] += 1
            return
    if group == "Deflate" and short_group:
        counts[group, "different with partial predictor group"] += 1
        return
    if path.name == "jxl-lossy-rgb8.dng" and np.abs(actual.astype(int) - ref).max() == 1:
        counts[group, "different by one"] += 1
        return
    raise ValueError(f"{path.name}: unexpected difference from Adobe stage 1")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--full", action="store_true", help="expand layouts, sampling and precision combinations")
    parser.add_argument("--dng-validate", help="also report stage 1 comparisons with Adobe DNG SDK 1.7.1")
    args = parser.parse_args()
    full = args.full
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
        if args.dng_validate:
            counts = Counter()
            for path in paths:
                adobe_stage1(args.dng_validate, path, counts)
            for (group, result), count in sorted(counts.items()):
                print(f"Adobe {group}: {count} {result}", flush=True)
        for i in range(0, len(paths), 256):
            subprocess.run(["node", "tools/verify_backends.mjs", "--samples", *paths[i:i+256]], check=True)
        print(f"{len(paths)} DNGs matched on native, wasm, wasm-gc and js")


if __name__ == "__main__":
    main()
