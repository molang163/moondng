#!/usr/bin/env python3
"""Compare moondng raw with libjxl's float32 output, offline.

Cache the CC0 HDRMerge input with verify_storage.py --fetch-only --sample fp16-plain.
Run: python3 tools/verify_jxl_half.py --cache /tmp/dngs --cli ./moondng
Requires djxl 0.13, numpy, tifffile and imagecodecs.
"""
import argparse
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import imagecodecs
import numpy as np
import tifffile

from verify_raw import sample_file
from verify_storage import SAMPLES


def hdrmerge(cache):
    # This is a crop from an uncompressed HDRMerge DNG, re-encoded here.
    source = sample_file(next(s for s in SAMPLES if s["id"] == "fp16-plain"), cache, False)
    with tifffile.TiffFile(source) as tif:
        root = tif.pages[0]
        page = next(p for p in root.pages if not p.subfiletype)
        profile = [root.tags[i] for i in (50708, 50721, 50728, 50778)]
        levels = [page.tags[i] for i in (50713, 50714, 50717, 33421, 33422)]
        tags = [(t.code, t.dtype, t.count, t.value, False) for t in profile + levels]
        # Even offsets preserve CFA and black-level phase.
        return page.asarray(maxworkers=1)[1824:1952, 2912:3104].copy(), tags


def pack(path, shape, blocks, rows, tags, white, distance):
    rgb = len(shape) == 3
    if not tags:
        matrix = tuple(v for i in range(9) for v in (int(i % 4 == 0), 1))
        n = 3 if rgb else 1
        tags = [(50708, "s", 0, "Synthetic JPEG XL", False), (50778, "H", 1, 21, False),
                (50721, "2i", 9, matrix, False), (50728, "2I", 3, (1, 1) * 3, False),
                (50717, "I", n, (white,) * n, False)]
        if not rgb:
            tags += [(33421, "H", 2, (2, 2), False), (33422, "B", 4, (0, 1, 1, 2), False)]
    tags = tags + [(50706, "B", 4, (1, 7, 1, 0), False), (52553, "f", 1, distance, False)]
    tifffile.imwrite(path, iter(blocks), shape=shape, dtype="f2", compression=52546,
                     photometric="rgb" if rgb else "cfa", rowsperstrip=rows,
                     metadata=None, extratags=tags)
    if rgb:
        with tifffile.TiffFile(path, mode="r+") as tif:
            tif.pages[0].tags[262].overwrite(34892)  # LinearRaw without ExtraSamples


def reference(path):
    # Reading the actual strips as NPY avoids rounding lossy reconstruction back to half.
    with tifffile.TiffFile(path) as tif:
        page = tif.pages[0]
        strips = []
        for offset, length in zip(page.dataoffsets, page.databytecounts):
            tif.filehandle.seek(offset)
            data = tif.filehandle.read(length)
            out = subprocess.check_output(["djxl", "-", "-", "--output_format=npy",
                                           "--num_threads=0", "--quiet"], input=data)
            frame, = np.load(io.BytesIO(out))
            if frame.dtype != np.float32 or frame.shape[2] != page.samplesperpixel:
                raise ValueError(f"{path.name}: unexpected djxl output {frame.shape} {frame.dtype}")
            strips.append(frame)
        return np.concatenate(strips).reshape(page.shape)


def check(cli, path, shape, blocks, *, rows=None, tags=None, white=1, distance=0,
          original=None, limit=0, reject=None):
    pack(path, shape, blocks, rows or shape[0], tags, white, distance)
    ref = reference(path)
    if np.any(~np.isfinite(ref)) != (reject == "non-finite"):
        raise ValueError(f"{path.name}: unexpected finite/non-finite samples from djxl")
    if original is not None and ref.tobytes() != original.astype("f4").tobytes():
        raise ValueError(f"{path.name}: djxl changed lossless samples")
    out = path.with_suffix(".raw")
    if reject:
        result = subprocess.run([cli, "raw", path, out], capture_output=True, text=True)
        if result.returncode != 1 or reject not in result.stderr or out.exists():
            raise ValueError(f"{path.name}: expected rejection for {reject}, got {result.stderr}")
        print(f"{path.name}: rejected ({reject})")
        return
    if distance and np.array_equal(ref, ref.astype("f2")):
        raise ValueError(f"{path.name}: expected reconstruction beyond half precision")
    info = json.loads(subprocess.check_output([cli, "info", path]))
    fields = dict(bits=16, jxl_bits=16, sample_format=3, compression=52546,
                  width=shape[1], height=shape[0], samples_per_pixel=3 if len(shape) == 3 else 1,
                  strip_count=len(blocks), jxl_distance=distance)
    for key, value in fields.items():
        if info.get(key) != value:
            raise ValueError(f"{path.name}: info.{key}={info.get(key)}, expected {value}")
    subprocess.run([cli, "raw", path, out], check=True)
    got = np.frombuffer(out.read_bytes(), "<f4").reshape(shape)
    if not limit:
        bad = got.view("<u4") != ref.view("u4")  # includes negative zero
        if bad.any():
            i = tuple(map(int, np.unravel_index(bad.argmax(), shape)))
            raise ValueError(f"{path.name} at {i}: moondng={got[i]}, djxl={ref[i]}")
        print(f"{path.name}: {got.size:,} FP32 bit patterns match djxl")
        return
    delta = np.abs(got - ref)
    # Near zero use an absolute tolerance, increasing with HDR magnitude.
    scaled = delta / (1 + np.abs(ref))
    print(f"{path.name}: {got.size:,} values vs djxl, max_abs={delta.max():.7g}, "
          f"mean_abs={delta.mean():.7g}, max_scaled={scaled.max():.7g}")
    if not np.all(scaled <= limit):
        i = tuple(map(int, np.unravel_index(scaled.argmax(), shape)))
        raise ValueError(f"{path.name} at {i}: moondng={got[i]}, djxl={ref[i]}, limit={limit}")


def boundaries(cli, folder):
    # Freeze tiny synthetic libjxl 0.13 codestreams so encoder choices cannot
    # remove the very frame/flag combinations being tested.
    pixels = np.full((97, 200), 0.5, "f2")
    pixels[:96] = np.linspace(0, 1, 200, dtype="f2")
    first = imagecodecs.jpegxl_encode(pixels[:96], lossless=True)
    for name, flags in (("short", "01"), ("short-gabor", "11")):
        # 200x1 Modular constant 0.5. Only the default Gabor bit changes.
        last = bytes.fromhex(f"ff0a00008e31028a16010802{flags}0038004b188b1580ddd97f082f86500060")
        check(cli, folder / f"{name}.dng", pixels.shape, [first, last], rows=96,
              original=pixels)
    dot = bytes.fromhex("ff0a00104640d1220800110024004b188b15c279fc00c0")
    check(cli, folder / "dot-gabor.dng", (1, 1), [dot], original=np.array([[0.5]]))
    col = bytes.fromhex("ff0a28000030028a16010800110058004b188b15420ad8b80020fd10007c0084fdffa3f83433")
    check(cli, folder / "column-gabor.dng", (6, 1), [col], limit=1e-6)
    # cjxl -d 1 -e 3 --resampling=2 --gaborish=1, 6x2 ramp 0..44000 step
    # 4000, with a binary16 sRGB header. Its sampled size is 3x1.
    small = bytes.fromhex("ff0a08000a304a8a1b014013880200c4006713285d9228328e4dd2091c92c42a0d"
                          "204a993993c1aa24910c61e7ea089c8abfddfe5f6c539a8bec3b0810b70e002200")
    check(cli, folder / "resampled.dng", (2, 6), [small], distance=1, limit=1e-5)
    # Insert a zero-filled level-1 LF frame (5x1) before a 36x5 frame.
    for name, flags in (("lf-gabor", "04"), ("lf", "00")):
        data = bytes.fromhex(f"ff0a20004630028a1601 0a00{flags}00 18004b188b158201 "
                             "0800010038004b188b1580ddd37f14af6e480040")
        check(cli, folder / f"{name}.dng", (5, 36), [data])
    for name, value in (("nan", np.nan), ("infinity", np.inf)):
        a = np.full((5, 6), value, dtype="f2")
        check(cli, folder / f"{name}.dng", a.shape, [imagecodecs.jpegxl_encode(a, lossless=True)],
              reject="non-finite")


def modular_features(cli, folder):
    # Freeze frame headers and flag combinations independently of the installed
    # encoder's heuristics. All color planes must be expanded before filtering.
    rgb = bytes.fromhex("ff0a28104600458b")
    up = bytes.fromhex("ff0a58104600458b")  # same payload, 2x upsampling
    body = bytes.fromhex("4b3846dced15848a34288b9b019ce4c0490ebcc911000351ee02006906090028d206fb1f"
                         "10f95fd5110224c00a")
    shape = (6, 6, 3)
    for name, flags in (("gabor", "1100"), ("epf", "21007800"), ("both", "5100f000")):
        data = rgb + bytes.fromhex(f"0800{flags} b400") + body
        check(cli, folder / f"{name}.dng", shape, [data], distance=0.5, limit=1e-8)

    # Save the first frame to reference slot zero. Add its values to the
    # second frame, or copy a 2x2 patch at (2, 2) to the top left.
    blend = rgb + bytes.fromhex("0c000000b400") + body + bytes.fromhex("08400400b400") + body
    check(cli, folder / "blend.dng", shape, [blend])
    patch = bytes.fromhex("58001000d400f20f1a429094022ee11871b757102ad2a02c6e067092032739f02647000c"
                          "44b90b00a4192400a0481bec7f40e47f55470890002b00")
    check(cli, folder / "patch.dng", shape, [rgb + bytes.fromhex("0c400000b400") + body + patch])
    check(cli, folder / "ycbcr.dng", shape, [rgb + bytes.fromhex("4800400000b400") + body],
          distance=0.5, limit=2e-7)

    # Noise must be synthesized at output resolution, also for monochrome.
    mono = bytes.fromhex("ff0a28104640d122180010007c00082080000208208000024b38499044c6150a8d890700"
                         "c03011416626c7715d")
    check(cli, folder / "gray-noise.dng", (6, 6), [mono], distance=0.5, limit=1e-8)
    noise = up + bytes.fromhex("18081000dc0008208000020820800002") + body
    check(cli, folder / "up-noise.dng", (12, 12, 3), [noise], distance=0.5, limit=1e-7)
    # Default Gabor, patch, a spline from (1, 1) to (5, 2), 2x and noise.
    effects = bytes.fromhex("a8800011009401f20f1a42909402ca3f68084128de00000000000000c000000000000000"
                            "0000000000000000c00000000000000000020820800002082080c0128e11777b05a1220d"
                            "cae2660027397092036f7204c04094bb00409a4102008ab4c1fe0744fe5775840009b002")
    data = up + bytes.fromhex("8c400000b400") + body + effects
    check(cli, folder / "effects.dng", (12, 12, 3), [data], distance=0.5, limit=1e-6)

    # A VarDCT frame with UseLfFrame. Its Modular helper supplies a single
    # 0.5 sample per channel, including in the one-plane grayscale case.
    ac = bytes.fromhex("e00310020018016713285d9208a590c45102eae02a49a4553d6cbb1d4cb8883cf10f77ef"
                       "1efd7a344e4fc77abecc75d9a4b4292d57d5dc2264a688ee48f06e22652448071c02a987"
                       "8403a49110")
    gray = bytes.fromhex("ff0a28104640d1220a00000024004b188b15c279fc00c0")
    color = rgb + bytes.fromhex("0a0000002c004b188b15c279c11f800030")
    check(cli, folder / "gray-lf.dng", (6, 6), [gray + ac], distance=0.5, limit=1e-6)
    check(cli, folder / "rgb-lf.dng", shape, [color + ac], distance=0.5, limit=1e-6)
    nan = bytes.fromhex("ff0a28104640d1220a00000028004b188b1542828003c007")
    check(cli, folder / "gray-lf-nan.dng", (6, 6), [nan + ac], reject="non-finite")


def verify(cli, folder, cache):
    codes = np.arange(65536, dtype="u2").view("f2")
    finite = codes[np.isfinite(codes)].reshape(248, 256)
    check(cli, folder / "finite.dng", finite.shape,
          [imagecodecs.jpegxl_encode(finite, lossless=True, usecontainer=True)], original=finite)
    crop, tags = hdrmerge(cache)
    check(cli, folder / "jxl-half-hdrmerge.dng", crop.shape,
          [imagecodecs.jpegxl_encode(crop, lossless=True)], tags=tags, original=crop)

    modular_features(cli, folder)

    y, x = np.mgrid[:72, :72]
    rgb = np.stack([x/40 - 0.125, y/35 + 0.02, (x+y)/30], axis=-1).astype("f2")
    # VarDCT with and without XYB, retaining negative residuals and highlights.
    for name, xyb in (("vardct", False), ("xyb", True)):
        pixels = np.abs(rgb) if xyb else rgb
        data = imagecodecs.jpegxl_encode(pixels, distance=0.5, perceptualheuristics=xyb,
                                         primaries="BT2100" if xyb else "SRGB")
        stream = imagecodecs.jpegxl_info(data)
        if stream["xyb"] != xyb or stream["dtype"] != np.float16:
            raise ValueError(f"{name}: expected binary16, XYB={xyb}")
        check(cli, folder / f"jxl-half-{name}.dng", rgb.shape, [data],
              white=5, distance=0.5, limit=1e-5)
    boundaries(cli, folder)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--output", type=Path, help="keep verified DNGs for verify_backends.mjs")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as work:
        folder = Path(work)
        verify(args.cli.resolve(), folder, args.cache)
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            for path in folder.glob("jxl-half-*.dng"):
                with (args.output / path.name).open("xb") as out:
                    out.write(path.read_bytes())


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
