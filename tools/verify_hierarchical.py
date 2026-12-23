#!/usr/bin/env python3
"""Check 8-bit hierarchical JPEG in LinearRaw DNGs against libjpeg and NumPy.

Uses jpegtran with arithmetic support and the verify_raw.py cache. Only the
first frames of the two color fixtures are original CC0 photo tiles.
"""
import argparse
from pathlib import Path
import shutil
from struct import pack
import tempfile

import imagecodecs as ic
import numpy as np
import tifffile

from verify_auxiliary import output
from verify_dct_modes import rewrap, transcode
from verify_jpeg_tables import EOI, SOI
from verify_raw import read_samples, sample_file


def header(marker, shape, ids=(1,)):
    # T.81 B.3.2. DHP has the same syntax as SOF, with all Tq set to zero.
    h, w = shape[:2]
    components = b"".join(bytes((i, 0x11, 0)) for i in ids)
    return pack(">HHBHHB", 0xff00 + marker, 8 + len(components), 8, h, w, len(ids)) + components


def differential(pixels, sof, restart=False):
    """Reinterpret the encoded DC differences as absolute DCs (J.2.3.1)."""
    marker = {5: 0xc0, 6: 0xc2, 13: 0xc9, 14: 0xca}[sof]
    data = transcode(ic.jpeg_encode(pixels, level=100), marker, restart)
    np.testing.assert_array_equal(ic.jpeg_decode(data), pixels)
    # Keep tables, scans and restarts, without a second SOI/JFIF or EOI.
    frame = data[data.index(b"\xff\xdb"):-2]
    return frame.replace(bytes((255, marker)), bytes((255, 0xc0 + sof)), 1)


def rgb(ycc):
    # libjpeg full-range conversion with 16 fractional bits.
    matrix = np.rint(np.array([[0, -.34414, 1.772], [1.402, -.71414, 0]]) * 65536).astype("i4")
    return np.clip(ycc[..., :1] + (((ycc[..., 1:] - 128) @ matrix + 32768) >> 16), 0, 255)


def photo(src, sof):
    with tifffile.TiffFile(src) as tif:
        raw = next(p for p in tif.pages[0].pages if p.photometric == 34892 and not p.subfiletype)
        assert raw.compression == 34892 and raw.is_tiled
        tif.filehandle.seek(raw.dataoffsets[0])
        tile = tif.filehandle.read(raw.databytecounts[0])
    ycc = ic.jpeg_decode(tile, outcolorspace="YCbCr").astype("i4")
    np.testing.assert_array_equal(rgb(ycc), ic.jpeg_decode(tile))
    # The original SOF0 has IDs 0/1/2. Refine only Cb (ID 1). These 8x8
    # blocks have zero DC so differential coding leaves their AC scan intact.
    h, w = ycc.shape[:2]
    ac = np.tile(np.array([-8, -6, -4, -2, 2, 4, 6, 8]), (h, w//8))
    ycc[..., 1] += ac
    delta = differential((128 + ac).astype("u1"), sof, restart=True)
    dhp = header(0xde, ycc.shape, (0, 1, 2))
    return SOI + dhp + tile[2:-2] + delta + EOI, rgb(ycc)


def twice(rows):
    # T.81 J.1.1.2. Duplicate the right edge and truncate each midpoint.
    result = rows.repeat(2, axis=1)
    result[:, 1:-1:2] = (rows[:, :-1] + rows[:, 1:]) // 2
    return result


def constant_blocks(levels):
    return np.asarray(levels).repeat(8, axis=0).repeat(8, axis=1)


def lossless(sof):
    # Use the first progressive DC scan as a lossless scan. With a restart
    # on each 7-sample row, the above context is always zero. T.81 F.4 and
    # H.3 then use the same arithmetic decisions, with renumbered bins.
    values = np.tile([3, -2, 0, 3, -1, 1, 0], (5, 1))
    blocks = constant_blocks(128 + values).astype("u1")
    marker, table = (0xc2, b"\xff\xc4") if sof == 7 else (0xca, b"\xff\xcc")
    data = transcode(ic.jpeg_encode(blocks, level=100), marker, True)
    np.testing.assert_array_equal(ic.jpeg_decode(data), blocks)
    scan = data.index(b"\xff\xda")
    assert data[scan+7:scan+10] == b"\x00\x00\x01" and b"\xff\xdd\x00\x04\x00\x07" in data
    frame = header(0xc0 + sof, values.shape) + data[data.index(table):data.index(table, scan)]
    # DC = 8 * value with Q00=1. The initial scan shifts by Al=1,
    # and the lossless scan multiplies by 2 again (Pt=1, predictor 0).
    if sof == 7:
        # With predictor 1 the same differences must reconstruct each row
        # from its midpoint in an ordinary libjpeg lossless decode.
        ss = frame.index(b"\xff\xda") + 7
        ordinary = SOI + b"\xff\xc3" + frame[2:ss] + b"\x01" + frame[ss+1:] + EOI
        np.testing.assert_array_equal(ic.jpeg_decode(ordinary), 128 + 8 * values)
    return frame, 8 * np.diff(values, axis=1, prepend=0)


def reject(cli, folder, shape, cases):
    for error, stream in cases.items():
        path = folder / f"invalid-{error}.dng"
        write(path, stream, shape)
        output(cli, path, "raw", suffix="raw", reject=True)


def check_gray(cli, folder, dest):
    pixels = np.random.default_rng(34892).integers(60, 196, (12, 16), dtype="u1")
    first = ic.jpeg_encode(pixels, level=100)
    base = ic.jpeg_decode(first).astype("i4")
    expanded = twice(twice(base).T).T
    # Constant blocks, Q00=1. The first DC of each scan starts from zero.
    levels = np.array([5, -6, 12, -7, 8, -6, 9, -7, 3, 6, -2, 4])
    blocks = constant_blocks(128 + levels.reshape(3, 4)).astype("u1")
    delta = constant_blocks(np.diff(levels, prepend=0).reshape(3, 4))
    dhp = SOI + header(0xde, expanded.shape)
    exp = b"\xff\xdf\x00\x03\x11"
    prefix = dhp + first[2:-2]
    sequential = differential(blocks, 5)
    arithmetic = differential(blocks, 14)
    # The second refinement must not inherit the EXP from the first.
    for name, frames, count in [("exp-sof5", sequential, 1), ("exp-sof14", arithmetic, 1),
                                ("exp-sof5-6", sequential + differential(blocks, 6), 2)]:
        verify(cli, folder / f"hierarchical-{name}.dng", dest,
               prefix + exp + frames + EOI, expanded + count * delta)
    tail = sequential + EOI
    reject(cli, folder, expanded.shape, {
        "no-reference": dhp + tail,
        "repeated-dhp": dhp + prefix[2:] + exp + tail,
        "dhp-quantizer": dhp[:-1] + b"\x01" + first[2:-2] + exp + tail,
        "no-exp": prefix + tail,
        "repeated-exp": prefix + exp * 2 + tail,
        "exp-factor": prefix + exp[:-1] + b"\x21" + tail,
        # Only baseline SOF0 may mix Huffman with arithmetic coding.
        "entropy": dhp + transcode(first, 0xc2, False)[2:-2] + exp + arithmetic + EOI,
    })
    # Residuals -80, +160, -160 cannot be clamped to signed 8-bit before addition.
    blocks = constant_blocks([[48, 208, 48]]).astype("u1")
    first = ic.jpeg_encode(255 - blocks, level=100)
    start = SOI + header(0xde, blocks.shape) + first[2:-2]
    verify(cli, folder / "hierarchical-wide-sof13.dng", dest,
           start + differential(blocks, 13) + EOI, constant_blocks([[127, 207, 47]]))

    first = ic.jpeg_encode(pixels[:5, :7], level=100)
    for sof in (7, 15):
        frame, correction = lossless(sof)
        start = SOI + header(0xde, correction.shape) + first[2:-2]
        verify(cli, folder / f"hierarchical-lossless-sof{sof}.dng", dest,
               start + frame + EOI, ic.jpeg_decode(first) + correction)
        ss = frame.index(b"\xff\xda") + 7
        reject(cli, folder, correction.shape, {
            f"sof{sof}-predictor": start + frame[:ss] + b"\x01" + frame[ss+1:] + EOI,
            f"sof{sof}-not-final": start + frame * 2 + EOI,
        })
    print("rejected invalid DHP, EXP, frame order, entropy and predictor")


def write(path, stream, shape):
    if len(shape) == 3:
        rewrap(path, shape, shape[:2], [stream])
    else:
        tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50707, "B", 4, (1, 4, 0, 0), False),
                (50708, "s", 0, "Hierarchical JPEG", False)]
        tifffile.imwrite(path, iter([stream]), shape=shape, dtype="u1", photometric=34892,
                         compression=34892, metadata=None, extratags=tags)


def verify(cli, path, dest, stream, expected):
    write(path, stream, expected.shape)
    raw = output(cli, path, "raw", suffix="raw")
    np.testing.assert_array_equal(np.frombuffer(raw, "<u2").reshape(expected.shape), expected)
    sensor = output(cli, path, "develop", "--stage", "sensor", "--tone", "linear", "--bits", 16)
    if expected.ndim == 2:
        expected = np.repeat(expected[..., None], 3, axis=2)
    np.testing.assert_array_equal(sensor, expected.astype("u2") * 257)
    if dest:
        shutil.copyfile(path, dest / path.name)
    print(path.stem, "raw and sensor matched")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, nargs="+")
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        samples = {s["id"]: s for s in read_samples()}
        for sid, sof in [("1023", 6), ("1033", 13)]:
            src = sample_file(samples[sid], args.cache, False)
            verify(args.cli, folder / f"hierarchical-{sid}-sof{sof}.dng",
                   args.output, *photo(src, sof))
        check_gray(args.cli, folder, args.output)


if __name__ == "__main__":
    main()
