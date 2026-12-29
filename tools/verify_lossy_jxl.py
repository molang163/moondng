#!/usr/bin/env python3
"""Compare lossy DNG output with Adobe at its chosen distance.

Requires the release CLI, Adobe dng_validate 1.7.1, tools/libraw_compare.cpp
built with MOONDNG_USE_DNGSDK, NumPy, tifffile and imagecodecs. Inputs are
read-only. The default exit status checks both total bytes and rendered RMSE.
"""
import argparse
from hashlib import md5
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from time import perf_counter

import imagecodecs
import numpy as np
import tifffile

from verify_convert import describe, images, raster, rendered_preview, run


def render(sdk, source, dest, warnings):
    run(sdk, "-ignoreEnhanced", "-16", "-tif", dest, source, warnings=warnings)
    pixels = tifffile.memmap(dest, mode="r")
    if pixels.dtype != np.uint16 or pixels.ndim != 3 or pixels.shape[2] != 3:
        raise ValueError(f"expected 16-bit RGB render, got {pixels.shape}, {pixels.dtype}")
    return pixels


def errors(a, b):
    if a.shape != b.shape:
        raise ValueError(f"image dimensions differ: {a.shape} vs {b.shape}")
    total = 0
    peak = 0
    for y in range(0, len(a), 128):
        delta = a[y:y+128].astype(np.int32) - b[y:y+128]
        total += int(np.square(delta, dtype=np.int64).sum())
        peak = max(peak, int(np.abs(delta).max()))
    return dict(rmse=(total / a.size)**0.5, peak=peak)


def main_page(tif, info):
    page, = [p for _, p in images(tif.pages) if p.offset == info["ifd_offset"]]
    if page.compression != 52546 or not page.is_tiled or not page.tags.valueof(52553, 0) > 0:
        raise ValueError("missing tiled lossy JPEG XL or JXLDistance")
    return page


def check_tiles(output, info, distance, stage1):
    """Compare libjxl in file order with the SDK's de-interleaved stage 1."""
    digest = md5(usedforsecurity=False)
    peak = 0
    with tifffile.TiffFile(output) as tif:
        page = main_page(tif, info)
        if page.tags.valueof(52553) != np.float32(distance):
            raise ValueError("wrong JXLDistance")
        h, w = page.tilelength, page.tilewidth
        height, width, planes = stage1.shape
        across = (width + w - 1) // w
        if len(page.dataoffsets) != across * ((height + h - 1) // h):
            raise ValueError("unexpected tile count")
        row, col = (page.tags.valueof(tag, 1) for tag in (50975, 52547))
        ys = np.concatenate([np.arange(i, height, row) for i in range(row)])
        xs = np.concatenate([np.arange(i, width, col) for i in range(col)])
        for k, (off, size) in enumerate(zip(page.dataoffsets, page.databytecounts, strict=True)):
            tif.filehandle.seek(off)
            tile = tif.filehandle.read(size)
            digest.update(md5(tile, usedforsecurity=False).digest())
            block = imagecodecs.jpegxl_decode(tile, numthreads=1)
            if block.dtype != np.uint16 or block.shape != ((h, w) if planes == 1 else (h, w, planes)):
                raise ValueError(f"libjxl decoded tile {k} with wrong precision or dimensions")
            y, x = divmod(k, across)
            ref = stage1[np.ix_(ys[y*h:(y+1)*h], xs[x*w:(x+1)*w])]
            values = block.reshape(h, w, planes)[:len(ref), :ref.shape[1]]
            peak = max(peak, errors(ref, values)["peak"])
        if tif.pages[0].tags.valueof(51111) != digest.digest():
            raise ValueError("NewRawImageDigest mismatch")
        previews = [p for path, p in images(tif.pages)
                    if path[0] == 0 and len(path) <= 2 and rendered_preview(p)]
        if not previews or any(max(p.imagewidth, p.imagelength) > 1600 for p in previews):
            raise ValueError("missing or oversized preview")
        return dict(tiles=len(page.dataoffsets), libjxl_peak=peak, digest=digest.hexdigest(),
                    preview_bytes=sum(sum(p.databytecounts) for p in previews))


def readback(args, output, info, distance, folder):
    warnings = set()
    stage1 = raster(args, "adobe", output, info, folder / "stage.raw", warnings)
    row = check_tiles(output, info, distance, stage1)
    raw = raster(args, "raw", output, info, folder / "moondng.raw", warnings)
    row["moondng"] = errors(stage1, raw)
    # Inverse XYB uses floating point. A rounding difference on either
    # side of a half-integer must not mask a wrong tile or channel.
    if row["libjxl_peak"] > 1 or row["moondng"]["peak"] > 1:
        raise ValueError(f"stage 1 differs from Adobe by more than one 16-bit code: {row}")
    # libraw_compare consumes little-endian words and checks its entire
    # unpacked result against them. LibRaw uses the SDK for JPEG XL.
    expected = folder / "expected.raw"
    stage1.astype("<u2", copy=False).tofile(expected)
    run(args.libraw, output, expected, "--stored", warnings=warnings)
    row["libraw_values"] = int(stage1.size)
    return row, warnings


def compare_output(args, source, output, ref, folder):
    before = describe(args.cli, source)
    after = describe(args.cli, output)
    adobe = describe(args.cli, ref)
    for key in ("width", "height", "samples_per_pixel", "orientation", "make", "model"):
        if before[key] != after[key]:
            raise ValueError(f"converted {key} changed")
    if after["bits"] != 16 or after["sample_format"] != 1:
        raise ValueError("expected unsigned 16-bit samples")
    with tifffile.TiffFile(ref) as tif:
        distance = main_page(tif, adobe).tags.valueof(52553)
    row, warnings = readback(args, output, after, distance, folder)
    old = set()
    original = render(args.sdk, source, folder / "source.tif", old)
    expected = render(args.sdk, ref, folder / "adobe.tif", set())
    actual = render(args.sdk, output, folder / "result.tif", warnings)
    if warnings - old:
        raise ValueError(f"new diagnostics: {sorted(warnings-old)}")
    a = errors(original, expected)["rmse"]
    b = errors(original, actual)["rmse"]
    row.update(source=source.name, distance=distance, original=before["bytes"],
               output=after["bytes"], adobe=adobe["bytes"],
               ratio=after["bytes"]/adobe["bytes"], payload=after["payload"],
               adobe_payload=adobe["payload"], payload_ratio=after["payload"]/adobe["payload"],
               adobe_rmse8=a/257, rmse8=b/257, passed=b <= a and after["bytes"] <= 1.25*adobe["bytes"])
    return row


def check(args, source, folder):
    ref = folder / "ref.dng"
    output = folder / "converted.dng"
    opt = ["-proxy", "65535"] if describe(args.cli, source)["samples_per_pixel"] == 3 else ["-lossyMosaicJXL"]
    run(args.sdk, "-ignoreEnhanced", *opt, "-dng", ref, source)
    with tifffile.TiffFile(ref) as tif:
        distance = main_page(tif, describe(args.cli, ref)).tags.valueof(52553)
    start = perf_counter()
    run(args.cli, "convert", source, output, "--distance", str(round(distance, 6)))
    seconds = perf_counter() - start
    row = compare_output(args, source, output, ref, folder)
    row["seconds"] = seconds
    return row


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--cli", default="_build/native/release/build/cmd/moondng/moondng.exe")
    p.add_argument("--sdk", default="dng_validate")
    p.add_argument("--libraw", required=True)
    p.add_argument("sources", type=Path, nargs="+")
    args = p.parse_args()
    failed = False
    for source in args.sources:
        try:
            with TemporaryDirectory() as work:
                row = check(args, source, Path(work))
        except Exception as exc:
            row = dict(source=source.name, error=str(exc), passed=False)
        print(json.dumps(row), flush=True)
        failed |= not row["passed"]
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
