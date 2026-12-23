#!/usr/bin/env python3
"""Compare SOF2 LinearRaw strips with Pillow/libjpeg, including restart intervals.

Run: python3 tools/verify_progressive.py --cli ./moondng
"""
import argparse
from io import BytesIO
from pathlib import Path
import tempfile

import numpy as np
from PIL import Image
import tifffile

from verify_auxiliary import output
from verify_jpeg_tables import split
from verify_linear import check_strips


def encode(pixels, **kwargs):
    buf = BytesIO()
    Image.fromarray(pixels).save(buf, "JPEG", quality=91, progressive=True, **kwargs)
    data = buf.getvalue()
    if b"\xff\xc2" not in data or data.count(b"\xff\xda") < 2:
        raise ValueError("encoder did not create progressive JPEG")
    if kwargs.get("restart_marker_blocks") and b"\xff\xd0" not in data:
        raise ValueError("encoder did not emit restart markers")
    return data, np.asarray(Image.open(BytesIO(data)))


def check_planar(cli, path, rgb):
    # Each plane has its own optimized DHT. Move the common DQT to tag 347.
    channels = [encode(plane, restart_marker_blocks=3) for plane in rgb.transpose(2, 0, 1)]
    tables, streams = zip(*(split(data, "gray") for data, _ in channels))
    if len(set(tables)) != 1:
        raise ValueError("inconsistent quantizers")
    expected = np.stack([plane for _, plane in channels], -1)

    def write(blocks):
        tifffile.imwrite(path, iter(blocks), shape=(3, *rgb.shape[:2]), dtype="u1",
                         photometric="rgb", planarconfig="separate", compression=34892,
                         jpegtables=tables[0], metadata=None,
                         extratags=[(50706, "B", 4, (1, 4, 0, 0), False)])
        with tifffile.TiffFile(path, mode="r+") as tif:
            tif.pages[0].tags[262].overwrite(34892)

    last = streams[-1]
    # Drop the final refinement scan, preserving EOI, then corrupt one RST.
    for bad in (last[:last.rindex(b"\xff\xda")] + b"\xff\xd9",
                last.replace(b"\xff\xd0", b"\xff\xd1", 1)):
        write([*streams[:-1], bad])
        output([cli], path, "raw", suffix="raw", reject=True)
    write(streams)
    data = output([cli], path, "raw", suffix="raw")
    np.testing.assert_array_equal(np.frombuffer(data, "<u2"), expected.ravel())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, required=True)
    cli = parser.parse_args().cli.resolve()
    rgb = np.random.default_rng(34892).integers(256, size=(59, 73, 3), dtype="u1")
    with tempfile.TemporaryDirectory() as folder:
        check_planar(cli, Path(folder) / "planar.dng", rgb)
        print("planar SOF2 with shared DQT matched, rejected incomplete scans and wrong restart")
        for mode in ("4:4:4", "4:2:2", "4:2:0", "RGB"):
            options = dict(keep_rgb=True) if mode == "RGB" else dict(subsampling=mode)
            strips, reference = zip(*(encode(block, restart_marker_blocks=restart, **options)
                                      for block, restart in [(rgb[:32], 0), (rgb[32:], 3)]))
            check_strips(cli, Path(folder), strips, 32, np.concatenate(reference))
            print(mode, "SOF2 raw and sensor matched")


if __name__ == "__main__":
    main()
