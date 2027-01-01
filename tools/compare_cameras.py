#!/usr/bin/env python3
"""Compare a folder of DNGs with LibRaw and the Adobe DNG SDK, offline.

Write one JSON object per file. Exit 1 for missing comparisons, raw differences
or unreadable images. RGB block errors are measurements, not pass thresholds.
See docs/cameras.md for dependencies, domains and examples.
"""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile

import numpy as np
import tifffile

from render_reference import opcodes, polynomial
from verify_display import blocks, controls
from verify_raw import build_reference
from verify_render import read_ppm16

ERRORS = (OSError, ValueError, KeyError, struct.error, subprocess.SubprocessError)


def run(*cmd, stdout=subprocess.PIPE):
    result = subprocess.run(cmd, stdout=stdout, stderr=subprocess.PIPE, timeout=300)
    if result.returncode:
        detail = (result.stderr or result.stdout or b"").decode(errors="replace").strip()
        raise ValueError(f"{Path(cmd[0]).name} exited {result.returncode}: {detail[-600:]}")
    return result.stdout


def difference(samples, reference):
    if samples.shape != reference.shape:
        raise ValueError(f"shape mismatch: moondng {samples.shape}, reference {reference.shape}")
    count, peak = 0, 0
    for y in range(0, len(samples), 128):
        a, b = samples[y:y+128], reference[y:y+128]
        changed = int(np.count_nonzero(a != b))
        if changed:
            count += changed
            peak = max(peak, float(np.abs(np.subtract(a, b, dtype=np.float64)).max()))
    return dict(differences=count, samples=samples.size, max_abs=peak)


def libraw_compare(binary, source, output, shape, *, stored=False, second=False):
    cmd = [binary, source, output] + (["--stored"] if stored else [])
    if second:
        cmd.append("--second")
    result = subprocess.run(cmd, text=True, capture_output=True, errors="replace", timeout=300)
    match = re.search(r"(\d+)x(\d+)x(\d+), pitch=\d+, differences=(\d+)/(\d+), max_abs=(\d+)",
                      result.stdout)
    if not match:
        raise ValueError(result.stderr.strip() or f"LibRaw exited {result.returncode}")
    width, height, channels, count, total, peak = map(int, match.groups())
    if (height, width, channels) != shape or total != height * width * channels:
        raise ValueError(f"LibRaw geometry {width}x{height}x{channels} differs from moondng {shape}")
    if result.returncode != int(count > 0):
        raise ValueError(f"unexpected LibRaw exit {result.returncode}")
    data = dict(differences=count, samples=total, max_abs=peak)
    if count:
        data["first"] = result.stderr.strip()
    return data


def jpeg_unpacked(source, info, samples, path):
    # LibRaw applies the three full-frame MapPolynomial curves while unpacking
    # Adobe's lossy RGB8 JPEG. Keep the original codes for SDK stage 1.
    with tifffile.TiffFile(source) as tif:
        pages = [*tif.pages, *(tif.pages[0].pages or [])]
        page = next((p for p in pages if p.offset == info["ifd_offset"]), None)
        if page is None:
            raise ValueError("cannot locate the lossy JPEG main image")
        curves = list(opcodes(page.tags, 51009))
    if len(curves) != 3 or samples.ndim != 3 or samples.shape[2] != 3 or samples.max() > 255:
        raise ValueError("expected RGB8 and three MapPolynomial curves for LibRaw")
    lut = np.empty((256, 3), dtype="<u2")
    for c, (op, flags, payload) in enumerate(curves):
        if op != 8 or flags & 1:
            raise ValueError("expected required MapPolynomial")
        area, coeffs = polynomial(payload)
        if area != (0, 0, *samples.shape[:2], c, 1, 1, 1):
            raise ValueError("expected one full-frame polynomial per channel")
        lut[:, c] = np.polynomial.polynomial.polyval(np.arange(256) / 255, coeffs).clip(0, 1) * 65535
    if not np.all(lut[1:] > lut[:-1]):
        raise ValueError("distinct JPEG codes map to the same LibRaw value")
    lut[samples, np.arange(3)].tofile(path)


def adobe(cli, sdk, source, work, samples):
    copy = work / "controlled.dng"
    added = controls(source, copy)
    result = {}
    try:
        run(sdk, "-ignoreEnhanced", "-1", work / "stage", "-16", "-tif", work / "ref", copy)
    except ERRORS as exc:
        # The SDK may have written stage 1 before rejecting the render.
        result["error"] = str(exc)
    if (work / "stage.tif").is_file():
        try:
            result["stage1"] = difference(samples, tifffile.imread(work / "stage.tif", maxworkers=1))
        except ERRORS as exc:
            result["stage1"] = {"error": str(exc)}
    elif "error" not in result:
        result["stage1"] = {"error": "SDK did not write stage 1"}
    if "error" not in result:
        try:
            result.update(render(cli, copy if added else source, work))
        except ERRORS as exc:
            result["error"] = str(exc)
    return result


def render(cli, source, work):
    ref = tifffile.imread(work / "ref.tif", maxworkers=1)
    h, w = ref.shape[:2]
    if ref.dtype != np.uint16 or ref.shape not in ((h, w), (h, w, 3)) or min(h, w) < 16:
        raise ValueError(f"unexpected SDK render {ref.shape}, {ref.dtype}")
    target = blocks(ref)
    del ref
    ppm = work / "render.ppm"
    run(cli, "develop", source, ppm, "--bits", "16", "--look", "on")
    rgb = blocks(read_ppm16(ppm, w, h))
    delta = np.abs(rgb - target).max(axis=2)
    med, p95 = np.percentile(delta, [50, 95])
    return dict(width=w, height=h, median=round(float(med), 5),
                p95=round(float(p95), 5))


def photo(source, cli, sdk, libraw, work, original=None):
    info = json.loads(run(cli, "info", source))
    result = {k: info[k] for k in ("make", "model", "width", "height", "bits", "sample_format",
                                   "compression", "bayer", "cfa_layout", "samples_per_pixel",
                                   "white_levels", "row_interleave_factor", "column_interleave_factor")}
    if info["bayer"] == "OtherCFA":
        result.update({k: info[k] for k in ("cfa_repeat_dim", "cfa_pattern", "cfa_plane_color")})
    h, w, c = info["height"], info["width"], info["samples_per_pixel"]
    shape = (h, w, c)
    floating = info["sample_format"] == 3
    dtype = np.dtype("<f4" if floating else "<u4" if info["bits"] > 16 else "<u2")
    raw = work / "samples.raw"
    run(cli, "raw", source, raw)
    if raw.stat().st_size != w * h * c * dtype.itemsize:
        raise ValueError("wrong byte count from moondng raw")
    samples = np.memmap(raw, dtype=dtype, mode="r", shape=(h, w) if c == 1 else shape)

    def compare(path):
        # A rewritten DNG can have different tags (and IFD offsets) from
        # its input. Use the map of the file that LibRaw is unpacking.
        ref = info if path == source else {}
        if path != source and path.suffix.lower() == ".dng":
            ref = json.loads(run(cli, "info", path))
        if ref.get("compression") == 34892:
            mapped = work / "mapped.raw"
            jpeg_unpacked(path, ref, samples, mapped)
            return dict(domain="MapPolynomial", **libraw_compare(libraw, path, mapped, shape))
        if floating:
            other = work / "libraw.f32"
            with other.open("w+b") as f:
                run(libraw, path, "-", "--float", stdout=f)
                f.seek(0)
                geometry = tuple(map(int, f.readline().split()))
                if geometry != shape:
                    raise ValueError(f"LibRaw geometry {geometry} differs from moondng {shape}")
                values = np.memmap(other, dtype="=f4", mode="r", offset=f.tell())
                return difference(samples, values.reshape(samples.shape))
        stored = ref.get("linearization_entries", 0) > 0
        if c == 2 and info["bayer"] != "NoCFA" and dtype == np.dtype("<u2"):
            # LibRaw exposes each CFA reading as a separate shot.
            plane = work / "reading.raw"
            readings = []
            for i in range(2):
                np.ascontiguousarray(samples[:, :, i]).tofile(plane)
                readings.append(libraw_compare(libraw, path, plane, (h, w, 1),
                                               stored=stored, second=i == 1))
            return dict(differences=sum(r["differences"] for r in readings), samples=samples.size,
                        max_abs=max(r["max_abs"] for r in readings), readings=readings)
        return libraw_compare(libraw, path, raw, shape, stored=stored)

    def record(name, action):
        try:
            result[name] = action()
        except ERRORS as exc:
            result[name] = {"error": str(exc)}

    record("libraw", lambda: compare(source))
    if original is not None:
        def compare_original():
            matches = [p for p in original.parent.iterdir()
                       if p.is_file() and p.stem == original.stem and p.suffix.lower() != ".xmp"]
            if len(matches) != 1:
                raise ValueError(f"expected one original for {original.stem}, found {len(matches)}")
            if matches[0].samefile(source):
                raise ValueError("the original and the converted DNG are the same file")
            return compare(matches[0])

        record("original", compare_original)
    record("adobe", lambda: adobe(cli, sdk, source, work, samples))
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--cli", type=Path, default="_build/native/release/build/cmd/moondng/moondng.exe")
    parser.add_argument("--sdk", default=os.environ.get("DNG_VALIDATE", "dng_validate"))
    parser.add_argument("--libraw-compare", type=Path,
                        help="prebuilt tools/libraw_compare.cpp, e.g. linked with the DNG SDK for JPEG XL")
    parser.add_argument("--originals", type=Path, help="same relative paths and stems, e.g. 42.NEF for 42.dng")
    args = parser.parse_args()
    files = sorted(p for p in args.directory.rglob("*") if p.is_file() and p.suffix.lower() == ".dng")
    if not files:
        parser.error("no DNG files found")
    if not shutil.which(args.cli.resolve()) or not shutil.which(args.sdk):
        parser.error("supply a built --cli and Adobe dng_validate via --sdk or DNG_VALIDATE")
    if args.libraw_compare and not shutil.which(args.libraw_compare.resolve()):
        parser.error("--libraw-compare must point to an executable")
    failed = False
    with tempfile.TemporaryDirectory() as tmp:
        binary = args.libraw_compare.resolve() if args.libraw_compare else build_reference(Path(tmp))
        for path in files:
            rel = path.relative_to(args.directory)
            row = {"file": str(rel)}
            try:
                with tempfile.TemporaryDirectory(dir=tmp) as folder:
                    original = args.originals / rel if args.originals else None
                    row.update(photo(path, args.cli.resolve(), args.sdk, binary, Path(folder), original))
                checks = [row["libraw"], row["adobe"].get("stage1", {})]
                if original:
                    checks.append(row["original"])
                failed |= "error" in row["adobe"] or any(c.get("differences") != 0 for c in checks)
            except ERRORS as exc:
                row["error"] = str(exc)
                failed = True
            print(json.dumps(row, ensure_ascii=False), flush=True)
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
