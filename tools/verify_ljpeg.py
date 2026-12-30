#!/usr/bin/env python3
"""Check the public SOF3 package against libjpeg-turbo 3 and LibRaw.

See docs/components/sof3 for build and input instructions. LibRaw can
unpack DNGs but cannot encode SOF3. Use original camera streams on input
and replace the strip in temporary copies for the return direction.
"""
import argparse
from pathlib import Path
import shutil
import struct
import subprocess
from tempfile import TemporaryDirectory

import imagecodecs
import numpy as np
import tifffile


def compare(actual, expected, label):
    actual = actual.ravel()
    expected = expected.ravel()
    if actual.size != expected.size:
        raise ValueError(f"{label}: got {actual.size} values, expected {expected.size}")
    if not np.array_equal(actual, expected):
        i = np.argmax(actual != expected)
        raise ValueError(f"{label}: sample {i} is {actual[i]}, expected {expected[i]}")


def check(codec, directory, data, expected, shape, mode="same"):
    src, raw, out = (Path(directory) / f for f in ("in.jpg", "codes.u16", "out.jpg"))
    src.write_bytes(data)
    text = subprocess.check_output([*codec, src, raw, out, mode], text=True)
    header = tuple(map(int, text.split()))
    if header != shape:
        raise ValueError(f"read_header: {header} != {shape}")
    compare(np.fromfile(raw, "<u2"), expected, f"decode {shape}")
    encoded = out.read_bytes()
    # The standalone encoder starts with SOI and SOF3. Also check that
    # it really obeyed the requested predictor instead of always using 1.
    bits, height, width, channels = struct.unpack_from(">BHHB", encoded, 6)
    sos = encoded.index(b"\xff\xda")
    predictor = encoded[sos + 5 + 2 * channels]
    if encoded[:4] != b"\xff\xd8\xff\xc3" or (width, height, channels, bits) != shape[:4]:
        raise ValueError(f"wrong encoded frame for {shape}")
    if mode == "same" and predictor != shape[4]:
        raise ValueError(f"encoded predictor {predictor} != {shape[4]}")
    decoded = imagecodecs.jpeg8_decode(encoded, colorspace="UNKNOWN", outcolorspace="UNKNOWN")
    compare(decoded, expected, f"libjpeg-turbo reading encoded {shape}")
    return encoded, predictor


def check_strip(libraw, tmp, stream, pixels, bits, label):
    # Like camera strips, group adjacent CFA samples into JPEG components.
    # LibRaw takes a DNG, so make a one-strip wrapper with no pixel edits.
    rows, columns, channels = pixels.shape
    matrix = tuple(x for a in (1, 0, 0, 0, 1, 0, 0, 0, 1) for x in (a, 1))
    tags = [(50706, "B", 4, (1, 4, 0, 0), False), (50707, "B", 4, (1, 1, 0, 0), False),
            (50708, "s", 0, "SOF3 check", False), (274, "H", 1, 1, False),
            (33421, "H", 2, (2, 2), False), (33422, "B", 4, (0, 1, 1, 2), False),
            (50721, "2i", 9, matrix, False), (50728, "2I", 3, (1, 1) * 3, False),
            (50778, "H", 1, 21, False)]
    path = tmp / f"{label}.dng"
    tifffile.imwrite(path, iter([stream]), shape=(rows, columns * channels),
                     dtype=pixels.dtype, photometric=32803, compression=7, bitspersample=bits,
                     metadata=None, subfiletype=0, extratags=tags, rowsperstrip=rows)
    compare(unpack(libraw, path, tmp / f"{label}.raw"), pixels,
            f"LibRaw reading {label} ({bits} bits, {channels} channels)")


def synthetic(codec, libraw=None):
    rng = np.random.default_rng(20261229)
    total = 0
    for bits in range(2, 17):
        for channels in range(1, 5):
            pixels = rng.integers(1 << bits, size=(25, 31, channels),
                                  dtype=np.uint8 if bits <= 8 else np.uint16)
            pixels.flat[:3] = [0, 1 << (bits - 1), (1 << bits) - 1]
            for predictor in range(1, 8):
                stream = imagecodecs.jpeg8_encode(
                    pixels, bitspersample=bits, predictor=predictor, lossless=True,
                    colorspace="UNKNOWN", outcolorspace="UNKNOWN", subsampling="444")
                with TemporaryDirectory() as folder:
                    tmp = Path(folder)
                    shape = (31, 25, channels, bits, predictor, 0)
                    encoded, _ = check(codec, tmp, stream, pixels, shape)
                    if libraw is not None:
                        check_strip(libraw, tmp, stream, pixels, bits, f"turbo-{predictor}")
                        check_strip(libraw, tmp, encoded, pixels, bits, f"moon-{predictor}")
                total += pixels.size
    libraries = "libjpeg-turbo" if libraw is None else "libjpeg-turbo and LibRaw"
    print(f"{libraries}: 420 combinations, {total:,} samples per direction", flush=True)
    gray = rng.integers(256, size=(25, 31), dtype=np.uint8)
    for p in range(1, 8):
        stream = subprocess.check_output(["cjpeg", "-lossless", str(p), "-restart", "1"],
                                         input=b"P5\n31 25\n255\n" + gray.tobytes())
        with TemporaryDirectory() as tmp:
            check(codec, tmp, stream, gray, (31, 25, 1, 8, p, 31))
    print("cjpeg: 7 restart streams, 24 row boundaries each", flush=True)


def unpack(libraw, src, dest):
    subprocess.run([libraw, src, dest, "--stored"], stdout=subprocess.DEVNULL, check=True)
    return np.fromfile(dest, "=u2")


def camera(codec, libraw, path, tmp):
    with tifffile.TiffFile(path) as tif:
        pages = (q for p in tif.pages for q in (p, *(p.pages or ())))
        raw = max(pages, key=lambda q: q.imagewidth * q.imagelength)
        # These three cameras group adjacent CFA sites into two channels.
        if (raw.compression != 7 or raw.is_tiled or len(raw.dataoffsets) != 1
                or any(raw.tags[t].dtype != 4 for t in (273, 279))):
            raise ValueError(f"{path}: expected one SOF3 strip with LONG offset and count")
        pos, count = (raw.tags[t].valueoffset for t in (273, 279))
        tif.filehandle.seek(raw.dataoffsets[0])
        stream = tif.filehandle.read(raw.databytecounts[0])
        shape = (raw.imagewidth // 2, raw.imagelength, 2, raw.bitspersample, 1, 0)
        endian = tif.byteorder
    expected = unpack(libraw, path, tmp / "before.raw")
    encoded, mode = check(codec, tmp, stream, expected, shape, "auto")
    copy = tmp / "check.dng"
    shutil.copyfile(path, copy)
    with copy.open("r+b") as f:
        new_offset = f.seek(0, 2)
        f.write(encoded)
        for at, value in ((pos, new_offset), (count, len(encoded))):
            f.seek(at)
            f.write(struct.pack(endian + "I", value))
    compare(unpack(libraw, copy, tmp / "after.raw"), expected, f"LibRaw {path.name}")
    print(f"{path.name}: {expected.size:,} samples, auto predictor {mode}", flush=True)
    return expected.size


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--codec", type=Path, required=True, help="verify_ljpeg executable or .wasm")
    parser.add_argument("--libraw", type=Path, required=True, help="libraw_dump executable")
    parser.add_argument("--samples", type=Path, required=True, help="directory with 873, 1376, 1955.dng")
    args = parser.parse_args()
    version = imagecodecs.jpeg8_version()
    if "libjpeg_turbo 3." not in version:
        raise SystemExit(f"expected libjpeg-turbo 3 in imagecodecs, got {version}")
    print(version, flush=True)
    codec = (["moonrun"] if args.codec.suffix == ".wasm" else []) + [args.codec.resolve()]
    synthetic(codec, args.libraw.resolve())
    total = 0
    for number in (873, 1376, 1955):
        with TemporaryDirectory() as tmp:
            total += camera(codec, args.libraw.resolve(), args.samples / f"{number}.dng", Path(tmp))
    print(f"LibRaw camera reads and re-encoded strips: {total:,} samples per direction")


if __name__ == "__main__":
    main()
