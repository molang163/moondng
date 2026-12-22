#!/usr/bin/env python3
"""Check moondng raw against LibRaw using the CC0 samples in samples.tsv.

Download once: python3 tools/verify_raw.py --cache /tmp/dngs --fetch-only
Run offline:   python3 tools/verify_raw.py --cache /tmp/dngs --cli ./moondng
Requires Python 3.9+, plus c++, pkg-config and LibRaw headers for the offline run.
"""
import argparse
import csv
import hashlib
from pathlib import Path
import json
import shlex
import shutil
import subprocess
import sys
import tempfile
from time import sleep
from urllib.error import HTTPError, URLError
from urllib.request import urlopen

TOOLS = Path(__file__).resolve().parent


def read_samples():
    with (TOOLS / "samples.tsv").open(encoding="utf-8") as f:
        samples = list(csv.DictReader((line for line in f if not line.startswith("#")), delimiter="\t"))
    if not samples:
        raise ValueError("empty samples.tsv")
    return samples


def verify_hash(path, expected):
    actual = hashlib.sha256(path.read_bytes()).hexdigest()
    if actual != expected:
        raise ValueError(f"{path}: SHA-256 mismatch, expected {expected}, got {actual}")


def sample_file(sample, cache, fetch):
    path = cache / (sample["id"] + ".dng")
    if path.exists():
        verify_hash(path, sample["sha256"])
    elif fetch:
        # Keep incomplete downloads out of the cache under their final names.
        with tempfile.TemporaryDirectory(dir=cache) as folder:
            temp = Path(folder) / path.name
            for attempt in range(3):
                try:
                    with urlopen(sample["url"], timeout=60) as response, temp.open("wb") as out:
                        shutil.copyfileobj(response, out)
                    break
                except (URLError, TimeoutError, ConnectionError) as exc:
                    if attempt == 2 or (isinstance(exc, HTTPError) and
                                        exc.code < 500 and exc.code not in (408, 429)):
                        raise
                    delay = 5 * (attempt + 1)
                    print(f"{exc}, retrying in {delay}s", file=sys.stderr)
                    sleep(delay)
            verify_hash(temp, sample["sha256"])
            temp.replace(path)
    else:
        raise FileNotFoundError(f"{path} missing, run with --fetch-only first")
    return path


def build_reference(folder):
    flags = subprocess.check_output(["pkg-config", "--cflags", "--libs", "libraw"], text=True)
    binary = folder / "libraw_compare"
    subprocess.run(["c++", "-std=c++11", "-O2", TOOLS / "libraw_compare.cpp",
                    "-o", binary, *shlex.split(flags)], check=True)
    return binary


def check_raw(cli, reference, source, sample, output):
    expected = sample["expected"]
    if expected == "lossy":
        reason = "SOF3" if sample["compression"] == "7" else "compression " + sample["compression"]
        for command in (["info", source], ["raw", source, output],
                        ["develop", source, output.with_suffix(".png")]):
            result = subprocess.run([cli, *command], capture_output=True, text=True)
            if result.returncode != 1 or reason not in result.stderr:
                raise ValueError(f"{command[0]}: expected unsupported JPEG error, "
                                 f"exit={result.returncode}: {result.stderr}")
            if result.stdout or (len(command) > 2 and command[2].exists()):
                raise ValueError(f"{command[0]} produced output for a lossy main image")
        print("info/raw/develop rejected non-SOF3 JPEG with no output")
        return 0
    info = json.loads(subprocess.check_output([cli, "info", source]))
    has_lut = info["linearization_entries"] > 0
    rgb = info["samples_per_pixel"] == 3
    kind = ("rgb-lut" if has_lut else "rgb") if rgb else ("lut" if has_lut else "ok")
    if (str(info["compression"]) != sample["compression"] or expected != kind or
            info["samples_per_pixel"] not in (1, 3) or rgb != (info["bayer"] == "NoCFA")):
        raise ValueError(f"unexpected compression, layout or linearization table for {source.name}")
    for expand in ([False, True] if has_lut else [False]):
        options = ["--linearized"] if expand else []
        subprocess.run([cli, "raw", source, output, *options], check=True)
        mode = ["--stored"] if has_lut and not expand else []
        if subprocess.run([reference, source, output, *mode]).returncode:
            raise ValueError(f"LibRaw comparison failed for {source.name}")
        output.unlink()
    return info["width"] * info["height"] * info["samples_per_pixel"]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cache", required=True, type=Path, help="directory containing <id>.dng")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--fetch-only", action="store_true", help="download missing files and verify SHA-256")
    mode.add_argument("--cli", type=Path, help="moondng executable (offline verification)")
    samples = read_samples()
    parser.add_argument("--sample", choices=[s["id"] for s in samples], action="append",
                        help="restrict to a camera file, repeat for several")
    args = parser.parse_args()
    if args.sample:
        samples = [s for s in samples if s["id"] in args.sample]
    if args.fetch_only:
        args.cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as folder:
        work = Path(folder)
        reference = build_reference(work) if args.cli else None
        total = positives = 0
        for sample in samples:
            print(f"#{sample['id']}", end=" ", flush=True)
            source = sample_file(sample, args.cache, args.fetch_only)
            if args.fetch_only:
                print("SHA-256 OK")
            else:
                n = check_raw(args.cli.resolve(), reference, source, sample, work / "out.raw")
                positives += n > 0
                total += n
        if args.cli:
            rgb = sum(s["expected"] in ("rgb", "rgb-lut") for s in samples)
            print(f"{positives - rgb} Bayer + {rgb} LinearRaw DNGs, {total:,} stored samples, "
                  f"{len(samples) - positives} expected rejections")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
