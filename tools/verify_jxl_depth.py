#!/usr/bin/env python3
"""Check native 8–16 bit JPEG XL codes and embedded ICC profiles without downloads.

Requires the verify_jxl_repack.py tools plus Pillow with ImageCms.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import imagecodecs
import numpy as np
from PIL import ImageCms
import tifffile

from verify_icc import curve, profile
from verify_jxl_repack import compare


def pattern(bits, rgb):
    shape = (49, 65, 3) if rgb else (49, 65)
    dtype = np.uint8 if bits == 8 else np.uint16
    pixels = np.random.default_rng(52546).integers(0, 1 << bits, shape, dtype=dtype)
    pixels[0, 0], pixels[0, 1] = 0, 1
    pixels[0, 2], pixels[0, 3] = (1 << bits) - 2, (1 << bits) - 1
    return pixels


def pnm(pixels, bits):
    # djxl's PNM output retains MAXVAL, using one byte at 8 bits and big endian above.
    h, w = pixels.shape[:2]
    header = f"P{6 if pixels.ndim == 3 else 5}\n{w} {h}\n{(1 << bits) - 1}\n"
    return header.encode() + pixels.astype("u1" if bits == 8 else ">u2").tobytes()


def pack(path, pixels, bits, bayer, data):
    rgb = pixels.ndim == 3
    # Identity camera matrix and neutral white balance for verify_backends.mjs.
    matrix = tuple(v for i in range(9) for v in (int(i % 4 == 0), 1))
    tags = [(50706, "B", 4, (1, 7, 1, 0), False),
            (50721, "2i", 9, matrix, False), (50728, "2I", 3, (1, 1) * 3, False)]
    if not rgb:
        tags += [(33421, "H", 2, (2, 2), False),
                 (33422, "B", 4, tuple(map("RGB".index, bayer)), False)]
    tifffile.imwrite(path, iter([data]), shape=pixels.shape, dtype=pixels.dtype,
                     bitspersample=bits, compression=52546, photometric="rgb" if rgb else "cfa",
                     rowsperstrip=pixels.shape[0], metadata=None, extratags=tags)
    with tifffile.TiffFile(path, mode="r+") as tif:
        page = tif.pages[0]
        if rgb:
            page.tags[262].overwrite(34892)  # LinearRaw without ExtraSamples
        if page.tags[258].value != ((bits,) * 3 if rgb else bits):
            raise ValueError(f"{path.name}: wrong TIFF BitsPerSample")
        tif.filehandle.seek(page.dataoffsets[0])
        return tif.filehandle.read(page.databytecounts[0])


def check(cli, path, pixels, bits, bayer, data, xyb=False):
    data = pack(path, pixels, bits, bayer, data)
    stream = imagecodecs.jpegxl_info(data)
    if stream["bitspersample"] != bits or stream["xyb"] != xyb:
        raise ValueError(f"{path.name}: expected {bits} bits, XYB={xyb}")
    info = json.loads(subprocess.check_output([cli, "info", path]))
    for key, value in dict(bits=bits, jxl_bits=bits, bayer=bayer, compression=52546).items():
        if info.get(key) != value:
            raise ValueError(f"{path.name}: info.{key}={info.get(key)}, expected {value}")
    jxl = path.with_suffix(".jxl")
    jxl.write_bytes(data)
    out = path.with_suffix(".ppm" if pixels.ndim == 3 else ".pgm")
    subprocess.run(["djxl", jxl, out, "--bits_per_sample=0", "--num_threads=0", "--quiet"], check=True)
    if xyb:
        # The default decoder output uses the encoded transfer function,
        # or linear sRGB / gray with an embedded ICC profile.
        header = pnm(pixels, bits).split(b"\n", 3)[:3]
        *actual, codes = out.read_bytes().split(b"\n", 3)
        if actual != header:
            raise ValueError(f"{path.name}: wrong djxl PNM header")
        pixels = np.frombuffer(codes, ">u2").reshape(pixels.shape)
    elif out.read_bytes() != pnm(pixels, bits):
        raise ValueError(f"{path.name}: djxl changed PNM header or original codes")
    compare(cli, path, pixels, xyb)


def icc_stream(folder, pixels, distance):
    gray = pixels.ndim == 2
    if gray:
        icc = profile(2, b"GRAY", b"XYZ ", {b"kTRC": curve(0, 900, 3000, 19000, 39000, 65535)})
    else:
        icc = bytearray(ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes())
    if distance and not gray:
        # cjxl can replace standard sRGB with an enum in XYB. Give the shared
        # parametric RGB curve a custom exponent (ICC s15Fixed16Number).
        g = icc.index(b"para\0\0\0\0\0\3\0\0") + 12
        icc[g:g+4] = round(2.35 * 65536).to_bytes(4, "big")
    icc_path, source, jxl = (folder / f"input-{distance}.{ext}"
                             for ext in ("icc", "pgm" if gray else "ppm", "jxl"))
    icc_path.write_bytes(icc)
    source.write_bytes(pnm(pixels, 16))
    subprocess.run(["cjxl", source, jxl, "-d", str(distance), "-x", f"icc_pathname={icc_path}",
                    "--num_threads=0", "--quiet"], check=True)
    report = subprocess.check_output(["jxlinfo", "-v", jxl], text=True)
    if "ICC profile" not in report:
        raise ValueError(f"missing embedded ICC profile: {report}")
    return jxl.read_bytes()


def check_near_black(cli, folder):
    # Keep the scene order and seed of the original 332x240 regression.
    rng = np.random.default_rng(11)
    y, x = np.mgrid[:240, :332]
    base = np.stack([.5 + .42 * np.sin(x / 9 + k) * np.cos(y / 7 + 1.7 * k)
                     for k in range(3)], axis=-1) * 65535
    source, stream = folder / "scene.ppm", folder / "scene.jxl"
    for tf, nits in (("DCI", 255), ("709", 255), ("SRG", 255), ("PeQ", 1000),
                     ("PeQ", 4000), ("g0.4545455", 255), ("Lin", 255), ("HLG", 1000)):
        for level in ("mid", "dark"):
            scene = (base + rng.normal(0, 65535 * .004, base.shape)).clip(0, 65535).round()
            if level == "dark":
                scene = ((scene / 65535) ** 6 * 300).round()
            pixels = scene.astype(np.uint16)
            source.write_bytes(pnm(pixels, 16))
            subprocess.run(["cjxl", source, stream, "-x", f"color_space=RGB_D65_202_Rel_{tf}",
                            f"--intensity_target={nits}", "-d", "0.5", "-e", "4",
                            "--num_threads=0", "--quiet"], check=True)
            path = folder / f"jxl-{tf}-{nits}-{level}.dng"
            check(cli, path, pixels, 16, "NoCFA", stream.read_bytes(), xyb=True)

    # Inter-channel cancellation makes near-black sRGB sensitive to the
    # inverse transform even outside the smooth gradients above.
    pixels = pattern(16, True)
    source.write_bytes(pnm(pixels, 16))
    for mode, flags in (("sequential", []), ("ac", ["--progressive_ac"]),
                        ("qac", ["--qprogressive_ac"]),
                        ("dc-ac", ["--progressive_dc=2", "--progressive_ac"])):
        subprocess.run(["cjxl", source, stream, "-d", "0.5", "-e", "7", *flags,
                        "--num_threads=0", "--quiet"], check=True)
        path = folder / f"jxl-srgb-{mode}.dng"
        check(cli, path, pixels, 16, "NoCFA", stream.read_bytes(), xyb=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--near-black", action="store_true",
                        help="also check steep curves against an AVX2/FMA build of djxl")
    parser.add_argument("--output", type=Path, help="keep verified DNGs for verify_backends.mjs")
    args = parser.parse_args()
    cli = args.cli.resolve()
    with tempfile.TemporaryDirectory() as work:
        folder = Path(work)
        for bits in range(8, 17):
            for bayer in ("GRBG", "RGGB", "NoCFA"):
                pixels = pattern(bits, bayer == "NoCFA")
                data = imagecodecs.jpegxl_encode(pixels, bitspersample=bits, lossless=True, numthreads=1)
                path = folder / f"jxl-{bayer.lower()}-{bits}.dng"
                check(cli, path, pixels, bits, bayer, data)
        for distance, bayer in ((0, "NoCFA"), (1, "NoCFA"), (1, "RGGB")):
            pixels = pattern(16, bayer == "NoCFA")
            path = folder / (f"jxl-xyb-icc-{bayer.lower()}.dng" if distance else "jxl-icc.dng")
            data = icc_stream(folder, pixels, distance)
            check(cli, path, pixels, 16, bayer, data, xyb=bool(distance))
        if args.near_black:
            check_near_black(cli, folder)
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            for path in folder.glob("jxl-*.dng"):
                with (args.output / path.name).open("xb") as out:
                    out.write(path.read_bytes())


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
