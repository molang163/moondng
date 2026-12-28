#!/usr/bin/env python3
"""Run 快速 (11 photos) or 全量 (257 photos, Adobe, storage and damage tests).

Run from the repository root. Only --fetch-only downloads photos.
See tools/README.md for dependencies and how to save the previous release.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
from contextlib import ExitStack
import filecmp
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from threading import Semaphore
import time
import zipfile

from regress_baseline import (REJECT, adobe, build_release, digest, open_snapshot,
                              rebuild, reject, run)
from regress_damage import damage
from verify_raw import (BLACKMAGIC_DCT, build_reference, check_cfa_dct, read_samples,
                        sample_file)
from verify_storage import build_libraw

CLI = Path("_build/native/release/build/cmd/moondng/moondng.exe").resolve()
CACHE = Path.home() / ".cache" / "moondng"
SNAPSHOT = CACHE / "0.5.0.zip"
QUICK = "2649 7280 1033 884 7783 7317 3839 3215 2644 3229 3973".split()
NV21_PREVIEW = {"2738": 4, "3552": 12, "3563": 12}


def raw_reference(source, info, raw, libraw, floats):
    if source.stem in BLACKMAGIC_DCT:
        check_cfa_dct(CLI, libraw, source, info, raw)
    elif info["compression"] in (34892, 52546):
        # These checks also verify the JPEG polynomial mapping or every JPEG XL tile.
        tool = "verify_jxl.py" if info["compression"] == 52546 else "verify_raw.py"
        run(sys.executable, Path(__file__).with_name(tool), "--sample", source.stem,
            "--cache", source.parent, "--cli", CLI)
    elif info["sample_format"] == 3:
        import numpy as np

        other = raw.with_suffix(".float")
        with other.open("wb") as f:
            run(floats, source, stdout=f)
        if not np.array_equal(np.fromfile(raw, "<u4"), np.fromfile(other, "=u4")):
            raise ValueError("LibRaw FP32 bit patterns differ")
    elif info["linearization_entries"]:
        run(libraw, source, raw, "--stored")
        linear = raw.with_suffix(".linear")
        run(CLI, "raw", source, linear, "--linearized")
        run(libraw, source, linear)
    else:
        run(libraw, source, raw)


def check_info(key, old, new):
    if key in NV21_PREVIEW:
        # Only these single-strip Samsung thumbnails use the 504x378 NV21 layout.
        # Keep the original formatting and every unrelated byte in the comparison.
        meta = json.loads(old)
        preview, = meta["auxiliary"]
        issue, = meta["compatibility"]["issues"]
        bits = NV21_PREVIEW[key]
        before = "block 0 outside file or empty"
        after = "nonstandard YCbCr strip, reading 285768 bytes as NV21"
        if (preview["width"], preview["height"], preview["photometric"], preview["compression"]) != (504, 378, 6, 1):
            raise ValueError("unexpected NV21 preview layout")
        if preview["bits"] == bits and issue == {"field": "image 0", "message": before}:
            head, sep, tail = old.partition(b'"auxiliary": [')
            old = head + sep + tail.replace(f'"bits": {bits},'.encode(), b'"bits": 8,', 1)
            old = old.replace(before.encode(), after.encode(), 1)
            preview["bits"], issue["message"] = 8, after
        if preview["bits"] != 8 or issue != {"field": "image 0", "message": after} or json.loads(old) != meta:
            raise ValueError("unexpected NV21 preview depth or diagnostic")
    if old != new:
        prev, info = json.loads(old), json.loads(new)
        keys = [k for k in sorted(prev.keys() | info.keys())
                if k not in prev or k not in info or prev[k] != info[k]]
        raise ValueError("info differs: " + (", ".join(keys) or "serialization"))


def photo(source, baseline, sdk, libraw, floats, large_images, snapshot, row):
    with tempfile.TemporaryDirectory() as tmp, ExitStack() as limits:
        folder = Path(tmp)
        if source.stem in REJECT:
            reason = REJECT[source.stem]
            if snapshot and row["reject"] != reason:
                raise ValueError("expected rejection differs from baseline")
            if baseline:
                reject(baseline, source, folder, reason)
            reject(CLI, source, folder, reason)
            run("node", "tools/verify_backends.mjs", "--reject", source)
            return 0, None

        new = run(CLI, "info", source)
        info = json.loads(new)
        if baseline:
            check_info(source.stem, run(baseline, "info", source), new)
        if snapshot:
            check_info(source.stem, row["info"].encode(), new)
        pixels = info["width"] * info["height"]
        if pixels >= 40_000_000:
            limits.enter_context(large_images)
        count = pixels * info["samples_per_pixel"]
        raw, ppm = folder / "now.raw", folder / "now.ppm"
        for op, now in [("raw", raw), ("develop", ppm)]:
            run(CLI, op, source, now)
            if baseline:
                before = folder / ("before" + now.suffix)
                run(baseline, op, source, before)
                if not filecmp.cmp(before, now, shallow=False):
                    raise ValueError(f"{op} bytes differ from previous release")
                before.unlink()
            if snapshot and digest(now) != row[op]:
                raise ValueError(f"{op} bytes differ from previous release")
            if op == "raw":
                size = 4 if info["sample_format"] == 3 or info["bits"] > 16 else 2
                if now.stat().st_size != count * size:
                    raise ValueError("wrong raw size")
                raw_reference(source, info, now, libraw, floats)
            else:
                with now.open("rb") as f:
                    magic, dims, peak = f.readline(), f.readline(), f.readline()
                    w, h = map(int, dims.split())
                    if (magic != b"P6\n" or peak != b"255\n" or min(w, h) < 1 or
                            now.stat().st_size != f.tell() + w * h * 3):
                        raise ValueError("invalid RGB8 PPM")
        if sdk or source.stem in ("2649", "7280", "7317"):
            # One process checks all four targets in sequence. Large images
            # can exceed five minutes when eight files share the machine.
            run("node", "--max-old-space-size=6144", "tools/verify_backends.mjs",
                "--native-reference", raw, ppm, source, timeout=600)
        raw.unlink()
        ppm.unlink()
        # dng_validate cannot read paired-row SOF1. raw_reference checks JPEG12.
        if sdk and source.stem not in BLACKMAGIC_DCT:
            return count, adobe(CLI, source, sdk, baseline, folder, snapshot, row)
        return count, None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["快速", "全量"])
    parser.add_argument("-j", "--jobs", type=int, choices=range(1, 9), default=2,
                        help="parallel photos and build jobs (default: 2, at most 3 photos ≥40 MP)")
    parser.add_argument("--sample", action="append", help="rerun only these photos, repeatable")
    parser.add_argument("--cache", type=Path, action="append", help="sample directory, repeatable")
    parser.add_argument("--baseline", type=Path, help="reference .zip or previous native CLI")
    parser.add_argument("--sdk", default=os.getenv("DNG_VALIDATE", "dng_validate"),
                        help="full run only, DNG_VALIDATE or dng_validate on PATH")
    actions = parser.add_mutually_exclusive_group()
    actions.add_argument("--fetch-only", action="store_true", help="download missing photos and verify hashes")
    actions.add_argument("--rebuild", action="store_true", help="record all 257 photos from 0.5.0 and Adobe")
    actions.add_argument("--paired", action="store_true", help="recheck saved results against live 0.5.0 and Adobe")
    args = parser.parse_args()
    full = args.mode == "全量"
    if args.rebuild and (not full or args.sample):
        parser.error("--rebuild requires 全量 without --sample")
    if args.paired and not full:
        parser.error("--paired requires 全量")
    caches = args.cache or [CACHE, CACHE.parent / "moondng-all" / "dng"]
    manifests = ("samples.tsv", "extra_samples.tsv", "compat_samples.tsv", "regression_samples.tsv")
    photos = {s["id"]: s for name in manifests for s in read_samples(name)}
    if len(photos) != 257 or len({s["sha256"] for s in photos.values()}) != 257:
        raise ValueError("expected 257 distinct photos")
    # Four of the last 14 photos exceed 40 MP. Start at that end so
    # smaller photos can fill the workers as the large ones finish.
    ids = args.sample or (reversed(photos) if full else QUICK)
    sources = {}
    if args.fetch_only:
        caches[0].mkdir(parents=True, exist_ok=True)
    for i in ids:
        if i not in photos:
            parser.error(f"unknown sample #{i}")
        cache = next((p for p in caches if (p / (i + ".dng")).is_file()), caches[0])
        sources[i] = sample_file(photos[i], cache, args.fetch_only)
    if args.fetch_only:
        print(f"{len(sources)} photos verified (SHA-256)")
        return

    default = SNAPSHOT
    if not (args.rebuild or args.paired):
        default = Path(os.getenv("MOONDNG_BASELINE", SNAPSHOT if SNAPSHOT.exists() else CACHE / "baseline"))
    path = (args.baseline or default).resolve()
    cached = path.suffix == ".zip"
    if (args.rebuild or args.paired) and not cached:
        parser.error("--rebuild and --paired use a .zip baseline")
    sdk = shutil.which(args.sdk) if full else None
    if full and not sdk:
        parser.error("supply --sdk /path/to/dng_validate or set DNG_VALIDATE")
    os.environ.update(OPENBLAS_NUM_THREADS="1", OMP_NUM_THREADS="1")
    hashes = {i: s["sha256"] for i, s in photos.items()}
    if args.rebuild:
        return rebuild(path, sources, hashes, sdk, args.jobs)
    if not path.is_file() or path == CLI:
        parser.error("run 全量 --rebuild or point --baseline to a separate previous native executable")
    complete = full and not args.sample
    paired = args.paired or (cached and complete and time.time() - path.stat().st_mtime >= 7 * 86400)
    with ExitStack() as stack:
        snapshot = stack.enter_context(zipfile.ZipFile(path)) if cached else None
        rows = open_snapshot(snapshot, hashes, sdk) if cached else {}
        baseline = None if cached else path
        if paired:
            previous = stack.enter_context(tempfile.TemporaryDirectory())
            baseline = build_release(Path(previous), args.jobs)
        summary = check(args, sources, baseline, sdk, snapshot, rows)
    if paired and complete:
        os.utime(path)
    print(summary + (", verified live 0.5.0 and SDK against snapshot" if paired else ""))


def check(args, sources, baseline, sdk, snapshot, rows):
    full = args.mode == "全量"
    run("moon", "build", "--release", "--target", "all", "-j", str(args.jobs), "cmd/moondng", "studio/inspect")
    failures = []
    samples = rejected = 0
    medians = []
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        libraw, floats = build_reference(work), build_libraw(work)
        large_images = Semaphore(3)
        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            tasks = {pool.submit(photo, src, baseline, sdk, libraw, floats, large_images,
                                 snapshot, rows.get(i)): i
                     for i, src in sources.items()}
            for task in as_completed(tasks):
                try:
                    count, median = task.result()
                    samples += count
                    rejected += count == 0
                    if median is not None:
                        medians.append((median, tasks[task]))
                except (OSError, ValueError, subprocess.SubprocessError, KeyError, zipfile.BadZipFile) as exc:
                    failures.append(f"#{tasks[task]}: {exc}")
        if full and not args.sample:
            for i in ("2649", "1031"):
                shutil.copyfile(sources[i], work / (i + ".dng"))
            try:
                run(sys.executable, "tools/verify_layouts.py", "--cache", work, "--cli", CLI)
                run(sys.executable, "tools/verify_multicolor.py", "--cli", CLI)
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                failures.append(f"layouts: {exc}")
            try:
                expected = json.loads(snapshot.read("damage.json")) if snapshot else None
                if baseline:
                    expected = damage(baseline, work, expected)
                damage(CLI, work, expected)
            except (OSError, ValueError, subprocess.SubprocessError, KeyError, zipfile.BadZipFile) as exc:
                failures.append(f"damage: {exc}")
    if failures:
        raise ValueError("\n".join(sorted(failures)))
    summary = f"PASS {args.mode}: {len(sources)} checked, {rejected} rejected as expected"
    if samples:
        summary += (f", {samples:,} samples, {len(sources) - rejected} info/RAW/RGB8 "
                    f"match baseline, {len(BLACKMAGIC_DCT.intersection(sources))} Blackmagic JPEG12 checks")
    if medians:
        worst, sample = max(medians)
        summary += (f", {len(medians)} Adobe checks "
                    f"(no median/p95 increase, largest median {worst:.3f} on #{sample})")
    if full and not args.sample:
        summary += ", storage layouts and 200 damaged files"
    return summary


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError, KeyError, zipfile.BadZipFile) as exc:
        sys.exit(f"FAIL: {exc}")
