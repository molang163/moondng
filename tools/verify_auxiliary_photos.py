#!/usr/bin/env python3
"""Check every auxiliary image in cached CC0 DNGs against independent decoders.

Fetch: python3 tools/verify_auxiliary_photos.py --cache /tmp/dngs --fetch-only
Run: python3 tools/verify_auxiliary_photos.py --cli ./moondng --cache /tmp/dngs
Add --all to both steps for the full survey, or --jxl-cache DIR for a separate JPEG XL cache.
"""
import argparse
from io import BytesIO
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import imagecodecs
import numpy as np
from PIL import Image, ImageCms
import tifffile

from render_reference import numbers
from verify_jxl import SAMPLES as JXL_SAMPLES
from verify_raw import read_samples, sample_file
from verify_render import read_ppm16
from verify_rgb_tables import resample
from verify_storage import SAMPLES as STORAGE_SAMPLES


# NewSubfileType values present in these photographs.
ROLES = {1: "preview", 65537: "alternative", 16: "enhanced", 65540: "semantic"}


def layers(pages):
    for page in pages:
        if page.subfiletype in ROLES:
            yield page
        if page.pages:
            yield from layers(page.pages)


def check_info(info, pages, *, allow_empty):
    actual = info.get("auxiliary", [])
    if not pages and not allow_empty:
        raise ValueError("no auxiliary images in this sample")
    if len(actual) != len(pages):
        raise ValueError(f"expected {len(pages)} auxiliary IFDs, got {len(actual)}")
    for i, (page, item) in enumerate(zip(pages, actual)):
        expected = dict(index=i, role=ROLES[page.subfiletype], ifd_offset=page.offset,
                        width=page.imagewidth, height=page.imagelength,
                        compression=page.compression, photometric=page.photometric,
                        samples_per_pixel=page.samplesperpixel, subfile_type=page.subfiletype)
        if page.subfiletype == 65540:
            expected["semantic_name"] = page.tags.valueof(52526)
        if page.subfiletype == 16:
            expected["enhance_params"] = page.tags.valueof(51182)
        if page.compression == 52546:
            for key, tag in (("jxl_distance", 52553), ("jxl_effort", 52554), ("jxl_decode_speed", 52555)):
                expected[key] = page.tags.valueof(tag)
        for name, value in expected.items():
            if item.get(name) != value:
                raise ValueError(f"layer {i} {name}: expected {value}, got {item.get(name)}")
    # Prefer the largest rendered primary, even when a reduced RAW is larger (#7023).
    rendered = [i for i, p in enumerate(pages) if p.subfiletype == 1 and p.photometric in (2, 6)]
    best = max(rendered, default=None, key=lambda i: pages[i].imagewidth * pages[i].imagelength)
    if info.get("preferred_preview") != best:
        raise ValueError(f"expected preview {best}, got {info.get('preferred_preview')}")


def strip(page):
    offset, = page.dataoffsets
    size, = page.databytecounts
    file = page.parent.filehandle
    file.seek(offset)
    return file.read(size)


def cosited(data):
    """TIFF 6.0 p. 92. Reconstruct chroma at zero offset, not at cell centers."""
    with Image.open(BytesIO(data)) as jpeg:
        y, cb, cr = (p[1:3] for p in jpeg.layer)
    if cb != (1, 1) or cr != cb or y not in ((1, 1), (2, 1), (2, 2)):
        raise ValueError(f"unexpected JPEG sampling {y}, {cb}, {cr}")
    sx, sy = y
    # libjpeg duplicates samples with fancy interpolation disabled. Average
    # adjacent copies forward on each subsampled axis, rounding only once.
    samples = imagecodecs.jpeg_decode(data, colorspace="YCbCr", outcolorspace="YCbCr",
                                     fancyupsampling=False)
    # TIFF full range, with libjpeg's 5 decimal places and 16 fraction bits.
    r, g, b = .299, .587, .114
    red, blue = 2*(1-r), 2*(1-b)
    matrix = np.array([[0, red], [-b*blue/g, -r*red/g], [blue, 0]])
    weights = np.rint(matrix.round(5)*65536).astype("i4").T
    h, w = samples.shape[:2]
    out = np.empty_like(samples)
    for start in range(0, h, 64):
        stop = min(start + 64, h)
        luma = samples[start:stop, :, :1]
        c = samples[start:stop+sy-1, :, 1:].astype("u2")
        if sx == 2:
            c += np.take(c, np.arange(1, w+1), axis=1, mode="clip")
        if sy == 2:
            c = c[:len(luma)] + np.take(c, np.arange(1, len(luma)+1), axis=0, mode="clip")
        signed = ((c + sx*sy//2)//(sx*sy)).astype("i4") - 128
        out[start:stop] = np.clip(luma + ((signed @ weights + 32768) >> 16), 0, 255)
    return out


def decode(page):
    if page.photometric == 6 and page.tags.valueof(531) in (2, (2,)):
        if page.tags.valueof(529) not in (None, (299, 1000, 587, 1000, 114, 1000)) or (
                page.tags.valueof(532) not in (None, (0, 1, 255, 1, 128, 1, 255, 1, 128, 1, 255, 1))):
            raise ValueError("cosited reference requires full-range BT.601")
        return cosited(strip(page))
    if page.compression in (7, 34892):
        with Image.open(BytesIO(strip(page))) as image:
            return np.asarray(image)
    if page.tags.valueof(258) == (8, 0, 8):
        # LG #1043 stores a single packed RGB8 strip despite the zero green width.
        return np.frombuffer(strip(page), dtype="u1").reshape(page.imagelength, page.imagewidth, 3)
    return page.asarray(maxworkers=1)


def compare(label, actual, expected, limit=0, *, lut=None):
    if actual.shape != expected.shape:
        raise ValueError(f"{label}: expected {expected.shape}, got {actual.shape}")
    peak = changed = 0
    for row in range(0, len(actual), 64):
        rows = slice(row, row + 64)
        block = expected[rows] if lut is None else lut[expected[rows]]
        delta = np.abs(np.subtract(actual[rows], block, dtype=np.int32))
        peak = max(peak, int(delta.max()))
        changed += np.count_nonzero(delta)
    print(f"  {label}: {actual.size:,} values, changed={changed}, max_abs={peak}", flush=True)
    if peak > limit:
        raise ValueError(f"{label}: error {peak} exceeds {limit}")


def check_sky(cli, source, work, page, mask):
    path = work / "sky.ppm"
    subprocess.run([cli, "extract", source, "1", path, "--align", "--bits", "16"], check=True)
    # #4264 covers the whole LinearRaw frame. Undo orientation 6 on the CLI output.
    h, w = page.parent.pages[0].pages[0].shape[:2]
    actual = np.rot90(read_ppm16(path, h, w))
    expected = np.empty((h, w, 1), dtype="u2")
    for start in range(0, h, 64):
        stop = min(start + 64, h)
        expected[start:stop] = resample(mask, (h, w), start, stop) * 257 + .5
    compare("aligned sky RGB16", actual, np.broadcast_to(expected, actual.shape), 1)
    dest = work / "cutout.png"
    subprocess.run([cli, "develop", source, dest, "--mask", "1", "--bits", "16"], check=True)
    rgba = imagecodecs.png_decode(dest.read_bytes())
    if rgba.dtype != np.uint16 or rgba.shape != (w, h, 4):
        raise ValueError("expected the full-size RGBA16 cutout")
    compare("exported sky alpha", np.rot90(rgba[..., 3]), expected[..., 0], 1)


def check_preview(cli, source, work, page, selector, pixels):
    path = work / f"{selector}.ppm"
    subprocess.run([cli, "extract", source, selector, path], check=True)
    h, w, _ = pixels.shape
    if source.stem == "4264":
        h, w = w, h
    header = f"P6\n{w} {h}\n255\n".encode()
    with path.open("rb") as f:
        if f.read(len(header)) != header or path.stat().st_size != len(header) + w * h * 3:
            raise ValueError(f"{selector}: expected {w}x{h} RGB8 PPM")
    actual = np.memmap(path, mode="r", dtype="u1", offset=len(header), shape=(h, w, 3))
    if source.stem == "4264":
        # Pillow assembles the Display P3 ICC profile from the JPEG APP2 markers.
        with Image.open(BytesIO(strip(page))) as jpeg:
            profile = ImageCms.ImageCmsProfile(BytesIO(jpeg.info["icc_profile"]))
            rgb = ImageCms.profileToProfile(jpeg, profile, ImageCms.createProfile("sRGB"),
                                            flags=ImageCms.Flags.NOOPTIMIZE)
        compare("preview ICC RGB8", np.rot90(actual), np.asarray(rgb), 1)
    else:
        compare(f"extract {selector} RGB8", actual, pixels)


def check_enhanced(cli, source, work, page, pixels):
    path = work / "sensor.ppm"
    subprocess.run([cli, "develop", source, path, "--image", "1", "--stage", "sensor",
                    "--tone", "linear", "--bits", "16"], check=True)
    # #7023's enhanced image already spans ActiveArea. Inherit only the main crop.
    main = page.parent.pages[0].pages[0]
    x, y = numbers(main.tags, "DefaultCropOrigin").astype(int)
    w, h = numbers(main.tags, "DefaultCropSize").astype(int)
    black = numbers(page.tags, "BlackLevel")[0]
    white = (1 << page.bitspersample) - 1
    normalized = np.clip((np.arange(white + 1) - black) / (white - black), 0, 1)
    codes = (normalized * 65535 + .5).astype("u2")
    # A one-code JPEG XL difference can span two output codes after black subtraction.
    compare("enhanced sensor RGB16", read_ppm16(path, w, h), pixels[y:y+h, x:x+w], 2, lut=codes)


def verify(cli, source, work, *, allow_empty):
    with tifffile.TiffFile(source) as tif:
        pages = list(layers(tif.pages))
        check_info(json.loads(subprocess.check_output([cli, "info", source])), pages, allow_empty=allow_empty)
        for i, page in enumerate(pages):
            path = work / "layer.raw"
            subprocess.run([cli, "extract", source, str(i), path], check=True)
            pixels = decode(page)
            if path.stat().st_size != 2 * pixels.size:
                raise ValueError(f"layer {i}: expected {2 * pixels.size} raw bytes")
            raw = np.memmap(path, mode="r", dtype="<u2", shape=pixels.shape)
            compare(f"{i} {ROLES[page.subfiletype]} raw", raw, pixels,
                    1 if page.compression == 52546 else 0)
            del raw
            path.unlink()
            if source.stem == "4264" and i == 1:
                check_sky(cli, source, work, page, pixels)
            elif source.stem == "7023" and i == 1:
                check_enhanced(cli, source, work, page, pixels)
            elif (source.stem, i) in (("4264", 0), ("7273", 1), ("7273", 2)):
                selector = "2" if i == 2 else "preview"
                check_preview(cli, source, work, page, selector, pixels)
            del pixels
        return len(pages)


def main():
    corpus = read_samples() + JXL_SAMPLES + STORAGE_SAMPLES + read_samples("extra_samples.tsv")
    samples = {s["id"]: s for s in corpus}
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cli", type=Path)
    parser.add_argument("--fetch-only", action="store_true", help="download and verify file hashes, then stop")
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--jxl-cache", type=Path, help="JPEG XL samples (default: --cache)")
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--all", action="store_true", help="include files without auxiliary images and expected rejections")
    selection.add_argument("--sample", action="append", choices=samples,
                           help="repeat for several files with auxiliary images (default: 4264 7273 7023)")
    args = parser.parse_args()
    if not args.fetch_only and not args.cli:
        parser.error("--cli is required for offline checks")
    keys = list(samples) if args.all else args.sample or ["4264", "7273", "7023"]
    total = rejected = 0
    for key in keys:
        print(f"#{key}", flush=True)
        sample = samples[key]
        cache = args.jxl_cache if args.jxl_cache and sample in JXL_SAMPLES else args.cache
        if args.fetch_only:
            cache.mkdir(parents=True, exist_ok=True)
        source = sample_file(sample, cache, args.fetch_only)
        if args.fetch_only:
            continue
        cli = args.cli.resolve()
        reason = {"1110": "invalid Orientation", "7317": "expected lossless Huffman JPEG (SOF3)"}.get(key)
        if reason:
            result = subprocess.run([cli, "info", source], capture_output=True, text=True)
            if result.returncode != 1 or reason not in result.stderr:
                raise ValueError(f"expected rejection for {reason}, got {result.returncode} {result.stderr}")
            rejected += 1
            print(f"expected rejection: {reason}")
            continue
        with tempfile.TemporaryDirectory() as folder:
            total += verify(cli, source, Path(folder), allow_empty=args.all)
    if not args.fetch_only:
        print(f"{len(keys)} files, {rejected} expected rejections, {total} auxiliary images checked")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
