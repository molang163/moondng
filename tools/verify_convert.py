#!/usr/bin/env python3
"""Offline DNG round trips. Requires NumPy, tifffile and Adobe dng_validate.
Unless --libraw points at a prebuilt dump helper, build it with pkg-config and C++.

python tools/verify_convert.py --cli ./moondng --sdk ./dng_validate *.dng > run.jsonl
python tools/verify_convert.py --summary run.jsonl
python tools/verify_convert.py --cli ./moondng --compare converted.dng original.dng

Each decoder is compared with itself. Missing source references are reported
as gaps, separate from failed output checks. Two corrupt CC0 inputs must be
rejected, as in regress.py. RAW / SDK compares the main SOF3 byte counts only.
"""
import argparse
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
import json
import mmap
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
from time import perf_counter

import numpy as np
import tifffile


def run(*args, warnings=None):
    p = subprocess.run(args, capture_output=True, timeout=300, text=True, errors="replace")
    if warnings is not None:
        for line in p.stderr.splitlines():
            if line.startswith("***") or "warning:" in line.lower():
                warnings.add(line.strip())
    if p.returncode:
        raise ValueError(f"exit {p.returncode}: {(p.stderr or p.stdout).strip()[-500:]}")
    return p.stdout


def describe(cli, path):
    meta = json.loads(run(cli, "info", path))
    with tifffile.TiffFile(path) as tif:
        offset = int(meta.get("ifd_offset64", meta["ifd_offset"]))
        page, = [p for p in [*tif.pages, *(tif.pages[0].pages or [])] if p.offset == offset]
        payload = sum(page.databytecounts)
    return dict(bytes=path.stat().st_size, ifd_offset=offset, payload=payload, sof3=bool(meta.get("first_sof3")),
                **{k: meta[k] for k in ("make", "model", "width", "height", "samples_per_pixel",
                                       "bits", "sample_format", "compression")})


def metadata(source, output, before, after):
    # Compare the bytes of non-storage TIFF fields, even for types that
    # tifffile would otherwise render as strings or Python numbers.
    pointers = {273, 324, 330, 513, 34665, 34853, 40965, 50933, 52541}
    storage = {258, 259, 266, 277, 278, 279, 284, 317, 322, 323, 325, 339,
               347, 50974, 50975, 52547, 52553, 52554, 52555}

    def fields(page, skip):
        return {t.code: t for t in page.tags.values()
                if t.code not in skip and t.dtype not in (13, 18)}

    def values(file, tag):
        start = tag.valueoffset
        return memoryview(file)[start:start + tag.valuebytecount]

    def payloads(page, file):
        for pos, n in zip(page.dataoffsets, page.databytecounts, strict=True):
            yield memoryview(file)[pos:pos+n]

    count = aux_bytes = 0
    with (tifffile.TiffFile(source) as a, tifffile.TiffFile(output) as b,
          source.open("rb") as f, output.open("rb") as g,
          mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as x,
          mmap.mmap(g.fileno(), 0, access=mmap.ACCESS_READ) as y):
        if a.byteorder != b.byteorder:
            raise ValueError("file byte order changed")
        images = lambda t: [*t.pages, *(t.pages[0].pages or [])]
        for i, (p, q) in enumerate(zip(images(a), images(b), strict=True)):
            skip = set(pointers)
            if i == 0:
                skip.update((50706, 50707, 50972, 51111))
                for code in (34665, 34853):
                    if (code in p.tags) != (code in q.tags):
                        raise ValueError(f"lost or added IFD {code}")
                    if code in p.tags:
                        def entries(t):
                            return {k: v for k, v in t.value.items()
                                    if k not in ("InteroperabilityTag", "InteroperabilityIFD")}
                        try:
                            np.testing.assert_equal(entries(p.tags[code]), entries(q.tags[code]))
                        except AssertionError as e:
                            raise ValueError(f"changed IFD {code}: {str(e)[:200]}") from e
            if p.offset == before["ifd_offset"]:
                if q.offset != after["ifd_offset"]:
                    raise ValueError("different main image selected")
                skip.update(storage)
                if before["bits"] != after["bits"] and 50717 not in p.tags:
                    skip.add(50717)
            else:
                for u, v in zip(payloads(p, x), payloads(q, y), strict=True):
                    same, n = u == v, len(u)
                    del u, v
                    if not same:
                        raise ValueError(f"changed auxiliary payload on page {i}")
                    aux_bytes += n
            old, new = fields(p, skip), fields(q, skip)
            if old.keys() != new.keys():
                raise ValueError(f"page {i} changed tag set {old.keys() ^ new.keys()}")
            for code, t in old.items():
                r = new[code]
                if t.dtype != r.dtype or t.count != r.count or values(x, t) != values(y, r):
                    raise ValueError(f"page {i} changed tag {code}")
                count += 1
    return {"fields": count, "auxiliary_bytes": aux_bytes}


def shape(info):
    return info["height"], info["width"], info["samples_per_pixel"]


def raster(args, tool, source, info, dest, warnings):
    if tool == "adobe":
        tiff = dest.with_suffix(".tif")
        run(args.sdk, "-ignoreEnhanced", "-1", tiff, source, warnings=warnings)
        pixels = tifffile.memmap(tiff, mode="r")
        if pixels.shape[:2] != shape(info)[:2] or pixels.size != np.prod(shape(info)):
            raise ValueError(f"stage 1 dimensions {pixels.shape} vs {shape(info)}")
        if info["sample_format"] == 3:
            if pixels.dtype != np.float32:
                raise ValueError(f"stage 1 loses float precision: {pixels.dtype}")
        elif pixels.dtype.kind != "u" or pixels.itemsize * 8 < info["bits"]:
            raise ValueError(f"stage 1 cannot represent {info['bits']} bits: {pixels.dtype}")
        return pixels.reshape(shape(info))
    if tool == "libraw":
        header = run(args.libraw, source, dest, warnings=warnings)
        w, h, channels, size = map(int, header.split()[-4:])
        if info["sample_format"] == 1 and info["bits"] > 16:
            raise ValueError("LibRaw does not export 32-bit integer samples")
        if info["sample_format"] == 3 and size != 4:
            raise ValueError("LibRaw did not return floating-point samples")
        a = np.memmap(dest, mode="r", dtype={2: "=u2", 4: "=f4"}[size]).reshape(h, w, channels)
        # color4_image can contain a fourth padding word for LinearRaw RGB.
        return a[:, :, :3] if channels == 4 and info["samples_per_pixel"] == 3 else a
    if tool == "develop":
        ppm = dest.with_suffix(".ppm")
        run(args.cli, "develop", source, ppm, warnings=warnings)
        return np.memmap(ppm, mode="r", dtype="u1")
    run(args.cli, "raw", source, dest, warnings=warnings)
    dtype = "<f4" if info["sample_format"] == 3 else "<u4" if info["bits"] > 16 else "<u2"
    return np.memmap(dest, mode="r", dtype=dtype).reshape(shape(info))


def compare(a, b):
    if a.shape != b.shape or a.dtype.kind != b.dtype.kind:
        raise ValueError(f"{a.shape} {a.dtype} vs {b.shape} {b.dtype}")
    # Include NaN payloads and signed zero in the FP32 check.
    if a.dtype.kind == "f":
        a, b = a.view("u4"), b.view("u4")
    step = 128 if a.ndim > 1 else 1024 * 1024
    return {"count": int(a.size), "different": sum(
        int(np.count_nonzero(a[i:i+step] != b[i:i+step]))
        for i in range(0, len(a), step))}


def verify(args, source, folder, row):
    errors = row["errors"]

    def attempt(key, fn, *a, **kwargs):
        try:
            return fn(*a, **kwargs)
        except (OSError, ValueError, KeyError, BufferError, subprocess.TimeoutExpired) as exc:
            errors[key] = str(exc)

    row["source"] = attempt("source_info", describe, args.cli, source)
    out = args.compare or folder / "out.dng"
    if not args.compare:
        start = perf_counter()
        attempt("convert", run, args.cli, "convert", source, out)
        row["convert_s"] = round(perf_counter() - start, 4)
        if "convert" in errors:
            if out.exists():
                errors["partial_output"] = "failed convert left a file"
            attempt("source_raw", run, args.cli, "raw", source, folder / "source.raw")
            # Only these two CC0 files are unreadable by the current CLI.
            # Paired-row Blackmagic files must convert even when Adobe rejects them.
            if (source.stem in {"3839", "3978"}
                    and errors.keys() == {"source_info", "source_raw", "convert"}
                    and all(v.startswith("exit 1:") and "invalid TIFF byte order" in v
                            for v in errors.values())):
                row["rejected"] = errors["convert"]
                errors.clear()
            return
    row["output"] = attempt("output_info", describe, args.cli, out)
    if not row["source"] or not row["output"]:
        return

    before, after = row["source"], row["output"]
    row["metadata"] = attempt("metadata", metadata, source, out, before, after)
    warnings = {"source": set(), "output": set()}
    sides = [("source", source, before), ("output", out, after)]
    for side, path, info in sides:
        key = side + "_check"
        check = attempt(key, subprocess.run, [args.cli, "check", path],
                        capture_output=True, text=True, timeout=300, errors="replace")
        if check is None:
            continue
        if check.returncode:
            errors[key] = f"exit {check.returncode}: {check.stderr.strip()[-500:]}"
        if check.stdout:
            report = json.loads(check.stdout)
            info["digest"] = report["image_digest"]
            info["issues"] = report["issues"]
            if side == "source" and check.returncode == 1:
                row["gaps"][key] = errors.pop(key)
        elif not check.returncode:
            errors[key] = "empty report"
    verified = attempt("verify", run, args.cli, "verify", out)
    if verified is not None and not any(
            v["tag"] == 51111 and v["matches"] for v in json.loads(verified)):
        errors["verify"] = "missing NewRawImageDigest"

    for tool in ("raw", "develop", "libraw", "adobe"):
        with tempfile.TemporaryDirectory(dir=folder) as work:
            a, b = [attempt(side + "_" + tool, raster, args, tool, path, info,
                            Path(work) / (side + ".raw"), warnings[side])
                    for side, path, info in sides]
            if a is not None and b is not None:
                row[tool] = attempt(tool, compare, a, b)
                if row[tool] and row[tool]["different"]:
                    errors[tool] = "different bytes" if tool == "develop" else "different samples"
            del a, b
    # dng_validate can report a bad digest and still exit successfully.
    for side, messages in warnings.items():
        if any(m.startswith("*** Error:") for m in messages):
            errors.setdefault(side + "_adobe", "SDK reported errors")
    row["warnings"] = sorted(warnings["source"])
    row["added"] = sorted(warnings["output"] - warnings["source"])
    row["removed"] = sorted(warnings["source"] - warnings["output"])
    if row["added"]:
        errors["warnings"] = "new warnings"

    # A failed source reference cannot establish equality. Keep testing the
    # output and never silently turn a missing comparison into zero differences.
    for key in ("source_adobe", "source_libraw"):
        if key in errors:
            row["gaps"][key] = errors.pop(key)
    sdk = folder / "reference.dng"
    if attempt("sdk_write", run, args.sdk, "-ignoreEnhanced", "-dng", sdk, source) is not None:
        ref = row["sdk"] = attempt("sdk_info", describe, args.cli, sdk)
        if (ref and ref["sof3"] and after["sof3"] and shape(after) == shape(ref)
                and row.get("raw") and not row["raw"]["different"]):
            row["jpeg_ratio"] = round(after["payload"] / ref["payload"], 6)
    elif "source_adobe" in row["gaps"]:
        row["gaps"]["sdk_write"] = errors.pop("sdk_write")


def photo(args, source, base):
    row = {"id": source.stem, "errors": {}, "gaps": {}}
    with tempfile.TemporaryDirectory(dir=base) as work:
        try:
            verify(args, source, Path(work), row)
        except (OSError, ValueError, KeyError) as exc:
            row["errors"]["report"] = str(exc)
    return row


def summary(path):
    groups = defaultdict(list)
    with path.open() as f:
        for line in f:
            row = json.loads(line)
            info = row["source"] or {}
            groups[info.get("model") or info.get("make") or "?"].append(row)
    if not groups:
        raise ValueError("empty report")
    print("| Camera | Verified | Gaps | Rejected | Failed | Original B | Converted B |"
          " Mean convert s | JPEG pairs | RAW / SDK |")
    print("|---|" + "---:|" * 9)
    all_rows = [row for group in groups.values() for row in group]
    for camera, rows in [*sorted(groups.items()), ("Total", all_rows)]:
        pairs = [r for r in rows if r.get("output") and r.get("source")]
        jpeg = [r for r in pairs if "jpeg_ratio" in r]
        times = [r["convert_s"] for r in pairs if "convert_s" in r]
        size = sum(r["source"]["bytes"] for r in pairs)
        out = sum(r["output"]["bytes"] for r in pairs)
        avg = f"{sum(times)/len(times):.3f}" if times else "—"
        ratio = (sum(r["output"]["payload"] for r in jpeg) /
                 sum(r["sdk"]["payload"] for r in jpeg)) if jpeg else None
        failed = sum(bool(r["errors"]) for r in rows)
        rejected = sum("rejected" in r for r in rows)
        gaps = sum(bool(r["gaps"]) and not r["errors"] for r in rows)
        verified = len(rows) - failed - rejected - gaps
        print(f"| {camera} | {verified} | {gaps} | {rejected} | {failed} |"
              f" {size} | {out} | {avg} | {len(jpeg)} |",
              f"{ratio:.2%} |" if ratio else "— |")
    return int(any(row["errors"] for row in all_rows) or (ratio is not None and abs(ratio - 1) > 0.02))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--cli", default="_build/native/release/build/cmd/moondng/moondng.exe")
    p.add_argument("--sdk", default=os.getenv("DNG_VALIDATE", "dng_validate"))
    p.add_argument("--libraw", help="prebuilt libraw_dump or lrall")
    p.add_argument("--jobs", type=int, default=1)
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--compare", type=Path, help="check an existing output instead of calling convert")
    mode.add_argument("--summary", type=Path, help="print a camera table from JSONL")
    p.add_argument("sources", nargs="*", type=Path)
    args = p.parse_args()
    if args.summary:
        return summary(args.summary)
    if args.jobs < 1 or not args.sources or args.compare and len(args.sources) != 1:
        p.error("supply inputs, a positive job count, and only one input with --compare")
    with tempfile.TemporaryDirectory() as temp:
        base = Path(temp)
        if not args.libraw:
            args.libraw = base / "libraw_dump"
            flags = subprocess.check_output(["pkg-config", "--cflags", "--libs", "libraw"], text=True)
            subprocess.run(["c++", "-std=c++11", "-O2", Path(__file__).with_name("libraw_dump.cpp"),
                            "-o", args.libraw, *shlex.split(flags)], check=True)
        failed = False
        with ThreadPoolExecutor(args.jobs) as pool:
            for row in pool.map(lambda f: photo(args, f, base), args.sources):
                print(json.dumps(row, ensure_ascii=False), flush=True)
                failed |= bool(row["errors"])
        return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
