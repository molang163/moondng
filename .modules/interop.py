#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Check the local archives against libjpeg-turbo 3, pydicom and djxl."""

import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

import imagecodecs
import numpy as np
import pydicom
from pydicom.encaps import encapsulate, generate_frames

from check import HERE, TARGETS, moon, unpack

TOOLS = HERE.parent / "tools"
sys.path.insert(0, str(TOOLS))
from verify_ljpeg import check, compare, synthetic  # noqa: E402


def prepare(root):
    for name in ("ljpeg", "jxl"):
        unpack(name, root)
    app = root / "app"
    app.mkdir()
    (app / "moon.mod").write_text(
        'name = "sample/probes"\n\nversion = "0.1.0"\n\n'
        'import {\n  "molang163/jxl@0.1.0",\n  "molang163/ljpeg@0.1.0",\n}\n'
    )
    # Use exactly the SOF3 driver used by tools/verify_ljpeg.py.
    src = TOOLS / "verify_ljpeg"
    (app / "sof3").mkdir()
    shutil.copyfile(src / "main.mbt", app / "sof3/main.mbt")
    pkg = (src / "moon.pkg").read_text().replace("molang163/moondng/ljpeg", "molang163/ljpeg")
    (app / "sof3/moon.pkg").write_text(pkg)
    shutil.copytree(HERE / "probe", app / "probe")
    moon(root, "work", "init", "app", "ljpeg", "jxl")
    return app


def driver(root, target, name):
    path = root / "_build" / target / "release/build/sample/probes" / name
    exe = path / f"{name}.{TARGETS[target]}"
    return (["moonrun"] if target == "wasm" else []) + [exe]


def dicom_frame(data):
    # DICOM items have even lengths. Only remove the fill byte after EOI.
    frame, = generate_frames(data, number_of_frames=1)
    return frame[:-1] if frame.endswith(b"\xff\xd9\x00") else frame


def read_fixture(path):
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    if digest != "1978d4f058e52d3239fae33f261b3dc74605fdd9f89031fffd57bea6218d0dbf":
        raise ValueError(f"unexpected DICOM SHA-256: {digest}")
    ds = pydicom.dcmread(path)
    if ds.file_meta.TransferSyntaxUID != "1.2.840.10008.1.2.4.70":
        raise ValueError("expected JPEG Lossless, Process 14, Selection Value 1")
    frame = dicom_frame(ds.PixelData)
    shape = (ds.Columns, ds.Rows, ds.SamplesPerPixel, ds.BitsStored, 1, 0)
    pixels = imagecodecs.jpeg8_decode(frame, colorspace="UNKNOWN", outcolorspace="UNKNOWN")
    return frame, pixels, shape


def dicom(codec, frame, pixels, shape):
    with TemporaryDirectory() as tmp:
        encoded, _ = check(codec, tmp, frame, pixels, shape)
    # Rewrap the newly encoded frame to exercise even-byte padding too.
    restored = dicom_frame(encapsulate([encoded]))
    if restored != encoded:
        raise ValueError("DICOM frame changed during encapsulation")
    with TemporaryDirectory() as tmp:
        check(codec, tmp, restored, pixels, shape)
    print(f"DICOM: {shape[:4]}, {pixels.size:,} samples, {len(encoded):,} re-encoded bytes")


def read_pnm(data, w, h, channels, bits):
    magic, size, high, codes = data.split(b"\n", 3)
    expected = (b"P5" if channels == 1 else b"P6", f"{w} {h}".encode(), str((1 << bits) - 1).encode())
    if (magic, size, high) != expected:
        raise ValueError(f"unexpected PNM header: {magic}, {size}, {high}, expected {expected}")
    return np.frombuffer(codes, dtype="u1" if bits == 8 else ">u2")


def check_transfer(path, linear):
    info = subprocess.check_output(["jxlinfo", "-v", path], text=True)
    expected = "Linear" if linear else "sRGB"
    if f"Transfer function: {expected}" not in info.splitlines():
        raise ValueError(f"expected {expected} transfer function in {info!r}")


def jxl_cases():
    rng = np.random.default_rng(20261230)
    for bits in range(8, 17):
        for c in (1, 3):
            for w, h in [(1, 1), (31, 25), (257, 1), (1, 257), (513, 259)]:
                x = rng.integers(1 << bits, size=(h, w, c), dtype="<u2")
                x[0, 0] = 0
                x[-1, -1] = (1 << bits) - 1
                yield x, bits, False
    # Correlated RGB for the reversible transform. Also exercise the
    # 9/13/18-bit dimension boundaries and multiple LF groups.
    for w, h in [(256, 256), (512, 3), (2049, 263), (8192, 1), (3, 8193), (262144, 1)]:
        x = rng.integers(65536, size=(h, w, 1), dtype="<u2")
        yield np.repeat(x, 3, axis=2), 16, True
    yield np.zeros((257, 513, 1), dtype="<u2"), 12, True


def jxl(codec):
    count = total = 0
    for pixels, bits, linear in jxl_cases():
        h, w, c = pixels.shape
        with TemporaryDirectory() as tmp:
            src, out = Path(tmp) / "in.u16", Path(tmp) / "out.jxl"
            pixels.tofile(src)
            shape = [w, h, c, bits, int(linear)]
            subprocess.run([*codec, src, out, *map(str, shape)], check=True)
            check_transfer(out, linear)
            pnm = subprocess.check_output([
                "djxl", out, "-", "--output_format=pnm", "--quiet",
                "--num_threads=1", "--bits_per_sample=0",
            ])
            compare(read_pnm(pnm, w, h, c, bits), pixels, f"djxl {shape}")
        count += 1
        total += pixels.size
    print(f"djxl and jxlinfo: {count} images, {total:,} samples")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dicom", type=Path, help="pydicom-data JPGLosslessP14SV1_1s_1f_8b.dcm")
    args = parser.parse_args()
    fixture = read_fixture(args.dicom)
    version = imagecodecs.jpeg8_version()
    if "libjpeg_turbo 3." not in version:
        raise SystemExit(f"expected libjpeg-turbo 3, got {version}")
    print(version, "pydicom", pydicom.__version__)
    subprocess.run(["djxl", "--version"], check=True)
    with TemporaryDirectory() as tmp:
        root = Path(tmp).resolve()
        app = prepare(root)
        for target in ("native", "wasm"):
            print(target, flush=True)
            moon(app, "build", "--frozen", "--target", target, "--release", "-j", "1")
            codec = driver(root, target, "sof3")
            synthetic(codec)
            dicom(codec, *fixture)
            jxl(driver(root, target, "probe"))


if __name__ == "__main__":
    main()
