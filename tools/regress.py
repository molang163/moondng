#!/usr/bin/env python3
"""Run 快速 (11 photos) or 全量 (257 photos, Adobe, storage and damage tests).

Run from the repository root. Only --fetch-only downloads photos.
See tools/README.md for dependencies and how to save the previous release.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
from contextlib import ExitStack
import filecmp
from fractions import Fraction
import json
import os
from pathlib import Path
import random
import shutil
import struct
import subprocess
import sys
import tempfile
from threading import Semaphore
import zlib

from verify_raw import (BLACKMAGIC_DCT, SOF3_TQ, build_reference, check_cfa_dct,
                        read_samples, sample_file)
from verify_storage import build_libraw

CLI = Path("_build/native/release/build/cmd/moondng/moondng.exe").resolve()
CACHE = Path.home() / ".cache" / "moondng"
QUICK = "2649 7280 1033 884 7783 7317 3839 3215 2644 3229 3973".split()
REJECT = {"3839": "invalid TIFF byte order", "3978": "invalid TIFF byte order"}
BAD_PREVIEW = {"3024", "3025", "4709"}
NV21_PREVIEW = {"2738": 4, "3552": 12, "3563": 12}


def run(*command, stdout=subprocess.PIPE, timeout=300):
    result = subprocess.run(command, stdout=stdout, stderr=subprocess.PIPE, timeout=timeout)
    if result.returncode:
        detail = (result.stderr or result.stdout or b"").decode(errors="replace")
        raise ValueError(f"{' '.join(map(str, command))} (exit {result.returncode})\n{detail[-1200:]}")
    return result.stdout


def reject(cli, source, folder, reason, *, allow_read=False):
    for op, suffix in [("info", ""), ("raw", ".raw"), ("develop", ".ppm")]:
        output = [folder / ("reject" + suffix)] if suffix else []
        r = subprocess.run([cli, op, source, *output], capture_output=True, timeout=30)
        if allow_read and op == "info" and r.returncode == 0:
            return r.stdout
        if r.returncode != 1 or reason.encode() not in r.stderr or r.stdout:
            raise ValueError(f"{cli} {op}: expected clean rejection ({reason}), "
                             f"exit {r.returncode}, {r.stderr[-200:]!r}")
        if output and output[0].exists():
            raise ValueError(f"{cli} {op}: left an output file after rejection")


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


def user_crop(source, ref):
    # dng_validate leaves DefaultUserCrop unapplied on these two orientation-1 files.
    import numpy as np
    import tifffile
    from verify_user_crop import axis, scaled

    with tifffile.TiffFile(source) as tif:
        page, = (p for p in [*tif.pages, *(tif.pages[0].pages or [])]
                 if p.subfiletype == 0 and 51125 in p.tags)
        w, h = page.tags.valueof(50720)
        if ref.shape[:2] != (h, w):
            raise ValueError(f"unexpected uncropped SDK dimensions {ref.shape}")
        v = page.tags.valueof(51125)
        top, left, bottom, right = (Fraction(n, d) for n, d in zip(v[::2], v[1::2]))
    x, y = axis(0, w, left, right, 1), axis(0, h, top, bottom, 1)
    if x[0].is_integer() and y[0].is_integer() and x[1] == x[2] and y[1] == y[2]:
        return ref[int(y[0]):int(y[0])+y[2], int(x[0]):int(x[0])+x[2]]
    rgb = np.dstack([scaled(ref[:, :, c].astype(np.float64), x, y) for c in range(3)])
    return np.rint(rgb.clip(0, 65535)).astype(np.uint16)


def adobe(source, sdk, baseline, folder):
    import numpy as np
    from verify_display import blocks, sdk_reference
    from verify_render import read_ppm16

    controlled, ref = sdk_reference(sdk, source, folder)
    if source.stem in ("1265", "7872"):
        ref = user_crop(source, ref)
    h, w = ref.shape[:2]
    target = blocks(ref)
    del ref

    def errors(cli, name):
        out = folder / name
        run(cli, "develop", controlled, out, "--bits", "16", "--look", "on")
        delta = np.abs(blocks(read_ppm16(out, w, h)) - target).max(axis=2)
        return np.percentile(delta, [50, 95])

    before, now = errors(baseline, "before16.ppm"), errors(CLI, "now16.ppm")
    if np.any(now > before):
        raise ValueError(f"Adobe block errors (median, p95) increased from {before} to {now}")
    return now[0]


def check_info(key, old, new):
    # Require the known new diagnostic, preserving every other byte.
    if key in SOF3_TQ:
        start = b'    "issues": [\n'
        warning = b'''      {
        "field": "SOF3",
        "message": "ignored nonzero Tq, Se or Ah in lossless JPEG"
      },
'''
        if warning not in old:
            old = old.replace(start, start + warning, 1)
    elif key in BAD_PREVIEW or key in NV21_PREVIEW:
        # 0.4 had no diagnostic. 0.5.1 already reported the oversized strip.
        old = old.replace(b'    "issues": []', b'''    "issues": [
      {
        "field": "image 0",
        "message": "block 0 outside file or empty"
      }
    ]''', 1)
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


def photo(source, baseline, sdk, libraw, floats, large_images):
    with tempfile.TemporaryDirectory() as tmp, ExitStack() as limits:
        folder = Path(tmp)
        if source.stem in REJECT:
            for cli in (baseline, CLI):
                reject(cli, source, folder, REJECT[source.stem])
            run("node", "tools/verify_backends.mjs", "--reject", source)
            return 0, None, False

        # Only 0.4.0 rejects paired-row SOF1. Compare all bytes on newer baselines.
        blackmagic = source.stem in BLACKMAGIC_DCT
        if blackmagic:
            old = reject(baseline, source, folder, "SOF3", allow_read=True)
        else:
            old = run(baseline, "info", source)
        new = run(CLI, "info", source)
        info = json.loads(new)
        if old is not None:
            check_info(source.stem, old, new)
        pixels = info["width"] * info["height"]
        if pixels >= 40_000_000:
            limits.enter_context(large_images)
        count = pixels * info["samples_per_pixel"]
        for op, suffix in [("raw", ".raw"), ("develop", ".ppm")]:
            before, now = folder / ("before" + suffix), folder / ("now" + suffix)
            run(CLI, op, source, now)
            if old is not None:
                run(baseline, op, source, before)
                if not filecmp.cmp(before, now, shallow=False):
                    raise ValueError(f"{op} bytes differ from previous release")
                before.unlink()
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
            now.unlink()
        if sdk or source.stem in ("2649", "7280", "7317"):
            # One process checks all four targets in sequence. Large images
            # can exceed five minutes when eight files share the machine.
            run("node", "--max-old-space-size=6144", "tools/verify_backends.mjs", source,
                timeout=600)
        # dng_validate still cannot render these three files.
        median = adobe(source, sdk, baseline, folder) if sdk and not blackmagic else None
        return count, median, old is None


def damage(folder):
    from test_cli import fixture, JXL_RAMP

    rng = random.Random(42)
    seeds = [fixture(), fixture(camera=True, profiles=True), fixture(profile_gain=True),
             fixture(width=6, height=5, compression=52546, samples=JXL_RAMP),
             fixture(camera=True, bits=32, compression=8,
                     samples=zlib.compress(struct.pack("<12I", *range(12))))]
    src = folder / "case.dng"
    for i in range(200):
        seed = seeds[i % len(seeds)]
        data = bytearray(seed)
        pos = rng.randrange(8, len(data) - 3)
        kind = i % 6
        if kind == 0:
            del data[4 if i == 0 else pos:]
        elif kind == 1:
            data[pos] ^= 1 << rng.randrange(8)
        elif kind == 2:
            end = min(len(data), pos + rng.randrange(1, 33))
            data[pos:end] = bytes(end - pos)
        elif kind == 3:
            data[pos] = rng.randrange(256)
        elif kind == 4:
            data[pos:pos+4] = b"\xff" * 4
        else:
            # The little-endian CLI fixtures end in one Classic TIFF directory.
            ifd, = struct.unpack_from("<I", data, 4)
            p, q = rng.sample(range(ifd + 10, len(data) - 4, 12), 2)
            data[p:p+4], data[q:q+4] = data[q:q+4], data[p:p+4]
        if data == seed:  # Zeroing or swapping identical values can be a no-op.
            data[pos] ^= 1
        src.write_bytes(data)
        for op, suffix in (("info", ""), ("check", ""), ("tags", ""), ("verify", ""),
                           ("raw", ".raw"), ("develop", ".png"), ("develop", ".ppm")):
            dest = src.with_suffix(suffix) if suffix else None
            args = [dest] if dest else []
            if suffix == ".ppm":
                args += ["--look", "on", "--algorithm", "ahd", "--best-quality"]
            label = f"damage #{i} {op}" + (f" {suffix}" if suffix else "")
            try:
                r = subprocess.run([CLI, op, src, *args], capture_output=True, timeout=5)
            except subprocess.TimeoutExpired as exc:
                raise ValueError(f"{label}: timed out after 5s") from exc
            if r.returncode not in (0, 1) or (i == 0 and r.returncode != 1):
                raise ValueError(f"{label}: unexpected exit {r.returncode}, {r.stderr[-160:]!r}")
            if r.returncode and dest and dest.exists():
                raise ValueError(f"{label}: left an output file after rejection")
            if not r.returncode and not (dest.exists() and dest.stat().st_size if dest else r.stdout):
                raise ValueError(f"{label}: no output after success")
            if dest:
                dest.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["快速", "全量"])
    parser.add_argument("-j", "--jobs", type=int, choices=range(1, 9), default=2,
                        help="parallel photos and build jobs (default: 2, at most 3 photos ≥40 MP)")
    parser.add_argument("--sample", action="append", help="rerun only these photos, repeatable")
    parser.add_argument("--cache", type=Path, action="append", help="sample directory, repeatable")
    parser.add_argument("--baseline", type=Path, default=os.getenv("MOONDNG_BASELINE", CACHE / "baseline"),
                        help="previous native CLI (MOONDNG_BASELINE or ~/.cache/moondng/baseline)")
    parser.add_argument("--sdk", default=os.getenv("DNG_VALIDATE", "dng_validate"),
                        help="full run only, DNG_VALIDATE or dng_validate on PATH")
    parser.add_argument("--fetch-only", action="store_true", help="download missing photos and verify hashes")
    args = parser.parse_args()
    full = args.mode == "全量"
    caches = args.cache or [CACHE, CACHE.parent / "moondng-all" / "dng"]
    manifests = ("samples.tsv", "extra_samples.tsv", "compat_samples.tsv", "regression_samples.tsv")
    photos = {s["id"]: s for name in manifests for s in read_samples(name)}
    if len(photos) != 257 or len({s["sha256"] for s in photos.values()}) != 257:
        raise ValueError("expected 257 distinct photos")
    ids = args.sample or (photos if full else QUICK)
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

    baseline = args.baseline.resolve()
    if not baseline.is_file() or baseline == CLI:
        parser.error("--baseline must point to a separate native executable from the previous release")
    sdk = shutil.which(args.sdk) if full else None
    if full and not sdk:
        parser.error("supply --sdk /path/to/dng_validate or set DNG_VALIDATE")
    os.environ.update(OPENBLAS_NUM_THREADS="1", OMP_NUM_THREADS="1")
    run("moon", "build", "--release", "--target", "all", "-j", str(args.jobs), "cmd/moondng", "studio/inspect")
    failures = []
    samples = rejected = added = 0
    medians = []
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        libraw, floats = build_reference(work), build_libraw(work)
        large_images = Semaphore(3)
        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            tasks = {pool.submit(photo, src, baseline, sdk, libraw, floats, large_images): i
                     for i, src in sources.items()}
            for task in as_completed(tasks):
                try:
                    count, median, newly_readable = task.result()
                    samples += count
                    rejected += count == 0
                    added += newly_readable
                    if median is not None:
                        medians.append((median, tasks[task]))
                except (OSError, ValueError, subprocess.SubprocessError) as exc:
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
                damage(work)
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                failures.append(f"damage: {exc}")
    if failures:
        raise ValueError("\n".join(sorted(failures)))
    summary = f"PASS {args.mode}: {len(sources)} checked, {rejected} rejected as expected"
    if samples:
        summary += (f", {samples:,} samples, {len(sources) - rejected - added} info/RAW/RGB8 "
                    "match baseline")
        if added:
            summary += f", {added} new Blackmagic JPEG12 checks"
    if medians:
        worst, sample = max(medians)
        summary += (f", {len(medians)} Adobe checks "
                    f"(no median/p95 increase, largest median {worst:.3f} on #{sample})")
    if full and not args.sample:
        summary += ", storage layouts and 200 damaged files"
    print(summary)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        sys.exit(f"FAIL: {exc}")
