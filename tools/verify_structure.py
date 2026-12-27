#!/usr/bin/env python3
"""Compare DNG directory edits with Adobe dng_validate -1 and LibRaw.

Download once: python3 tools/verify_structure.py --cache DIR --fetch-only
Run offline: python3 tools/verify_structure.py --cache DIR --cli PATH --adobe PATH
Requires numpy, tifffile, dng_validate, pkg-config, a C++ compiler and LibRaw headers.
All edits and outputs are private copies in a temporary directory.
A recovered image must match the unmodified samples even if Adobe rejects it.
Reader versions above 1.7.1.0 must be rejected. LibRaw results are advisory.
"""
import argparse
from collections import Counter, defaultdict
from io import BytesIO
from itertools import chain
import json
from pathlib import Path
from struct import pack, pack_into, unpack_from
import subprocess
import tempfile

import numpy as np
import tifffile

from structure_fixtures import auxiliary_cases, enhanced_cases, field_cases, layout_cases, version_cases
from verify_raw import build_reference, read_samples, sample_file


# Six lossless CC0 files. Include IFD0 and SubIFD sensors, strips, tiles,
# linearization, packed 10-bit samples and a three-channel LinearRaw.
PHOTOS = ("2671", "2649", "7280", "7279", "6584", "1327")


def photos(caches, fetch):
    samples = {s["id"]: s for f in ("samples.tsv", "regression_samples.tsv")
               for s in read_samples(f)}
    for key in PHOTOS:
        folder = next((d for d in caches if (d / (key + ".dng")).exists()), caches[0])
        yield sample_file(samples[key], folder, fetch)


def remove(data, page, tag, fmt):
    """Close the entry gap, moving the NextIFD link but no pointed-to bytes."""
    n = len(page.tags)
    end = page.offset + fmt.tagnosize + n * fmt.tagsize + fmt.offsetsize
    out = bytearray(data)
    pack_into(fmt.tagnoformat, out, page.offset, n - 1)
    out[tag.offset:end] = data[tag.offset + fmt.tagsize:end] + bytes(fmt.tagsize)
    return out


def retype(data, tag, order):
    code, count = tag.code, tag.count
    if code in (50714, 50719, 50720):
        kinds = (3, 4, 5)
    elif code == 50728:
        kinds = (3, 5)
    elif code in (256, 257, 273, 278, 279, 322, 323, 325, 50717, 50829):
        kinds = (3, 4)
    else:
        return
    if tag.dtype == 5:
        pairs = unpack_from(f"{order}{2*count}I", data, tag.valueoffset)
        if any(not b for b in pairs[1::2]):
            return
        values = [a/b for a, b in zip(pairs[::2], pairs[1::2])]
        if code == 50728:
            # White balance depends on ratios. Quantize to a SHORT triplet.
            values = [round(65535*x/max(values)) for x in values]
        if any(int(x) != x for x in values):
            return
        values = list(map(int, values))
    else:
        values = unpack_from(order + str(count) + {3: "H", 4: "I"}[tag.dtype], data, tag.valueoffset)
    for kind in kinds:
        if kind == tag.dtype or (kind == 3 and max(values) > 65535):
            continue
        if kind == 5:
            payload = b"".join(pack(order + "II", x, 1) for x in values)
        else:
            payload = pack(order + str(count) + {3: "H", 4: "I"}[kind], *values)
        out = bytearray(data)
        pack_into(order + "H", out, tag.offset + 2, kind)
        if len(payload) > 4:
            out.extend(bytes(len(out) % 2))
            pack_into(order + "I", out, tag.offset + 8, len(out))
            out.extend(payload)
        else:
            out[tag.offset+8:tag.offset+12] = payload.ljust(4, b"\0")
        yield kind, out


def camera_cases(path):
    data = path.read_bytes()
    key = path.stem
    yield "original", key, data
    with tifffile.TiffFile(BytesIO(data)) as tif:
        assert not tif.is_bigtiff
        root = tif.pages[0]
        for page in [root, *(p for p in (root.pages or ()) if not p.subfiletype)]:
            for tag in page.tags.values():
                name = f"{key}/{'root' if page is root else 'raw'}-{tag.code}"
                yield "delete", name, remove(data, page, tag, tif.tiff)
                for kind, out in retype(data, tag, tif.byteorder):
                    yield "type", f"{name}-to-{kind}", out
        for tag in (50706, 50707):
            if tag not in root.tags:
                continue
            field = root.tags[tag]
            for v in [(1, 0, 0, 0), (1, 1, 0, 0), (1, 7, 1, 0), (1, 8, 0, 0), (2, 0, 0, 0)]:
                if bytes(v) == field.value:
                    continue
                out = bytearray(data)
                pack_into("4B", out, field.valueoffset, *v)
                yield "version", f"{key}/{tag}-{'.'.join(map(str, v))}", out


def sensor(args, work, src):
    """An independent oracle even when Adobe rejects the tag ordering."""
    with tifffile.TiffFile(src) as tif:
        root = tif.pages[0]
        page = root.pages[0] if root.subifds else root
        w, h = page.imagewidth, page.imagelength
        top, left, bottom, right = page.tags.valueof(50829, (0, 0, h, w))
        x, y = page.tags.valueof(50719, (0, 0))
        cw, ch = page.tags.valueof(50720, (right - left, bottom - top))
    yy, xx = np.indices((h, w))
    color = np.array([[0, 1], [1, 2]])[(yy - top) % 2, (xx - left) % 2]
    codes = 257 + 11 * np.arange(w*h).reshape(h, w) + 24000 * color
    if top or left or x or y:
        ppm = work / "phase.ppm"
        ppm.unlink(missing_ok=True)
        subprocess.run([args.cli, "develop", src, ppm, "--stage", "demosaic",
                        "--tone", "linear", "--bits", "16"], check=True, timeout=30)
        magic, dims, depth, data = ppm.read_bytes().split(b"\n", 3)
        if (magic, dims, depth) != (b"P6", f"{cw} {ch}".encode(), b"65535"):
            raise ValueError("unexpected demosaic output dimensions")
        rgb = np.frombuffer(data, ">u2").reshape(ch, cw, 3)
        roi = np.s_[top+y:top+y+ch, left+x:left+x+cw]
        # The measured channel must survive interpolation at the correct phase.
        yy, xx = np.indices((ch, cw))
        np.testing.assert_array_equal(rgb[yy, xx, color[roi]], codes[roi])
        if x and y:
            ideal = (codes - 24000*color)[roi][..., None] + np.array([0, 24000, 48000])
            np.testing.assert_array_equal(rgb, ideal)
    return codes.astype("<u2").tobytes()


def check_enhanced(args, work):
    # The SDK reads either stage 1 (-ignoreEnhanced) or the enhanced stage 3.
    # Compare both, then locate the inherited window independently on a ramp.
    src = work / "layer.dng"
    count = 0
    for data, raw, rgb, origin, size in enhanced_cases():
        src.write_bytes(data)
        for options, command, expected in [
            (["-ignoreEnhanced", "-1"], ["raw", src], raw),
            (["-3"], ["extract", src, "0"], rgb),
        ]:
            tif, out = work / "stage.tif", work / "layer.raw"
            tif.unlink(missing_ok=True)
            out.unlink(missing_ok=True)
            subprocess.run([args.adobe, *options, tif, src], check=True, capture_output=True, timeout=30)
            subprocess.run([args.cli, *command, out], check=True, timeout=30)
            np.testing.assert_array_equal(tifffile.imread(tif), expected)
            np.testing.assert_array_equal(np.fromfile(out, "<u2"), expected.ravel())
        ppm = work / "window.ppm"
        ppm.unlink(missing_ok=True)
        subprocess.run([args.cli, "develop", src, ppm, "--image", "0", "--stage", "sensor",
                        "--tone", "linear", "--bits", "16"], check=True, timeout=30)
        magic, dims, depth, pixels = ppm.read_bytes().split(b"\n", 3)
        if (magic, dims, depth) != (b"P6", f"{size} {size}".encode(), b"65535"):
            raise ValueError("unexpected enhanced output dimensions")
        actual = np.frombuffer(pixels, ">u2").reshape(size, size, 3)
        start = max(0, min(origin, len(rgb) - size))
        if len(rgb) >= size:
            np.testing.assert_array_equal(actual, rgb[start:start+size, start:start+size])
        else:
            # For enlargement only the replicated corner samples are exact.
            np.testing.assert_array_equal(actual[::size-1, ::size-1], rgb[::len(rgb)-1, ::len(rgb)-1])
        count += 1
    print(f"enhanced {count} main and enhanced rasters matched", flush=True)


def unsupported_minimum(src):
    with tifffile.TiffFile(src) as tif:
        tags = tif.pages[0].tags
        minimum = tags.valueof(50707)
        if not minimum or minimum == bytes(4):
            minimum = tags[50706].value[:2] + bytes(2)
        return minimum > bytes((1, 7, 1, 0))


def compare(args, work, libraw, cases):
    counts = defaultdict(Counter)
    baseline = {}
    src, tif, raw = (work / s for s in ("edit.dng", "stage1.tif", "out.raw"))
    for group, name, data in cases:
        src.write_bytes(data)
        tif.unlink(missing_ok=True)
        raw.unlink(missing_ok=True)
        sdk = subprocess.run([args.adobe, "-1", tif, src], capture_output=True, timeout=30)
        cli = subprocess.run([args.cli, "raw", src, raw], capture_output=True, timeout=30)
        if ((sdk.returncode and not 100 <= sdk.returncode < 200)
                or cli.returncode not in (0, 1) or raw.exists() != (cli.returncode == 0)):
            raise RuntimeError((group, name, sdk.returncode, cli.returncode, sdk.stderr, cli.stderr))
        expected = tifffile.imread(tif, maxworkers=1).astype("<u2").tobytes() if tif.exists() else None
        actual = raw.read_bytes() if raw.exists() else None
        if sdk.returncode == 0 and expected is None:
            raise ValueError(f"{name}: Adobe wrote no stage 1")
        key = name.split("/")[0]
        if group == "original":
            if expected is None or actual != expected or sdk.returncode:
                raise ValueError(f"{name}: original failed ({sdk.stderr}, {cli.stderr})")
            if key == "aux":
                subprocess.run([args.cli, "check", src], check=True, capture_output=True, timeout=30)
            baseline[key] = expected
        layout = group in ("container", "layout") or name.endswith("-inline-strips")
        original = sensor(args, work, src) if layout else baseline[key]
        high = group == "version" and unsupported_minimum(src)
        stat = counts[group]
        if actual is not None and key in PHOTOS:
            lr = subprocess.run([libraw, src, raw, "--stored"], capture_output=True, timeout=30)
            if lr.returncode not in (0, 1):
                raise RuntimeError((name, lr.returncode, lr.stderr))
            if lr.returncode == 0:
                stat["lr_ok"] += 1
            elif b"First mismatch" in lr.stderr or b"Expected " in lr.stderr:
                stat["lr_different"] += 1
                print(name, lr.stderr[-150:], flush=True)
            else:
                stat["lr_unavailable"] += 1
        recoverable = group == "auxiliary" and not name.endswith(("-ifd", "-name-pointer"))
        if group == "auxiliary" and actual is not None:
            check = subprocess.run([args.cli, "check", src], capture_output=True, timeout=30)
            if check.returncode != 1 or not json.loads(check.stdout)["issues"]:
                stat["silent"] += 1
                print(name, "no auxiliary warning", flush=True)
        stat["total"] += 1
        if actual is not None and (actual != original or expected is not None and actual != expected):
            result = "wrong"
        elif high and (actual is not None or b"DNGBackwardVersion" not in cli.stderr):
            result = "version_error"
        elif actual is None and sdk.returncode == 0:
            # DNG p. 24 requires us to honor an explicit reader floor, even
            # when the SDK clamps it to a lower, contradictory file version.
            result = "ceiling" if high else "miss"
        elif actual is None and (layout or recoverable):
            result = "miss"
        elif actual is not None and sdk.returncode:
            result = "extra"
        else:
            result = "both_reject" if actual is None else "both_read"
        stat[result] += 1
        if result not in ("both_reject", "both_read"):
            print(group, name, result, sdk.returncode, (cli.stderr or sdk.stderr)[-150:], flush=True)
    for group, stat in counts.items():
        print(group, dict(stat), flush=True)
    return any(c["wrong"] or c["miss"] or c["silent"] or c["version_error"] for c in counts.values())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, action="append", required=True)
    parser.add_argument("--fetch-only", action="store_true")
    parser.add_argument("--cli")
    parser.add_argument("--adobe")
    args = parser.parse_args()
    if args.fetch_only:
        args.cache[0].mkdir(parents=True, exist_ok=True)
        list(photos(args.cache, True))
        return
    if not args.cli or not args.adobe:
        parser.error("--cli and --adobe are required for comparison")
    with tempfile.TemporaryDirectory() as d:
        work = Path(d)
        cameras = (case for p in photos(args.cache, False) for case in camera_cases(p))
        cases = chain(layout_cases(), field_cases(), auxiliary_cases(), version_cases(), cameras)
        failed = compare(args, work, build_reference(work), cases)
        check_enhanced(args, work)
        raise SystemExit(int(failed))


if __name__ == "__main__":
    main()
