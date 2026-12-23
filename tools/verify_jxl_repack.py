#!/usr/bin/env python3
"""Repack real CC0 sensor crops as JPEG XL DNGs and compare moondng raw with djxl.

Use the verify_raw.py cache (#2649 and #1031), numpy, tifffile, imagecodecs
and the libjxl tools cjxl, jxlinfo and djxl. No network access required.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import imagecodecs
import numpy as np
import tifffile

from verify_raw import read_samples, sample_file

EFFORT, SPEED = 3, 1


def crop(source, rgb):
    with tifffile.TiffFile(source) as tif:
        root = tif.pages[0]
        raw = next(p for p in root.pages if not p.subfiletype
                   and p.photometric == (34892 if rgb else 32803))
        # Preserve the camera profile, levels and CFA phase (even crop origin).
        profile = [root.tags[i] for i in (50708, 50721, 50728, 50778)]
        levels = [raw.tags[i] for i in (50713, 50714, 50717, 33421, 33422) if i in raw.tags]
        tags = [(t.code, t.dtype, t.count, t.value, False) for t in profile + levels]
        y, x = raw.imagelength // 2 - 98, raw.imagewidth // 2 - 128
        return raw.asarray(maxworkers=1)[y:y+197, x:x+259].copy(), tags


def encode(folder, block, distance, nits, space, *options):
    # PNM carries unscaled big-endian samples but no transfer function.
    rgb = block.ndim == 3
    image = folder / ("block.ppm" if rgb else "block.pgm")
    jxl = folder / "block.jxl"
    header = f"P{6 if rgb else 5}\n{block.shape[1]} {block.shape[0]}\n65535\n"
    image.write_bytes(header.encode() + block.astype(">u2").tobytes())
    # 16-bit Modular lossless uses a level 10 container. VarDCT can be bare.
    container = distance == 0
    subprocess.run(["cjxl", image, jxl, "-d", str(distance), "-e", str(EFFORT),
                    "-x", f"color_space={space}", f"--intensity_target={nits}",
                    f"--faster_decoding={SPEED}", f"--container={int(container)}",
                    "--num_threads=0", "--quiet", *options], check=True)
    return check_stream(jxl, distance, nits, space)


def check_stream(jxl, distance, nits, space):
    data = jxl.read_bytes()
    info = imagecodecs.jpegxl_info(data)
    if info["usecontainer"] != (distance == 0) or info["xyb"] != bool(distance):
        raise ValueError("unexpected JPEG XL wrapper or XYB encoding")
    if distance:
        # jxlinfo omits the default 255-nit tone mapping parameters.
        report = subprocess.check_output(["jxlinfo", "-v", jxl], text=True)
        target = re.search(r"Intensity target:\s*(\S+)", report)
        actual = float(target[1]) if target else 255
        transfer = "SRGB" if space.endswith("_SRG") else "LINEAR"
        if actual != nits or info["transfer"].name != transfer:
            raise ValueError(f"expected {space} XYB at {nits} nits, got {report}")
    return data


def reference(path, pixels, rows, cols, h, w, space):
    """Decode the actual TIFF segments, discard padding and restore sensor order."""
    result = np.empty_like(pixels)
    png, jxl = path.with_suffix(".png"), path.with_suffix(".jxl")
    across = (len(cols) + w - 1) // w
    with tifffile.TiffFile(path) as tif:
        page = tif.pages[0]
        for i, (offset, size) in enumerate(zip(page.dataoffsets, page.databytecounts)):
            y, x = i // across * h, i % across * w
            dy, dx = min(h, len(rows)-y), min(w, len(cols)-x)
            tif.filehandle.seek(offset)
            jxl.write_bytes(tif.filehandle.read(size))
            subprocess.run(["djxl", jxl, png, "--bits_per_sample=16", f"--color_space={space}",
                            "--num_threads=0", "--quiet"], check=True)
            decoded = imagecodecs.png_decode(png.read_bytes())
            result[np.ix_(rows[y:y+h], cols[x:x+w])] = decoded[:dy, :dx]
    return result


def check(cli, path, pixels, tags, distance, tiled, nits=255, row=1, col=1,
          *, space=None, options=()):
    rgb = pixels.ndim == 3
    height, width = pixels.shape[:2]
    # Keep the 255-nit RGB control in sRGB and vary brightness in linear light.
    srgb = rgb and distance != 0 and nits == 255
    if space is None:
        space = ("RGB_D65_SRG_Rel" if rgb else "Gra_D65_Rel") + ("_SRG" if srgb else "_Lin")
    tags = tags + [(50706, "B", 4, (1, 7, 1, 0), False),
                   (50707, "B", 4, (1, 7, 1, 0), False),
                   (52553, "f", 1, distance, False), (52554, "I", 1, EFFORT, False),
                   (52555, "I", 1, SPEED, False)]
    if row > 1 or col > 1:
        tags.extend([(50975, "I", 1, row, False), (52547, "I", 1, col, False)])
    # Group whole-image coordinates by residue BEFORE splitting into blocks.
    rows = np.argsort(np.arange(height) % row, kind="stable")
    cols = np.argsort(np.arange(width) % col, kind="stable")
    stored = pixels[np.ix_(rows, cols)]
    blocks = []
    h, w = (128, 160) if tiled else (height if distance else 128, width)
    for y in range(0, height, h):
        for x in range(0, width, w):
            block = stored[y:y+h, x:x+w]
            dy, dx = block.shape[:2]
            if tiled:
                pad = [(0, h-dy), (0, w-dx)] + [(0, 0)] * (block.ndim - 2)
                block = np.pad(block, pad, mode="symmetric")
            blocks.append(encode(path.parent, block, distance, nits, space, *options))
    layout = dict(tile=(h, w)) if tiled else dict(rowsperstrip=h)
    tifffile.imwrite(path, iter(blocks), shape=pixels.shape, dtype="u2", byteorder="<",
                     compression=52546, photometric="rgb" if rgb else "cfa",
                     metadata=None, extratags=tags, **layout)
    if rgb:
        # As in verify_linear.py, avoid G and B being tagged as ExtraSamples.
        with tifffile.TiffFile(path, mode="r+") as tif:
            tif.pages[0].tags[262].overwrite(34892)

    info = json.loads(subprocess.check_output([cli, "info", path]))
    fields = {"compression": 52546, "bits": 16, "jxl_bits": 16,
              "width": width, "height": height,
              "samples_per_pixel": 3 if rgb else 1, "bayer": "NoCFA" if rgb else "RGGB",
              "tile_count" if tiled else "strip_count": len(blocks),
              "row_interleave_factor": row, "column_interleave_factor": col,
              "jxl_distance": distance, "jxl_effort": EFFORT, "jxl_decode_speed": SPEED}
    for key, value in fields.items():
        if info.get(key) != value:
            raise ValueError(f"{path.name}: info.{key}={info.get(key)}, expected {value}")
    expected = reference(path, pixels, rows, cols, h, w, space)
    if np.array_equal(expected, pixels) != (distance == 0):
        raise ValueError(f"{path.name}: unexpected lossless/lossy djxl round trip")
    compare(cli, path, expected, distance)


def compare(cli, path, expected, distance):
    out = path.with_suffix(".raw")
    subprocess.run([cli, "raw", path, out], check=True)
    codes = np.frombuffer(out.read_bytes(), "<u2").reshape(expected.shape)
    delta = np.abs(codes.astype(np.int32) - expected)
    print(f"{path.name}: {codes.size} values vs djxl, max_abs={delta.max()}, "
          f"mean_abs={delta.mean():.6f}", flush=True)
    if delta.max() > (1 if distance else 0):
        i = tuple(map(int, np.unravel_index(delta.argmax(), delta.shape)))
        raise ValueError(f"{path.name} at {i}: moondng={codes[i]}, djxl={expected[i]}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--output", type=Path, help="keep verified DNGs for verify_backends.mjs")
    args = parser.parse_args()
    samples = {s["id"]: s for s in read_samples()}
    with tempfile.TemporaryDirectory() as folder:
        for name, number in (("cfa", "2649"), ("rgb", "1031")):
            source = sample_file(samples[number], args.cache, False)
            pixels, tags = crop(source, name == "rgb")
            cases = [("lossless-strips", 0, False), ("lossy-tiles", 1, True, 255),
                     ("lossy-100nits", 1, False, 100), ("lossy-1000nits", 1, False, 1000)]
            if name == "cfa":
                cases.append(("lossless-interleaved-tiles", 0, True, 255, 2, 3))
            for suffix, *params in cases:
                path = Path(folder) / f"jxl-{name}-{suffix}.dng"
                check(args.cli.resolve(), path, pixels, tags, *params)
            if name == "rgb":
                for intent in ("Rel", "Abs"):
                    path = Path(folder) / f"jxl-rgb-d50-{intent}.dng"
                    check(args.cli.resolve(), path, pixels, tags, 0.5, False,
                          space=f"RGB_0.3457;0.3585_202_{intent}_Lin")
            else:
                check(args.cli.resolve(), Path(folder) / "jxl-cfa-progressive.dng", pixels,
                      tags, 1, False, options=("--progressive_dc=2",))
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            for path in Path(folder).glob("jxl-*.dng"):
                with (args.output / path.name).open("xb") as out:
                    out.write(path.read_bytes())


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
