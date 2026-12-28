#!/usr/bin/env python3
"""Exercise TIFF/JPEG color tags, separate chroma planes and legacy DNG previews."""
import argparse
from pathlib import Path
import shutil
import tempfile

import imagecodecs as ic
import numpy as np
import tifffile

from verify_auxiliary import output, relocate_big_blocks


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
    # TIFF 6.0 pp. 87 and 91, extending normalized chroma coding to N bits.
    y, cb, cr = [(p.astype(float) - low)*span / ((high-low)*top)
                 for p, low, high, span in zip(samples.transpose(2, 0, 1), ranges[::2],
                                               ranges[1::2], (top, half-1, half-1), strict=True)]
    red, blue = y + (2-2*kr)*cr, y + (2-2*kb)*cb
    green = (y - kr*red - kb*blue) / kg
    rgb = np.dstack((red, green, blue)).clip(0, 1)
    return samples, rgb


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
