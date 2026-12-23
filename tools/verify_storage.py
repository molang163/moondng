#!/usr/bin/env python3
"""Compare HDRMerge DNG metadata, FP32 codes and six full-resolution renderings.

Download: python3 tools/verify_storage.py --cache /tmp/dngs --fetch-only
Offline:  python3 tools/verify_storage.py --cache /tmp/dngs --cli ./moondng [--libraw]
Uses verify_render.py's Python dependencies. --libraw adds c++, pkg-config and LibRaw.
"""
import argparse
import json
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

from verify_raw import sample_file

# CC0 1.0, checked 2026-12-23 at https://rawdb.dnglab.org/api/sets/Canon/EOS%205D%20Mark%20III
# raw.pixls.us #4183, #884, #4178 and #883 are identical to the last four.
BASE = "https://rawdb.dnglab.org/api/download/Canon/EOS%205D%20Mark%20III/dngset/hdrmerge-bayer-"
SAMPLES = [
    dict(id="fp16-plain", url=BASE + "fp16-uncompressed.dng",
         sha256="9bc7f4afefc1b9787d6c9ac01337cd9ac7250f9cc98aeb58ce854229a4d23e87"),
    dict(id="fp16-deflate", url=BASE + "fp16-w-pred-deflate.dng",
         sha256="6275226bfa2d86ba479130999d045ea0b8da6be4b011130c9eb91cd6a0eb2233"),
    dict(id="fp24-plain", url=BASE + "fp24-uncompressed.dng",
         sha256="5632bb6229f25d6fbf472780466e4375a59321dd062af141c1be7fcccf6110b3"),
    dict(id="fp24-deflate", url=BASE + "fp24-w-pred-deflate.dng",
         sha256="664874abe16f79a224a713ed6d786a1d9614ec8a4231fae8dfd653c747d77641"),
    dict(id="fp32-plain", url=BASE + "fp32-uncompressed.dng",
         sha256="b58cc64ecc3e1a3850fe0716b46984479548bd908fc7a050a810feedeb387157"),
    dict(id="fp32-deflate", url=BASE + "fp32-w-pred-deflate.dng",
         sha256="94993fefdac13a68a40f0c4f47479256ff53790d8af8ad01ecf6b78d7d2b553f"),
]


def build_libraw(work):
    flags = subprocess.check_output(["pkg-config", "--cflags", "--libs", "libraw"], text=True)
    binary = work / "libraw_float"
    subprocess.run(["c++", "-std=c++11", "-O2", Path(__file__).with_name("libraw_float.cpp"),
                    "-o", binary, *shlex.split(flags)], check=True)
    return binary


def reference(tif, page):
    import imagecodecs
    import numpy as np

    if page.bitspersample != 24 or page.compression == 1:
        return page.asarray(maxworkers=1).astype("<f4", copy=False)

    # tifffile cannot undo FP24 prediction. imagecodecs returns native-endian
    # triples, including right and bottom padding that must be cropped away.
    if page.compression != 8 or page.predictor != 34894 or not page.is_tiled:
        raise ValueError("expected tiled FP24 Deflate with Predictor 34894")
    h, w = page.tilelength, page.tilewidth
    cols = (page.imagewidth + w - 1) // w
    result = np.empty(page.shape, dtype="<f4")
    for i, (offset, size) in enumerate(zip(page.dataoffsets, page.databytecounts)):
        tif.filehandle.seek(offset)
        block = imagecodecs.zlib_decode(tif.filehandle.read(size))
        encoded = np.frombuffer(block, "V3").reshape(h, w)
        triples = imagecodecs.floatpred_decode(encoded, dist=2)
        tile = imagecodecs.float24_decode(triples.tobytes()).reshape(h, w)
        y, x = i // cols * h, i % cols * w
        dest = result[y:y+h, x:x+w]
        dest[:] = tile[:dest.shape[0], :dest.shape[1]]
    return result


def compare_raw(path, expected, dtype):
    import numpy as np

    if path.stat().st_size != expected.nbytes:
        raise ValueError(f"{path.name}: expected {expected.nbytes} bytes, got {path.stat().st_size}")
    actual = np.memmap(path, dtype=dtype, mode="r", shape=expected.shape)
    codes = expected.view("<u4")
    diff = actual != codes
    if diff.any():
        y, x = np.unravel_index(diff.argmax(), diff.shape)
        raise ValueError(f"{path.name} at ({x},{y}): got 0x{actual[y,x]:08x}, expected 0x{codes[y,x]:08x}")


def verify(cli, source, work, libraw):
    import numpy as np
    import tifffile
    from verify_render import verify as verify_render, read_ppm16

    with tifffile.TiffFile(source) as tif:
        page = next(p for p in tif.pages[0].pages if p.subfiletype == 0)
        expected = dict(width=page.imagewidth, height=page.imagelength, bits=page.bitspersample,
                        compression=page.compression, sample_format=page.sampleformat,
                        predictor=page.predictor, planar_configuration=page.planarconfig,
                        little_endian=tif.byteorder == "<", big_tiff=tif.is_bigtiff,
                        row_interleave_factor=page.tags.valueof(50975, 1),
                        column_interleave_factor=page.tags.valueof(52547, 1),
                        samples_per_pixel=page.samplesperpixel)
        info = json.loads(subprocess.check_output([cli, "info", source]))
        for key, value in expected.items():
            if info.get(key) != value:
                raise ValueError(f"info.{key}: got {info.get(key)}, expected {value}")
        samples = reference(tif, page)

    output = work / "moondng.raw"
    subprocess.run([cli, "raw", source, output], check=True)
    compare_raw(output, samples, "<u4")
    if libraw:
        other = work / "libraw.raw"
        with other.open("wb") as out:
            subprocess.run([libraw, source], stdout=out, check=True)
        compare_raw(other, samples, "=u4")
    print(f"{samples.size:,} FP32 bit patterns match tifffile/imagecodecs"
          + (" and LibRaw" if libraw else ""), flush=True)
    verify_render(cli, source, work, None, advanced=True, stored=samples)
    if source.stem == "fp24-deflate":
        # These six files use orientation 1. Check a clockwise rotation on FP24.
        target = work / "rotated.ppm"
        subprocess.run([cli, "develop", source, target, "--stage", "sensor", "--tone", "linear",
                        "--bits", "16", "--orientation", "6"], check=True)
        w, h = info["crop"]["width"], info["crop"]["height"]
        if not np.array_equal(np.rot90(read_ppm16(target, h, w)), read_ppm16(work / "sensor.ppm", w, h)):
            raise ValueError("FP24 orientation override changed sensor samples")
        print("FP24 orientation 6 matches the rotated sensor image")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cache", required=True, type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--fetch-only", action="store_true", help="download missing files and verify SHA-256")
    mode.add_argument("--cli", type=Path, help="moondng executable (offline verification)")
    parser.add_argument("--libraw", action="store_true", help="also compare LibRaw's unscaled float mosaic")
    parser.add_argument("--sample", action="append", choices=[s["id"] for s in SAMPLES])
    args = parser.parse_args()
    if args.fetch_only:
        if args.libraw:
            parser.error("--libraw requires --cli")
        args.cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as folder:
        libraw = build_libraw(Path(folder)) if args.libraw else None
        for sample in SAMPLES:
            if args.sample and sample["id"] not in args.sample:
                continue
            print(f"#{sample['id']}", end=" ", flush=True)
            source = sample_file(sample, args.cache, args.fetch_only)
            if args.fetch_only:
                print("SHA-256 OK")
            else:
                with tempfile.TemporaryDirectory(dir=folder) as work:
                    verify(args.cli.resolve(), source, Path(work), libraw)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
