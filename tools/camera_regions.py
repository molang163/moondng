#!/usr/bin/env python3
"""Measure local changes against the embedded camera preview (Pillow and Little CMS 2).

With no files, summarize camera_regions.tsv. Otherwise pass the default render,
camera preview and adjusted render in that order. Use --check ID to compare
the scored RGB bytes and numbers with the published row. SHA-256 covers each
192-long-edge RGB8 image in row-major order without a header. See docs/camera-look.md.
"""
import argparse
from contextlib import ExitStack
import csv
import ctypes as ct
from ctypes.util import find_library
from hashlib import sha256
from pathlib import Path
from statistics import fmean, median


def errors(images):
    """Return two maps of per-pixel ΔE00, in the same D50 Lab as the frame mean."""
    library = find_library("lcms2")
    if not library:
        raise OSError("liblcms2 not found")
    cms = ct.CDLL(library)
    ptr, uint, real = ct.c_void_p, ct.c_uint32, ct.c_double

    def api(name, result, *args):
        fn = getattr(cms, name)
        fn.restype, fn.argtypes = result, args
        return fn

    with ExitStack() as stack:
        close = api("cmsCloseProfile", ct.c_int, ptr)

        def profile(handle):
            if not handle:
                raise ValueError("Little CMS could not create a color profile")
            stack.callback(close, handle)
            return handle

        rgb = profile(api("cmsCreate_sRGBProfile", ptr)())
        lab = profile(api("cmsCreateLab4Profile", ptr, ptr)(None))
        fmt = api("cmsFormatterForColorspaceOfProfile", uint, ptr, uint, ct.c_int)
        create = api("cmsCreateTransform", ptr, ptr, uint, ptr, uint, uint, uint)
        # Relative colorimetric, no optimization, RGB8 to double-precision Lab.
        transform = create(rgb, fmt(rgb, 1, 0), lab, fmt(lab, 0, 1), 1, 0x100)
        if not transform:
            raise ValueError("Little CMS could not create the sRGB to Lab transform")
        stack.callback(api("cmsDeleteTransform", None, ptr), transform)
        convert = api("cmsDoTransform", None, ptr, ptr, ptr, uint)
        delta = api("cmsCIE2000DeltaE", real, ptr, ptr, real, real, real)
        count = len(images[0]) // 3
        before, camera, after = [((real * 3) * count)() for _ in images]
        for pixels, target in zip(images, (before, camera, after)):
            convert(transform, pixels, target, count)
        return [[delta(a, b, 1, 1, 1) for a, b in zip(render, camera)]
                for render in (before, after)]


def blocks(values, width, height):
    # Half-open edges partition the whole frame, including nonmultiples of ten.
    for row in range(10):
        for col in range(10):
            yield fmean(values[y * width + x]
                        for y in range(row * height // 10, (row + 1) * height // 10)
                        for x in range(col * width // 10, (col + 1) * width // 10))


def summarize(pairs):
    # Rank errors independently. Also follow the same ten locations with
    # the largest signed increases, so a new local error cannot hide in a swap.
    before, after = zip(*pairs)
    a, b = (fmean(sorted(values)[-10:]) for values in (before, after))
    rises = sorted(pairs, key=lambda p: p[1] - p[0], reverse=True)[:10]
    c, d = map(fmean, zip(*rises))
    return dict(worst10_before=a, worst10_after=b, worst10_change=b - a,
                worse_pct=sum(y > x for x, y in pairs),
                rise10_before=c, rise10_after=d, rise10_change=d - c)


def measure(paths):
    from PIL import Image

    with ExitStack() as stack:
        images = [stack.enter_context(Image.open(p)) for p in paths]
        base, camera, fit = images
        if base.size != fit.size or any(im.mode != "RGB" for im in images):
            raise ValueError("expected RGB images and two equally sized renders")
        camera.thumbnail((720, 720), Image.Resampling.LANCZOS)
        scale = 192 / max(base.size)
        size = tuple(round(n * scale) for n in base.size)
        if min(size) < 10:
            raise ValueError("the short edge must fit ten blocks after resizing")
        rgb = [im.resize(size, Image.Resampling.LANCZOS).tobytes() for im in images]
    before, after = errors(rgb)
    pairs = list(zip(blocks(before, *size), blocks(after, *size)))
    row = dict(frame_before=fmean(before), frame_after=fmean(after), **summarize(pairs))
    for name, data in zip(("base", "camera", "fit"), rgb):
        row[name + "_sha256"] = sha256(data).hexdigest()
    return row, pairs


def report(rows):
    print(f"{len(rows)} photos")
    for key in ("worst10", "rise10"):
        changes = [float(row[key + "_change"]) for row in rows]
        worse = [d for d in changes if d > 0]
        print(f"{key}: median change {median(changes):+.3f}, {len(worse)} worse"
              + (f" (median +{median(worse):.3f}, max +{max(worse):.3f})" if worse else "")
              + f", {sum(d >= 1 for d in changes)} up by at least 1")
    shares = [int(row["worse_pct"]) for row in rows]
    print(f"{sum(p > 0 for p in shares)} with any increase, {sum(shares)}/{100 * len(rows)} "
          f"blocks worse, median {median(shares):g}% per photo")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", metavar="ID")
    parser.add_argument("images", nargs="*", type=Path, metavar="IMAGE")
    args = parser.parse_args()
    if len(args.images) != 3 and (args.images or args.check):
        parser.error("pass BASE CAMERA FIT, in that order")
    if not args.images or args.check:
        with Path(__file__).with_suffix(".tsv").open(encoding="utf-8") as f:
            rows = list(csv.DictReader(f, delimiter="\t"))
    if not args.images:
        report(rows)
        return
    row, _ = measure(args.images)
    if args.check:
        expected = next((r for r in rows if r["id"] == args.check), None)
        if not expected:
            parser.error(f"unknown sample {args.check}")
        for key, value in row.items():
            if key.endswith("_sha256") and value != expected[key]:
                parser.error(f"{args.check}: {key} mismatch")
        for key, value in row.items():
            if not key.endswith("_sha256") and abs(float(expected[key]) - value) > 1e-5:
                parser.error(f"{args.check}: {key} differs from the published measurement")
    print("\t".join(row))
    print("\t".join(f"{x:.6f}" if isinstance(x, float) else str(x) for x in row.values()))


if __name__ == "__main__":
    main()
