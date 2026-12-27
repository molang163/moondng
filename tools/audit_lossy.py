"""Generate small 8-bit LinearRaw DNGs with libjpeg-turbo (DNG 1.7.1 p. 21)."""
from pathlib import Path
import subprocess
import tempfile

import imagecodecs
import numpy as np
import tifffile


def _block(pixels, flags, sof1):
    h, w = pixels.shape[:2]
    magic = "P5" if pixels.ndim == 2 else "P6"
    pnm = f"{magic}\n{w} {h}\n255\n".encode() + pixels.tobytes()
    jpeg = subprocess.check_output(["cjpeg", "-quality", "91", *flags], input=pnm)
    if sof1:
        # Baseline coefficients and tables also work in extended sequential mode.
        pos = jpeg.index(b"\xff\xc0")
        jpeg = jpeg[:pos] + b"\xff\xc1" + jpeg[pos+2:]
    return jpeg, imagecodecs.jpeg_decode(jpeg)


def _case(folder, name, flags, h=33, w=65, *, tile=None, planar=False, gray=False,
          padding=0, sof1=False):
    shape = (h, w) if gray else (h, w, 3)
    pixels = np.random.default_rng(34892).integers(256, size=shape, dtype="u1")
    expected = np.empty_like(pixels)
    rows, cols = tile or (min(h, 32), w)
    blocks = []
    for channel in (range(3) if planar else [None]):
        src = pixels if channel is None else pixels[..., channel]
        dst = expected if channel is None else expected[..., channel]
        for y in range(0, h, rows):
            for x in range(0, w, cols):
                block = src[y:y+rows, x:x+cols]
                dest = dst[y:y+rows, x:x+cols]
                if tile:
                    margins = [(0, rows-len(block)), (0, cols-block.shape[1])]
                    if block.ndim == 3:
                        margins.append((0, 0))
                    block = np.pad(block, margins, mode="edge")
                data, decoded = _block(block, flags, sof1)
                blocks.append(data + bytes(padding))
                dest[:] = decoded[:len(dest), :dest.shape[1]]
    path = folder / f"lossy-{name}.dng"
    tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50707, "B", 4, (1, 4, 0, 0), False),
            (50708, "s", 0, "JPEG audit", False), (274, "H", 1, 1, False)]
    if not gray:
        matrix = tuple(n for i in range(9) for n in (int(i % 4 == 0), 1))
        tags.extend([(50778, "H", 1, 21, False), (50721, "2i", 9, matrix, False),
                     (50728, "2I", 3, (1, 1)*3, False)])
    tifffile.imwrite(path, iter(blocks), shape=(3, h, w) if planar else shape, dtype="u1",
                     photometric=34892 if gray else "rgb", planarconfig="separate" if planar else "contig",
                     tile=tile, rowsperstrip=None if tile else rows, compression=34892,
                     metadata=None, subfiletype=0, extratags=tags)
    if not gray:
        # Tell tifffile to write three color samples first, avoiding ExtraSamples.
        with tifffile.TiffFile(path, mode="r+") as tif:
            tif.pages[0].tags[262].overwrite(34892)
    return path, expected.astype("<u2").tobytes()


def cases(folder: Path, full: bool):
    yield _case(folder, "420-progressive", ["-progressive", "-restart", "1B", "-sample", "2x2"])
    yield _case(folder, "422-arithmetic", ["-arithmetic", "-restart", "3B", "-sample", "2x1"],
                tile=(32, 32), padding=3)
    yield _case(folder, "rgb", ["-rgb", "-optimize", "-restart", "1"])
    yield _case(folder, "planar", ["-progressive", "-arithmetic", "-restart", "2B"], planar=True)
    yield _case(folder, "gray", ["-optimize"], 1, 1, gray=True)
    if not full:
        return
    for factors in ("1x1", "1x2", "4x1", "1x4", "4x2", "2x4", "3x1", "1x3", "2x2,1x2,2x1"):
        yield _case(folder, factors.replace(",", "-"), ["-sample", factors, "-restart", "2B"])
    for width in (1, 2, 3, 4, 5):
        yield _case(folder, f"narrow-{width}", ["-sample", "2x2"], 17, width)
    yield _case(folder, "sof1", ["-optimize", "-restart", "1B"], sof1=True)
    yield _case(folder, "gray-tile", ["-progressive"], 17, 19, tile=(16, 16), gray=True)
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        scans = Path(tmp) / "scans"
        scans.write_text("0; 1 2;\n")
        fixture = _case(folder, "multiscan", ["-scans", scans, "-restart", "1", "-optimize"])
    yield fixture
