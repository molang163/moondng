#!/usr/bin/env python3
"""Transcode JPEG tiles of CC0 #1023 and #1033 without requantization.

Requires jpegtran with arithmetic support (libjpeg-turbo), the verify_raw.py
cache and imagecodecs. The resulting LinearRaw files are derived fixtures,
not additional cameras. No external encoder is used by the library.
"""
import argparse
from pathlib import Path
import subprocess
import tempfile

import imagecodecs
import numpy as np
import tifffile

from verify_auxiliary import output
from verify_linear import check_strips
from verify_raw import read_samples, sample_file

MODES = {0xc0: [], 0xc2: ["-progressive"], 0xc9: ["-arithmetic"],
         0xca: ["-arithmetic", "-progressive"]}


def rewrap(path, shape, tile, blocks):
    matrix = tuple(v for i in range(9) for v in (int(i % 4 == 0), 1))
    tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50707, "B", 4, (1, 4, 0, 0), False),
            (50708, "s", 0, "Repacked DCT tiles", False), (50778, "H", 1, 21, False),
            (50721, "2i", 9, matrix, False), (50728, "2I", 3, (1, 1)*3, False)]
    tifffile.imwrite(path, iter(blocks), shape=shape, dtype="u1", tile=tile,
                     photometric="rgb", planarconfig="contig", compression=34892,
                     metadata=None, extratags=tags)
    with tifffile.TiffFile(path, mode="r+") as tif:
        tif.pages[0].tags[262].overwrite(34892)


def transcode(src, marker, restart):
    cmd = ["jpegtran", *MODES[marker]]
    if restart:
        cmd.extend(["-restart", "7B"])
    result = subprocess.run(cmd, input=src, check=True, capture_output=True).stdout
    if bytes((255, marker)) not in result or (restart and b"\xff\xd0" not in result):
        raise AssertionError(f"jpegtran did not emit SOF{marker - 192} or requested restarts")
    return result


def check_sampling(cli, folder):
    """Odd dimensions, partial MCUs and direct RGB for both arithmetic modes."""
    rgb = np.random.default_rng(34892).integers(256, size=(59, 73, 3), dtype="u1")
    for mode in ("444", "422", "440", "420", "411", "RGB"):
        options = {"outcolorspace": "RGB"} if mode == "RGB" else {"subsampling": mode}
        src = [imagecodecs.jpeg_encode(block, level=91, **options)
               for block in (rgb[:32], rgb[32:])]
        expected = np.concatenate([imagecodecs.jpeg_decode(data) for data in src])
        for marker in (0xc9, 0xca):
            strips = [transcode(src[0], marker, False), transcode(src[1], marker, True)]
            check_strips(cli, folder, strips, 32, expected)
        print(mode, "SOF9/10 raw and sensor matched")


def verify(cli, src, folder, dest):
    path = folder / "dct.dng"
    with tifffile.TiffFile(src) as tif:
        raw = next(p for p in tif.pages[0].pages if p.photometric == 34892 and not p.subfiletype)
        assert raw.compression == 34892 and raw.is_tiled
        h, w, _ = raw.shape
        th, tw = tile = (raw.tilelength, raw.tilewidth)
        expected = np.empty(raw.shape, "u1")
        blocks = []
        for index, (pos, size) in enumerate(zip(raw.dataoffsets, raw.databytecounts, strict=True)):
            tif.filehandle.seek(pos)
            data = tif.filehandle.read(size)
            source = imagecodecs.jpeg_decode(data)
            marker = tuple(MODES)[index % 4]
            stream = transcode(data, marker, index % 8 < 4)
            np.testing.assert_array_equal(imagecodecs.jpeg_decode(stream), source)
            blocks.append(stream)
            y, x = divmod(index, (w + tw - 1) // tw)
            area = expected[y*th:(y+1)*th, x*tw:(x+1)*tw]
            area[:] = source[:area.shape[0], :area.shape[1]]
    rewrap(path, (h, w, 3), tile, blocks)
    codes = output(cli, path, "raw", suffix="raw")
    np.testing.assert_array_equal(np.frombuffer(codes, "<u2").reshape(expected.shape), expected)
    print(f"{src.stem}: {len(blocks)} repacked tiles, {expected.size} codes, SOF0/2/9/10 matched")
    # A 2x2 crop exercises every mode in all four backends within CI RAM.
    if dest:
        rewrap(dest / f"jpeg-modes-{src.stem}.dng", (th*2-3, tw*2-1, 3), tile, blocks[:4])
    for stream in blocks[2:4]:
        # Arithmetic restart context and DAC validation cannot be tested
        # by the default Huffman fixtures. Leave SOI/EOI and byte counts intact.
        pos = stream.index(b"\xff\xcc")
        for bad in [stream.replace(b"\xff\xd0", b"\xff\xd3", 1),
                    stream[:pos+4] + b"\x2f" + stream[pos+5:]]:
            rewrap(path, (th, tw, 3), tile, [bad])
            output(cli, path, "raw", suffix="raw", reject=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--cli", required=True)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        check_sampling(args.cli, Path(tmp))
        for sample in read_samples():
            if sample["id"] in ("1023", "1033"):
                verify([args.cli], sample_file(sample, args.cache, False), Path(tmp), args.output)
