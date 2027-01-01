#!/usr/bin/env python3
"""Exercise TIFF/JPEG color tags, separate chroma planes and legacy DNG previews."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import zlib

import imagecodecs as ic
import numpy as np
import tifffile

from verify_auxiliary import compare, output, relocate_big_blocks


def rational(values):
    return tuple(n for v in values for n in (v, 1))


def lossless_chroma(interleaved):
    """Separate 4:2:2 scans, or 4:2:0 with odd edges and a two-MCU-row restart."""
    h, v = 2, 2 if interleaved else 1
    w, rows = (15, 13) if interleaved else (16, 16)
    cw, ch = (w + h - 1)//h, (rows + v - 1)//v
    block = (bytes.fromhex("ffd8 ffc3 0011 10") + rows.to_bytes(2, "big") + w.to_bytes(2, "big")
             + bytes([3, 1, h*16+v, 0, 2, 17, 0, 3, 17, 0]))
    if interleaved:
        # One Huffman symbol (category 1). Predictor 1, +1 on Y and Cr,
        # -1 on Cb. Each row's first column predicts from above.
        block += bytes.fromhex("ffc4 0014 00 01") + bytes(15) + b"\x01"
        block += bytes.fromhex("ffdd 0004") + (2*cw).to_bytes(2, "big")
        block += bytes.fromhex("ffda 000c 03 0100 0200 0300 010000")
        for row in range(0, ch, 2):
            if row:
                block += bytes([255, 208 + row//2 - 1])
            block += np.packbits(np.tile([0, 1]*4 + [0, 0, 0, 1], cw*min(2, ch-row))).tobytes()
        y, x = np.indices((rows, w))
        luma = 32768 + x + y % (2*v) + 1
        y, x = np.indices((ch, cw))
        diff = 1 + x + y % 2
        planes = [luma, 32768-diff, 32768+diff]
    else:
        y, x = np.indices((ch, cw))
        planes = [np.full((rows, w), 19000), 24000 + x*500 + y*32, 29000 + y*800]
        for component, plane in enumerate(planes, 1):
            jpeg = ic.jpeg_encode(plane.astype("u2"), lossless=True, bitspersample=16)
            np.testing.assert_array_equal(ic.jpeg_decode(jpeg), plane)
            sos = jpeg.index(b"\xff\xda")
            block += jpeg[jpeg.index(b"\xff\xc4"):sos+5] + bytes([component]) + jpeg[sos+6:-2]
    for i in [1, 2]:
        for axis, factor, n in [(1, h, w), (0, v, rows)]:
            sites = (np.arange(n) + .5)/factor - .5
            planes[i] = np.apply_along_axis(lambda p: np.interp(sites, np.arange(len(p)), p), axis, planes[i])
    return block + b"\xff\xd9", np.floor(np.dstack(planes)+.5).astype("u2"), (h, v)


def fixture(src, case, bits, big):
    half = 1 << (bits-1)
    top = 2*half - 1
    samples = np.full((16, 16, 3), (half//2, half, half), dtype="u1" if bits == 8 else "u2")
    ranges = (0, top, half, top, half, top)
    kr, kg, kb = .299, .587, .114
    tags = [(274, "H", 1, 1, False), (50706, "B", 4, (1, 7, 1, 0), False),
            (50707, "B", 4, (1, 4, 0, 0), False), (50708, "s", 0, "Chroma", False)]
    planar = case == "separate"
    if case == "limited":
        samples[:] = [16, 128, 128]
        ranges = (16, 235, 128, 240, 128, 240)
    if case == "coeff":
        samples[:] = [half, half, half + half//2]
        kr, kg, kb = .2126, .7152, .0722
        tags.append((529, "2I", 3, (2126, 10000, 7152, 10000, 722, 10000), False))
    if case in ("422", "420"):
        block, samples, factors = lossless_chroma(case == "420")
        shape, blocks, kwargs = samples.shape, [block], dict(subsampling=factors)
    elif planar:
        tags.extend([(530, "H", 2, (2, 2), False), (531, "H", 1, 2, False)])
        # Each chroma sample coincides with the even-indexed luma pixel (TIFF p. 92).
        chroma = np.tile(np.arange(8), (8, 1))*half//16 + half
        channels = [samples[:, :, 0], chroma, chroma.T]
        blocks = [ic.jpeg_encode(np.ascontiguousarray(p, samples.dtype),
                                 lossless=bits > 8, bitspersample=bits) for p in channels]
        for i, block in enumerate(blocks):
            plane = ic.jpeg_decode(block)
            if i:
                for axis in (0, 1):
                    plane = np.apply_along_axis(lambda row: np.interp(
                        np.arange(16)/2, np.arange(8), row), axis, plane)
            samples[..., i] = np.floor(plane+.5)
        shape, kwargs = (3, 16, 16), dict(planarconfig="separate")
    else:
        if bits > 8:
            block = ic.jpeg_encode(samples, lossless=True, bitspersample=bits, outcolorspace="RGB")
            # TIFF declares YCbCr irrespective of the arbitrary component names.
            np.testing.assert_array_equal(ic.jpeg_decode(block, colorspace="RGB", outcolorspace="RGB"), samples)
        else:
            block = ic.jpeg_encode(samples, colorspace="YCBCR", outcolorspace="YCBCR", subsampling="444")
            if case == "app14":
                assert block[2:4] == b"\xff\xe0"
                block = block[:2] + b"\xff\xee\x00\x0eAdobe\x00d\x00\x00\x00\x00\x00" + block[20:]
            np.testing.assert_array_equal(ic.jpeg_decode(block, colorspace="YCBCR", outcolorspace="YCBCR"), samples)
        shape, blocks, kwargs = samples.shape, [block], dict(subsampling=(1, 1))
    with tifffile.TiffWriter(src, bigtiff=big) as tif:
        tif.write(iter(blocks), shape=shape, dtype=samples.dtype, compression=7, photometric="rgb",
                  metadata=None, subfiletype=1, subifds=1, extratags=tags, **kwargs)
        tif.write(np.zeros((32, 32, 3), "u2"), photometric="rgb", metadata=None)
    with tifffile.TiffFile(src, mode="r+") as tif:
        page = tif.pages[0]
        page.pages[0].tags[262].overwrite(34892)
        page.tags[258].overwrite((bits,)*3)
        page.tags[262].overwrite(6)
        if 532 in page.tags:
            page.tags[532].overwrite(rational(ranges))
    return samples, to_rgb(samples, bits, ranges, kr, kg, kb)


def to_rgb(samples, bits, ranges, kr=.299, kg=.587, kb=.114):
    half = 1 << (bits-1)
    top = 2*half - 1
    # TIFF 6.0 pp. 87 and 91, extending normalized chroma coding to N bits.
    y, cb, cr = [(p.astype(float) - low)*span / ((high-low)*top)
                 for p, low, high, span in zip(samples.transpose(2, 0, 1), ranges[::2],
                                               ranges[1::2], (top, half-1, half-1), strict=True)]
    red, blue = y + (2-2*kr)*cr, y + (2-2*kb)*cb
    green = (y - kr*red - kb*blue) / kg
    return np.dstack((red, green, blue)).clip(0, 1)


def rgb_preview(cli, src, kind, big, sparse, dest):
    # Compression 7 follows TIFF's component order. Compression 34892 uses
    # the standalone JPEG color transform even when the TIFF tag says RGB.
    pixels = np.full((16, 16, 3), (47, 197, 105), dtype="u1")
    pixels[8:, :8] = (201, 93, 35)
    if kind == "zip16":
        pixels = pixels.astype("<u2")*257
    if kind.startswith("zip"):
        compression, block, expected = 8, zlib.compress(pixels.tobytes()), pixels
    else:
        compression = 34892 if kind == "lossy" else 7
        options = dict(subsampling="444") if compression == 34892 else dict(outcolorspace="RGB")
        block = ic.jpeg_encode(pixels, lossless=kind == "sof3", **options)
        expected = ic.jpeg_decode(block)
    tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50707, "B", 4, (1, 4, 0, 0), False)]
    with tifffile.TiffWriter(src, bigtiff=big) as tif:
        tif.write(iter([block]), shape=pixels.shape, dtype=pixels.dtype, compression=8, photometric="rgb",
                  metadata=None, subfiletype=1, subifds=1, extratags=tags)
        tif.write(np.zeros((32, 32, 3), "u2"), photometric="rgb", metadata=None)
    with tifffile.TiffFile(src, mode="r+") as tif:
        tif.pages[0].tags[259].overwrite(compression)
        tif.pages[0].pages[0].tags[262].overwrite(34892)
    if big and sparse:
        relocate_big_blocks(src)
    # RGB in Compression 7 calls for SOF3. The DCT and integer ZIP
    # variants are compatibility cases (DNG 1.7.1, p. 21).
    report = subprocess.run([*cli, "check", src], capture_output=True)
    warnings = [item for item in json.loads(report.stdout)["issues"] if item["field"] == "Compression"]
    if len(warnings) != int(kind != "sof3") or (warnings and report.returncode != 1):
        raise AssertionError((kind, warnings, report.returncode))
    np.testing.assert_array_equal(output(cli, src, "extract", "preview", "--bits", pixels.itemsize*8), expected)
    if output(cli, src, "extract", "preview", suffix="raw") != expected.astype("<u2").tobytes():
        raise AssertionError(f"{kind} RGB preview samples differ")
    if not big and dest:
        shutil.copyfile(src, dest / f"preview-rgb-{kind}.dng")
    with tifffile.TiffFile(src, mode="r+") as tif:
        tif.pages[0].tags[279].overwrite(len(block)//2)
    output(cli, src, "extract", "preview", suffix="raw", reject=True)


def plain_gray(cli, src, bits, big, sparse):
    # A rendered gray preview needs no RAW exposure conversion. WhiteIsZero
    # inverts its intensity for display, never in the extracted samples.
    values = np.arange(256, dtype="u1").reshape(16, 16)
    if bits == 16:
        values = values.astype("<u2")*257
    for white, gain in ((False, False), (True, False), (False, True)):
        pixels = ~values if white else values
        tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50707, "B", 4, (1, 4, 0, 0), False)]
        if gain:
            tags.append((51112, "d", 1, 0., False))
        with tifffile.TiffWriter(src, bigtiff=big) as tif:
            tif.write(pixels, photometric="miniswhite" if white else "minisblack",
                      metadata=None, subfiletype=1, subifds=1, extratags=tags)
            tif.write(np.zeros((32, 32, 3), "u2"), photometric="rgb", metadata=None)
        with tifffile.TiffFile(src, mode="r+") as tif:
            tif.pages[0].pages[0].tags[262].overwrite(34892)
        if big and sparse:
            relocate_big_blocks(src)
        if output(cli, src, "extract", "preview", suffix="raw") != pixels.astype("<u2").tobytes():
            raise AssertionError("gray preview samples differ")
        rendered = output(cli, src, "extract", "preview", "--bits", 16)
        if not white and not gain:
            expected = rendered
            continue
        np.testing.assert_array_equal(rendered, expected)
        report = subprocess.run([*cli, "check", src], capture_output=True)
        field = "PhotometricInterpretation" if white else "RawToPreviewGain"
        if report.returncode != 1 or not any(i["field"] == field for i in json.loads(report.stdout)["issues"]):
            raise AssertionError((field, report.stdout))


def plain_chroma(cli, src, sx, sy, planar, cosited, bits, big, sparse, omit=False, tiled=False, dest=None):
    """Chroma interpolation across strip or tile boundaries, including padded tiles."""
    size = 24 if tiled else 16
    order = ">" if tiled else "<"
    dtype = np.dtype(f"{order}u{bits//8}")
    top = (1 << bits) - 1
    mid = 1 << (bits-1)
    yy, xx = np.indices((size, size))
    cy, cx = np.indices((size//sy, size//sx))
    y, cb, cr = [((p*(top//255)).astype(dtype)) for p in
                 (65 + 2*yy + xx, 100 + 4*cy + cx, 145 + cy - 3*cx)]
    if planar:
        planes = [y, cb, cr]
        shape = (3, size, size)
    else:
        cells = y.reshape(size//sy, sy, size//sx, sx).transpose(0, 2, 1, 3)
        planes = [np.dstack((cells.reshape(*cy.shape, -1), cb, cr))]
        shape = (size, size, 3)
    rows = size if omit else 8
    blocks = []
    for plane in planes:
        if tiled:
            h, w = plane.shape[:2]
            padded = np.zeros((h*4//3, w*4//3, *plane.shape[2:]), dtype=dtype)
            padded[:h, :w] = plane
            blocks.extend(tile.tobytes() for row in np.split(padded, 2) for tile in np.split(row, 2, axis=1))
        else:
            blocks.extend(block.tobytes() for block in np.split(plane, size//rows))
    tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50707, "B", 4, (1, 4, 0, 0), False),
            (531, "H", 1, 2 if cosited else 1, False)]
    if not omit:
        tags.append((530, "H", 2, (sx, sy), False))
    with tifffile.TiffWriter(src, bigtiff=big, byteorder=order) as tif:
        tif.write(iter(blocks), shape=shape, dtype=dtype, compression=8, photometric="rgb",
                  planarconfig=2 if planar else 1, rowsperstrip=rows, tile=(16, 16) if tiled else None, metadata=None,
                  subfiletype=1, subifds=1, extratags=tags)
        tif.write(np.zeros((32, 32, 3), "u2"), photometric="rgb", metadata=None)
    with tifffile.TiffFile(src, mode="r+") as tif:
        page = tif.pages[0]
        page.pages[0].tags[262].overwrite(34892)
        page.tags[259].overwrite(1)
        page.tags[262].overwrite(6)
        assert (530 in page.tags) != omit
    if big and sparse:
        relocate_big_blocks(src)
    d = 0 if cosited else .5
    chroma = []
    for plane in (cb, cr):
        for axis, step in enumerate((sy, sx)):
            plane = np.apply_along_axis(lambda row: np.interp(
                (np.arange(size)+d)/step-d, np.arange(len(row)), row), axis, plane)
        chroma.append(np.floor(plane+.5))
    expected = np.dstack((y, *chroma)).astype("<u2")
    if output(cli, src, "extract", "preview", suffix="raw") != expected.tobytes():
        raise AssertionError((sx, sy, planar, cosited, "uncompressed samples"))
    rgb = to_rgb(expected, bits, (0, top, mid, top, mid, top))
    compare(output(cli, src, "extract", "preview", "--bits", bits), rgb, bits)
    if not big and dest:
        shutil.copyfile(src, dest / ("preview-planar-tiles.dng" if planar else "preview-packed-tiles.dng"))
    with tifffile.TiffFile(src, mode="r+") as tif:
        counts = list(tif.pages[0].databytecounts)
        counts[-1] -= 1
        tif.pages[0].tags[325 if tiled else 279].overwrite(counts)
    output(cli, src, "extract", "preview", suffix="raw", reject=True)


def nv16(cli, src, big, sparse):
    """DJI #3214. The two planes have independent padding to 16 rows."""
    w, h = 32, 24
    y = np.arange(h*w, dtype="u1").reshape(h, w)
    cb = np.arange(h*w//2, dtype="u1").reshape(h, w//2)//4 + 80
    cr = 198 - cb//3
    uv = np.stack((cb, cr), axis=-1).reshape(h, w)
    data = b"".join(np.pad(a, ((0, 8), (0, 0)), constant_values=255).tobytes() for a in (y, uv))
    tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50707, "B", 4, (1, 4, 0, 0), False),
            (271, "s", 0, "DJI", False), (530, "H", 2, (2, 2), False), (531, "H", 1, 2, False)]
    with tifffile.TiffWriter(src, bigtiff=big) as tif:
        tif.write(iter([data]), shape=(h, w, 3), dtype="u1", compression=8, photometric="rgb",
                  rowsperstrip=h, metadata=None, subfiletype=1, subifds=1, extratags=tags)
        tif.write(np.zeros((32, 32, 3), "u2"), photometric="rgb", metadata=None)
    with tifffile.TiffFile(src, mode="r+") as tif:
        tif.pages[0].pages[0].tags[262].overwrite(34892)
        tif.pages[0].tags[259].overwrite(1)
        tif.pages[0].tags[262].overwrite(6)
    if big and sparse:
        relocate_big_blocks(src)
    chroma = [np.floor(np.array([np.interp(np.arange(w)/2, np.arange(w//2), row)
                                for row in plane])+.5) for plane in (cb, cr)]
    expected = np.dstack((y, *chroma)).astype("<u2")
    if output(cli, src, "extract", "preview", suffix="raw") != expected.tobytes():
        raise AssertionError("padded NV16 samples")
    compare(output(cli, src, "extract", "preview"), to_rgb(expected, 8, (0, 255, 128, 255, 128, 255)), 8)
    report = subprocess.run([*cli, "check", src], capture_output=True)
    if report.returncode != 1 or b"NV16" not in report.stdout:
        raise AssertionError(report)
    for delta in (-1, 1):
        with tifffile.TiffFile(src, mode="r+") as tif:
            tif.pages[0].tags[279].overwrite(len(data)+delta)
        output(cli, src, "extract", "preview", suffix="raw", reject=True)


def legacy(src, minor):
    # A category-16 difference followed by +1. Only DNG 1.0 uses 16 explicit bits.
    prefix = bytes.fromhex("ffd8 ffc3 000b 10 0001 0002 01 00 11 00"
                           " ffc4 0015 00 01 01") + bytes(14) + bytes.fromhex(
                               "10 01 ffda 0008 01 00 00 01 00 00")
    block = prefix + (b"\x3f\xff\x00\xdf" if minor == 0 else b"\x5f") + b"\xff\xd9"
    tags = [(274, "H", 1, 1, False), (50706, "B", 4, (1, minor, 0, 0), False)]
    with tifffile.TiffWriter(src) as tif:
        for kwargs in [dict(extratags=tags, subfiletype=1, subifds=1), {}]:
            tif.write(iter([block]), shape=(1, 2), dtype="u2", compression=7,
                      photometric="minisblack", metadata=None, **kwargs)
    with tifffile.TiffFile(src, mode="r+") as tif:
        root = tif.pages[0]
        root.pages[0].tags[262].overwrite(34892)
        for page in (root, root.pages[0]):
            page.tags[258].overwrite(16)


def check(cli, src, case, bits, big, sparse, dest):
    samples, rgb = fixture(src, case, bits, big)
    if big and sparse:
        relocate_big_blocks(src)
    if case == "phone":
        # One complete JPEG, including when its offset is above 4 GiB.
        with tifffile.TiffFile(src, mode="r+") as tif:
            tags = tif.pages[0].tags
            tags[278].overwrite(1)
            tags[277].overwrite(1)
            tags[532].overwrite(1, dtype=4)
    width = 8 if bits == 8 else 16
    actual = output(cli, src, "extract", "preview", "--bits", width)
    if actual.shape != rgb.shape or np.abs(actual-rgb*((1 << width)-1)).max() > .501:
        raise AssertionError((case, bits, actual[0, 0], rgb[0, 0], "max",
                              np.abs(actual-rgb*((1 << width)-1)).max()))
    if bits > 8 and output(cli, src, "extract", "preview", suffix="raw") != samples.astype("<u2").tobytes():
        raise AssertionError("lossless YCbCr codes changed")
    if not big and dest:
        shutil.copyfile(src, dest / f"preview-{case}-{bits}.dng")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, nargs="+")
    parser.add_argument("--sparse", action="store_true")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as folder:
        src = Path(folder)/"color.dng"
        for big in (False, True):
            nv16(args.cli, src, big, args.sparse)
            for bits in (8, 16):
                plain_gray(args.cli, src, bits, big, args.sparse)
            for sx, sy, planar, cosited, bits in ((1, 1, False, False, 8), (2, 1, False, False, 8),
                                                  (2, 2, False, True, 8), (4, 2, False, False, 16),
                                                  (2, 2, True, False, 8)):
                plain_chroma(args.cli, src, sx, sy, planar, cosited, bits, big, args.sparse)
            plain_chroma(args.cli, src, 2, 2, False, False, 8, big, args.sparse, omit=True)
            plain_chroma(args.cli, src, 1, 1, False, False, 8, big, args.sparse, omit=True)
            for planar in (False, True):
                plain_chroma(args.cli, src, 2, 2, planar, False, 16, big, args.sparse, tiled=True, dest=args.output)
            for kind in ("sof3", "rgb", "lossy", "zip", "zip16"):
                rgb_preview(args.cli, src, kind, big, args.sparse, args.output)
            for case, bits in (("limited", 8), ("app14", 8), ("phone", 8), ("coeff", 8), ("gray", 12),
                               ("gray", 16), ("coeff", 16), ("separate", 8), ("separate", 12),
                               ("422", 16), ("420", 16)):
                check(args.cli, src, case, bits, big, args.sparse, args.output)
        for minor in (0, 1):
            legacy(src, minor)
            for opts in [("raw",), ("extract", "preview")]:
                if output(args.cli, src, *opts, suffix="raw") != b"\x00\x00\x01\x00":
                    raise AssertionError(("category 16", minor, opts))
        for case, tag, value in (("coeff", 529, rational((1, 0, 0))),
                                 ("limited", 532, rational((16, 16, 128, 240, 128, 240))),
                                 ("separate", 531, 3)):
            fixture(src, case, 8, False)
            with tifffile.TiffFile(src, mode="r+") as tif:
                tif.pages[0].tags[tag].overwrite(value)
            output(args.cli, src, "extract", "preview", reject=True)
    print("TIFF color, positioning, planar chroma, legacy SOF3 and invalid tags passed")


if __name__ == "__main__":
    main()
