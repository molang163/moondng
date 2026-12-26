#!/usr/bin/env python3
"""Compare moondng info and raw with repacked CC0 #2649 and #1031 crops.

Uses the verify_raw.py cache, NumPy, tifffile and imagecodecs. No network access.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import zlib

import imagecodecs as ic
import numpy as np
import tifffile

from verify_jxl_repack import crop
from verify_raw import read_samples, sample_file

INTERLEAVE = 3, 4
SUBTILE = 7, 11
TILE = 48, 64
STRIP_ROWS = 37


def source(path, rgb):
    pixels, tags = crop(path, rgb)
    # Stretch each crop to exercise the full precision. Use DNG's default
    # black and white levels for the new range, retaining the camera profile.
    pixels = pixels[:67, :103].astype(np.float64)
    tags = [t for t in tags if t[0] not in (50713, 50714, 50717)]
    tags += [(50706, "B", 4, (1, 7, 1, 0), False), (50707, "B", 4, (1, 7, 1, 0), False),
             (50975, "I", 1, INTERLEAVE[0], False), (52547, "I", 1, INTERLEAVE[1], False),
             (50974, "I", 2, SUBTILE, False)]
    return (pixels - pixels.min()) / np.ptp(pixels), tags


def quantize(values, bits, floating):
    if not floating:
        maximum = (1 << bits) - 1
        data = np.rint(values * maximum).astype("u1" if bits == 8 else "u2" if bits <= 16 else "u4")
        data.flat[4:8] = (0, 1, maximum - 1, maximum)
        return data
    data = values.astype("f4")
    tiny = 2.0 ** {16: -24, 24: -78, 32: -149}[bits]
    data.flat[4:8] = (-0.0, -0.125, tiny, -tiny)
    if bits == 24:
        return ic.float24_decode(ic.float24_encode(data)).reshape(data.shape)
    return data.astype("f2" if bits == 16 else "f4")


def positions(height, width, tiled):
    """Original sensor indices in storage order, with -1 marking tile padding."""
    rows, cols = (np.argsort(np.arange(n) % f, kind="stable")
                  for n, f in zip((height, width), INTERLEAVE))
    field = np.arange(height * width).reshape(height, width)[np.ix_(rows, cols)]
    h, w = TILE if tiled else (STRIP_ROWS, width)
    if tiled:
        field = np.pad(field, ((0, -height % h), (0, -width % w)), constant_values=-1)
    for y in range(0, height, h):
        for x in range(0, width, w):
            block = field[y:y+h, x:x+w]
            # Stable sort by sub-tile row, then column. Partial rectangles
            # keep their actual size, including in the short final strip.
            yy, xx = np.indices(block.shape)
            order = np.lexsort((xx.ravel() // SUBTILE[1], yy.ravel() // SUBTILE[0]))
            yield block.ravel()[order].reshape(block.shape)


def encode(block, bits, compression, predictor, endian):
    if compression == 7:
        return ic.ljpeg_encode(block, bitspersample=bits)
    if compression == 34892:
        return ic.jpeg8_encode(block, level=90)
    if compression == 52546:
        return ic.jpegxl_encode(block, lossless=True, effort=3, numthreads=1)
    if block.dtype.kind == "u" and bits not in (8, 16, 32):
        return ic.packints_encode(block, bits, runlen=block.size // len(block))
    dist = {1: 0, 2: 1, 3: 1, 34892: 2, 34893: 4, 34894: 2, 34895: 4}[predictor]
    if not dist:
        raw = (ic.float24_encode(block, byteorder=endian) if bits == 24 else
               block.astype(block.dtype.newbyteorder(endian)).tobytes())
    elif block.dtype.kind == "f":
        if bits == 24:
            block = np.frombuffer(ic.float24_encode(block), "V3").reshape(block.shape)
        raw = ic.floatpred_encode(block, axis=1, dist=dist).tobytes()
    else:
        # imagecodecs.delta_encode only supports distance one.
        delta = block.copy()
        delta[:, dist:] -= block[:, :-dist]
        raw = delta.astype(endian + "u4").tobytes()
    return zlib.compress(raw) if compression == 8 else raw


def check(cli, path, sample, bits, compression=1, predictor=1, *,
          floating=False, planar=False, tiled=False, endian="<", lookup=False, big=False):
    values, tags = sample
    pixels = quantize(values, bits, floating)
    height, width = pixels.shape[:2]
    rgb = pixels.ndim == 3
    if lookup:
        # SHORT specifies the output width, not the number of indices.
        # Exercise both sides of the old 16-bit boundary and the last entry.
        pixels.flat[:4] = (65534, 65535, 65536, 65537)
        table = (np.arange(65539, dtype="u4") // 2).astype("<u2")
        channels = 3 if rgb else 1
        # tifffile copies array payloads verbatim, including their byte order.
        tags = tags + [(50712, "H", len(table), table.astype(endian + "u2").tobytes(), False),
                       (50717, "I", channels, [65535] * channels, False)]
    expected = pixels.astype("<f4" if floating else "<u4" if bits > 16 else "<u2")
    planes = np.moveaxis(pixels, -1, 0) if planar else pixels[None]
    indices = list(positions(height, width, tiled))
    blocks = []
    for c, plane in enumerate(planes):
        flat = plane.reshape(height * width, *plane.shape[2:])
        for index in indices:
            # -1 fills the padded area with the last sensor pixel.
            data = encode(flat[index], bits, compression, predictor, endian)
            blocks.append(data)
            if compression == 34892:
                valid = index >= 0
                expected.reshape(-1, 3)[index[valid], c] = ic.jpeg8_decode(data)[valid]

    layout = dict(tile=TILE) if tiled else dict(rowsperstrip=STRIP_ROWS)
    shape = planes.shape if planar else pixels.shape
    # tifffile has no native FP24 dtype. Use the compressed writer for all
    # FP24 streams so it takes byte counts from the supplied segments, then
    # declare their actual precision and compression in the IFD.
    fp24 = floating and bits == 24
    tifffile.imwrite(path, iter(blocks), bigtiff=big, shape=shape, dtype=pixels.dtype, byteorder=endian,
                     bitspersample=None if fp24 else bits, compression=8 if fp24 else compression,
                     predictor=predictor, photometric="rgb" if rgb else "cfa",
                     planarconfig=2 if planar else 1, metadata=None, extratags=tags, **layout)
    with tifffile.TiffFile(path, mode="r+") as tif:
        page = tif.pages[0]
        if lookup and not np.array_equal(page.tags[50712].value, table):
            raise ValueError(f"{path.name}: lookup table did not survive repacking")
        if rgb:
            page.tags[262].overwrite(34892)  # LinearRaw without ExtraSamples
        if fp24:
            page.tags[258].overwrite((24,) * 3 if rgb else 24)
            if compression == 1:
                page.tags[259].overwrite(1)

    info = json.loads(subprocess.check_output([cli, "info", path]))
    fields = dict(width=width, height=height, big_tiff=big, version="1.7.1.0", little_endian=endian == "<",
                  bits=bits, linearization_entries=len(table) if lookup else 0,
                  rows_per_strip=0 if tiled else STRIP_ROWS,
                  tile_height=TILE[0] if tiled else 0, tile_width=TILE[1] if tiled else 0,
                  samples_per_pixel=3 if rgb else 1, sample_format=3 if floating else 1,
                  compression=compression, predictor=predictor, planar_configuration=2 if planar else 1,
                  row_interleave_factor=INTERLEAVE[0], column_interleave_factor=INTERLEAVE[1],
                  sub_tile_rows=SUBTILE[0], sub_tile_cols=SUBTILE[1],
                  tile_count=len(blocks) if tiled else 0, strip_count=0 if tiled else len(blocks))
    for key, value in fields.items():
        if info.get(key) != value:
            raise ValueError(f"{path.name}: info.{key}={info.get(key)}, expected {value}")
    out = path.with_suffix(".raw")
    subprocess.run([cli, "raw", path, out], check=True)
    actual = out.read_bytes()
    if len(actual) != expected.nbytes:
        raise ValueError(f"{path.name}: got {len(actual)} bytes, expected {expected.nbytes}")
    # Compare FP32 bit patterns, including signed zero and subnormals.
    if compression == 34892:
        delta = np.abs(np.frombuffer(actual, "<u2").astype(int) - expected.ravel())
        print(f"{path.name}: vs jpeg8_decode max_abs={delta.max()}, mean_abs={delta.mean():.6f}")
        if delta.max() > 1:  # allow one code for IDCT rounding
            raise ValueError(f"{path.name}: JPEG mismatch at sample {delta.argmax()}")
    elif actual != expected.tobytes():
        codes = np.frombuffer(actual, "<u4" if expected.itemsize == 4 else "<u2")
        ref = expected.ravel().view(codes.dtype)
        i = (codes != ref).argmax()
        raise ValueError(f"{path.name} sample {i}: got {codes[i]:#x}, expected {ref[i]:#x}")
    if lookup:
        linear = path.with_suffix(".linear")
        subprocess.run([cli, "raw", path, linear, "--linearized"], check=True)
        if linear.read_bytes() != table[np.minimum(pixels, len(table) - 1)].tobytes():
            raise ValueError(f"{path.name}: wrong wide lookup or out-of-range clamping")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--output", type=Path, help="keep representative DNGs for verify_backends.mjs")
    args = parser.parse_args()
    samples = {s["id"]: s for s in read_samples()}
    cfa = source(sample_file(samples["2649"], args.cache, False), False)
    rgb = source(sample_file(samples["1031"], args.cache, False), True)
    with tempfile.TemporaryDirectory() as folder:
        keep = []

        def run(name, *params, export=False, **opts):
            path = Path(folder) / f"layout-{name}.dng"
            check(args.cli.resolve(), path, *params, **opts)
            if export:
                keep.append(path)

        for bits in range(8, 32):
            run(f"cfa-u{bits}", cfa, bits, export=bits == 31)
            run(f"rgb-u{bits}", rgb, bits, endian=">", big=bits <= 16)
        run("planar-u31", rgb, 31, planar=True, tiled=True, export=True)
        run("planar-u32", rgb, 32, planar=True)
        run("rgb-u32", rgb, 32, tiled=True, endian=">")
        run("cfa-u17-table", cfa, 17, lookup=True, export=True)
        run("rgb-u32-table", rgb, 32, planar=True, tiled=True, endian=">", lookup=True, export=True)
        for p in (1, 2, 34892, 34893):
            run(f"planar-u32-p{p}", rgb, 32, 8, p, planar=True, export=p == 34893)
            run(f"rgb-u32-p{p}", rgb, 32, 8, p, tiled=True, endian=">")
        for bits in (16, 24, 32):
            run(f"cfa-f{bits}", cfa, bits, floating=True)
            run(f"planar-f{bits}", rgb, bits, floating=True, planar=True, tiled=True, endian=">")
            for p in (1, 3, 34894, 34895):
                run(f"planar-f{bits}-p{p}", rgb, bits, 8, p, floating=True, planar=True,
                    tiled=True, endian=">", export=bits == 24 and p == 34894)
                # imagecodecs.floatpred_encode needs width divisible by distance.
                run(f"rgb-f{bits}-p{p}", rgb, bits, 8, p, floating=True, tiled=p > 3,
                    export=bits == 32 and p == 3)
        run("sof3", rgb, 14, 7, planar=True, tiled=True, export=True)
        run("dct", rgb, 8, 34892, planar=True, export=True)
        run("jxl", rgb, 16, 52546, planar=True, tiled=True, export=True)
        print(f"{len(list(Path(folder).glob('*.dng')))} layouts matched info and raw")
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            for path in keep:
                with (args.output / path.name).open("xb") as out:
                    out.write(path.read_bytes())


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
