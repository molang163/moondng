#!/usr/bin/env python3
"""Check lossless JPEG XL DNG output offline against libjxl and Adobe stage 1.

Use --sizes on integer images to compare cjxl at the writer's tile size and
dng_validate at the SDK's native layout. See docs/writing.md for example runs.
"""
import argparse
from hashlib import md5
import json
import os
from pathlib import Path
import sys
import tempfile

import imagecodecs
import numpy as np
import tifffile

from verify_convert import (EXAMPLE, compare, describe, example_settings, images,
                            metadata, raster, run)


def cjxl_size(tile, folder):
    """Encode the same unscaled 16-bit tile, including any padding."""
    h, w, planes = tile.shape
    pnm = folder / ("tile.pgm" if planes == 1 else "tile.ppm")
    header = f"P{5 if planes == 1 else 6}\n{w} {h}\n65535\n"
    pnm.write_bytes(header.encode() + tile.astype(">u2").tobytes())
    out = folder / "tile.jxl"
    space = "Gra_D65_Rel_Lin" if planes == 1 else "RGB_D65_SRG_Rel_Lin"
    run("cjxl", pnm, out, "-d", "0", "-e", "7", "-x", "color_space=" + space,
        "--container=0", "--num_threads=0", "--quiet")
    data = out.read_bytes()
    if not np.array_equal(imagecodecs.jpegxl_decode(data, numthreads=1).reshape(tile.shape), tile):
        raise ValueError("cjxl changed samples")
    if data.startswith(b"\xff\x0a"):
        return len(data)
    # cjxl 0.13 wraps level 10 in a container even with --container=0.
    i = data.index(b"jxlc") - 4
    if i < 0 or int.from_bytes(data[i:i+4], "big") != len(data) - i:
        raise ValueError("expected a single final jxlc from cjxl")
    return len(data) - i - 8


def tiles(out, info, source, folder, sizes):
    total = md5(usedforsecurity=False)
    cjxl = 0
    with tifffile.TiffFile(out) as tif:
        page, = [p for _, p in images(tif.pages) if p.offset == info["ifd_offset"]]
        if page.compression != 52546 or page.tags.valueof(52553) != 0 or not page.is_tiled:
            raise ValueError("expected tiled lossless JPEG XL")
        h, w = page.tilelength, page.tilewidth
        height, width, planes = source.shape
        across = (width + w - 1) // w
        if len(page.dataoffsets) != across * ((height + h - 1) // h):
            raise ValueError("unexpected tile count")
        for i, (offset, size) in enumerate(zip(page.dataoffsets, page.databytecounts, strict=True)):
            tif.filehandle.seek(offset)
            data = tif.filehandle.read(size)
            total.update(md5(data, usedforsecurity=False).digest())
            tile = imagecodecs.jpegxl_decode(data, numthreads=1)
            if tile.shape[:2] != (h, w) or tile.size != h * w * planes:
                raise ValueError(f"unexpected shape for tile {i}: {tile.shape}")
            tile = tile.reshape(h, w, planes)
            if info["sample_format"] == 3:
                tile = tile.astype("f4")
            y, x = i // across * h, i % across * w
            expected = source[y:y+h, x:x+w]
            dy, dx = expected.shape[:2]
            if compare(expected, tile[:dy, :dx])["different"]:
                raise ValueError(f"libjxl sample mismatch in tile {i} at origin ({x}, {y})")
            if sizes:
                cjxl += cjxl_size(tile, folder)
        if tif.pages[0].tags.valueof(51111) != total.digest():
            raise ValueError("compressed NewRawImageDigest mismatch")
        return dict(tiles=len(page.dataoffsets), digest=total.hexdigest(),
                    **({"cjxl_payload": cjxl} if sizes else {}))


def check(args, source, folder):
    out = args.compare or folder / "out.dng"
    before = describe(args.cli, source)
    if args.sizes and before["sample_format"] == 3:
        raise ValueError("--sizes needs integer samples for an exact 16-bit PNM reference")
    if not args.compare:
        edits = ["--recipe", EXAMPLE] if args.example_edits else []
        run(args.cli, "convert", source, out, "--compression", "jxl", *edits)
    after = describe(args.cli, out)
    row = dict(source=source.name, input_bytes=before["bytes"], output_bytes=after["bytes"],
               payload=after["payload"], bits=after["bits"])
    row["metadata"] = metadata(source, out, before, after, bool(args.example_edits))
    if args.example_edits:
        row["edits"] = example_settings(args, source, out, folder)
    for tool in ("raw", "adobe", "develop"):
        old, new = set(), set()
        original = folder / f"source-{tool}.raw"
        a = raster(args, tool, source, before, original, old)
        b = raster(args, tool, out, after, folder / f"out-{tool}.raw", new)
        row[tool] = compare(a, b)
        if row[tool]["different"] or new - old:
            raise ValueError(f"{tool}: {row[tool]}, added diagnostics {sorted(new-old)}")
        if tool == "raw":
            source_pixels = a
            row.update(tiles(out, after, a, folder, args.sizes))
            if args.libraw_jxl:
                if after["sample_format"] != 1:
                    raise ValueError("libraw_compare only supports integer samples")
                run(args.libraw_jxl, out, original, "--stored")
                row["libraw_sdk"] = row["raw"]["count"]
    if args.sizes:
        sdk = folder / "sdk.dng"
        run(args.sdk, "-losslessJXL", "-dng", sdk, source)
        ref = describe(args.cli, sdk)
        # E.g. for an 8-bit image with a linearization table the SDK can
        # choose lossless JPEG despite the option. Do not count it as JXL.
        row["sdk_compression"] = ref["compression"]
        if ref["compression"] == 52546:
            pixels = raster(args, "raw", sdk, ref, folder / "sdk.raw", set())
            if compare(source_pixels, pixels)["different"]:
                raise ValueError("SDK reference changed samples")
            row["sdk_payload"] = ref["payload"]
    return row


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--cli", default="_build/native/release/build/cmd/moondng/moondng.exe")
    p.add_argument("--sdk", default=os.getenv("DNG_VALIDATE", "dng_validate"))
    p.add_argument("--libraw-jxl", type=Path, help="libraw_compare built with MOONDNG_USE_DNGSDK")
    p.add_argument("--example-edits", type=Path, metavar="READ_CRS")
    p.add_argument("--compare", type=Path, help="verify an existing output for a single source")
    p.add_argument("--sizes", action="store_true", help="also encode references with cjxl and Adobe")
    p.add_argument("sources", nargs="+", type=Path)
    args = p.parse_args()
    if args.compare and len(args.sources) != 1:
        p.error("--compare requires one source")
    failed = False
    for source in args.sources:
        try:
            with tempfile.TemporaryDirectory() as folder:
                row = check(args, source, Path(folder))
            print(json.dumps(row), flush=True)
        except (OSError, ValueError, KeyError, imagecodecs.JpegxlError) as exc:
            print(f"{source}: {exc}", file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
