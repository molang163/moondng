#!/usr/bin/env python3
"""Compare JPEG tables in preview and LinearRaw IFDs with imagecodecs.

Run: python3 tools/verify_jpeg_tables.py --cli ./moondng
"""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import imagecodecs as ic
import numpy as np
import tifffile

from render_reference import srgb_encode
from verify_auxiliary import output


SOI, EOI = b"\xff\xd8", b"\xff\xd9"
# Restart intervals and color hints in the table stream must not affect the image.
MISC = (b"\xff\xdd\x00\x04\x00\x01"
        b"\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xfe\x00\x04OK")


def split(jpeg, mode=None):
    """Move DQT/DHT segments from our encoder's single-scan headers to tag 347."""
    tables = image = SOI
    pos = 2
    while jpeg[pos+1] != 0xda:
        marker = jpeg[pos+1]
        end = pos + 2 + int.from_bytes(jpeg[pos+2:pos+4], "big")
        # Gray strips optimize their own Huffman tables. 4:2:2 keeps AC local.
        shared = marker == 0xdb or (marker == 0xc4 and mode != "gray" and
                                    (mode != "422" or jpeg[pos+4] < 16))
        if shared:
            tables += jpeg[pos:end]
        else:
            image += jpeg[pos:end]
        pos = end
    return tables + MISC + EOI, image + jpeg[pos:]


def encode(pixels, mode, inline):
    tiled = mode == "420"
    width = 16 if tiled else pixels.shape[1]
    params = {"gray": dict(optimize=True), "RGB": dict(outcolorspace="RGB"),
              "SOF3": dict(lossless=True, bitspersample=16)}.get(mode, dict(subsampling=mode))
    expected = np.empty_like(pixels)
    blocks, tables = [], None
    for y in range(0, len(pixels), 16):
        for x in range(0, pixels.shape[1], width):
            dest = expected[y:y+16, x:x+width]
            block = pixels[y:y+16, x:x+width]
            if tiled:
                block = np.pad(block, ((0, 16-len(block)), (0, 16-block.shape[1]), (0, 0)), "edge")
            jpeg = ic.jpeg_encode(block, **params)
            reference = ic.jpeg_decode(jpeg)
            if mode == "SOF3":
                np.testing.assert_array_equal(reference, block)
            dest[:] = reference[:len(dest), :dest.shape[1]]
            if not inline:
                shared, jpeg = split(jpeg, mode)
                if tables is not None and tables != shared:
                    raise ValueError("inconsistent shared tables")
                tables = shared
                np.testing.assert_array_equal(ic.jpeg_decode(jpeg, tables=tables), reference)
            blocks.append(jpeg)
    return blocks, tables, expected


def write(path, mode, raw, *, inline=False, bad=None):
    rng = np.random.default_rng(347)
    preview = rng.integers(256, size=(23, 29, 3), dtype="u1")
    if mode == "gray":
        preview = preview[:, :, 0].copy()
    # Permuting the channels preserves the optimized Huffman frequencies.
    strip = rng.integers(65536, size=(16, 36, 3), dtype="u2")
    sensor = np.concatenate([strip, np.roll(strip, 1, axis=2)])
    if raw == "RGB":
        sensor = sensor.astype("u1")
    tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50707, "B", 4, (1, 4, 0, 0), False)]
    with tifffile.TiffWriter(path, byteorder=">" if mode == "420" else "<") as tif:
        def page(pixels, kind, **kwargs):
            # Gray previews get a fully self-contained main image.
            local = inline or (mode == "gray" and kind == raw)
            blocks, tables, expected = encode(pixels, kind, local)
            if bad and kind == mode:
                tables = bad(tables, blocks)
            layout = dict(tile=(16, 16)) if kind == "420" else dict(rowsperstrip=16)
            compression = 34892 if kind == "RGB" else 7
            if kind in ("420", "422"):
                layout["subsampling"] = (2, 2 if kind == "420" else 1)
            elif kind == "SOF3":
                layout.update(subsampling=(1, 1), compressionargs=dict(outcolorspace="RGB"))
            tif.write(reversed(blocks), shape=pixels.shape, dtype=pixels.dtype, compression=compression,
                      jpegtables=tables, photometric="minisblack" if kind == "gray" else "rgb",
                      metadata=None, **layout, **kwargs)
            return expected

        preview = page(preview, mode, subfiletype=1, subifds=1, extratags=tags)
        sensor = page(sensor, raw)
    with tifffile.TiffFile(path, mode="r+") as tif:
        root = tif.pages[0]
        main = root.pages[0]
        # The blocks are physically reversed. Restore logical order in the IFDs.
        for page in (root, main):
            for tag in ((324, 325) if page.is_tiled else (273, 279)):
                page.tags[tag].overwrite(page.tags[tag].value[::-1])
        main.tags[262].overwrite(34892)
        if raw == "SOF3":  # tifffile defaults to 12 bits for uint16 JPEG.
            main.tags[258].overwrite((16,)*3)
    if not bad:
        with tifffile.TiffFile(path) as tif:
            np.testing.assert_array_equal(tif.pages[0].asarray(), preview)
            np.testing.assert_array_equal(tif.pages[0].pages[0].asarray(), sensor)
    return preview, sensor


def verify(cli, path, preview, sensor):
    extract = output(cli, path, "extract", "preview", suffix="raw")
    np.testing.assert_array_equal(np.frombuffer(extract, "<u2"), preview.ravel())
    rgb = preview
    if preview.ndim == 2:
        gray = np.rint(255 * srgb_encode((preview/255)**2.2)).astype("u1")
        rgb = np.repeat(gray[..., None], 3, axis=2)
    np.testing.assert_array_equal(output(cli, path, "extract", 0), rgb)
    data = output(cli, path, "raw", suffix="raw")
    np.testing.assert_array_equal(np.frombuffer(data, "<u2"), sensor.ravel())
    actual = output(cli, path, "develop", "--stage", "sensor", "--tone", "linear", "--bits", 16)
    np.testing.assert_array_equal(actual, sensor.astype("u2") * (257 if sensor.itemsize == 1 else 1))


def verify_errors(cli, path):
    def redefine(tables, blocks):
        # Install a different DC quantizer globally. Each strip replaces it.
        for i, block in enumerate(blocks):
            blocks[i] = tables[:-len(MISC)-2] + block[2:]
        return tables[:7] + bytes([1 if tables[7] != 1 else 2]) + tables[8:]

    def duplicate_dht(tables, blocks):
        huffman, _ = split(blocks[0])
        return tables[:-2] + huffman[2:]

    for replacement in (redefine, duplicate_dht):
        preview, sensor = write(path, "gray", "RGB", bad=replacement)
        with tifffile.TiffFile(path) as tif:
            np.testing.assert_array_equal(tif.pages[0].asarray(), preview)
        verify(cli, path, preview, sensor)

    def missing(tables, blocks):
        # The second strip cannot inherit the first strip's local DHT.
        _, blocks[1] = split(blocks[1])
        return tables

    for bad in [lambda t, _: t[2:], lambda t, _: t[:-2], lambda t, _: t + EOI,
                lambda t, _: SOI + b"\xff\xda\x00\x02" + t[2:],
                lambda t, _: SOI + b"\xff\xdb\xff\xff" + t[2:],
                lambda t, _: t[:7] + b"\x00" + t[8:], missing]:
        write(path, "gray", "RGB", bad=bad)
        output(cli, path, "extract", 0, suffix="raw", reject=True)
    write(path, "gray", "RGB")
    with tifffile.TiffFile(path, mode="r+") as tif:
        tables = tif.pages[0].tags[347]
        tables.overwrite(tables.value, dtype=1)
    output(cli, path, "extract", 0, suffix="raw", reject=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, nargs="+")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder)/"tables.dng"
        for mode, raw in [("gray", "RGB"), ("422", "SOF3"), ("420", "RGB")]:
            verify(args.cli, path, *write(path, mode, raw, inline=True))
            verify(args.cli, path, *write(path, mode, raw))
            # The gray test has a self-contained main image. The others
            # include DRI in the main IFD's tables, reset at each SOI.
            info = json.loads(subprocess.check_output([*args.cli, "info", path]))
            warnings = [e["field"] for e in info["compatibility"]["issues"]]
            if warnings.count("JPEGTables") != int(mode != "gray"):
                raise ValueError(f"{mode}: unexpected DRI warnings {warnings}")
            if args.output:
                args.output.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(path, args.output / f"jpeg-tables-{mode}.dng")
            print(mode, raw, "matched")
        verify_errors(args.cli, path)
        print("matched replacement DQT/DHT, rejected malformed and missing tables")


if __name__ == "__main__":
    main()
