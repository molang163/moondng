#!/usr/bin/env python3
"""Median wall time for the release CLI, including process startup and file I/O."""
import argparse
from hashlib import sha256
from pathlib import Path
from statistics import median
import subprocess
import tempfile
from time import perf_counter

BUILD = Path(__file__).resolve().parents[1] / "_build"
TARGETS = {
    "native": [BUILD / "native/release/build/cmd/moondng/moondng.exe"],
    "wasm": ["moonrun", BUILD / "wasm/release/build/cmd/moondng/moondng.wasm"],
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path, help="a supported Bayer or LinearRaw DNG")
    parser.add_argument("--runs", type=int, default=3, help="measured runs after one warm-up")
    parser.add_argument("--target", choices=[*TARGETS, "all"], default="all")
    parser.add_argument("--algorithm", choices=["bilinear", "malvar", "ahd"], default="bilinear")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    print(f"{args.input.name} {args.algorithm} SHA-256 {sha256(args.input.read_bytes()).hexdigest()}")
    with tempfile.TemporaryDirectory() as folder:
        for suffix in ("raw", "ppm", "png"):
            command = "raw" if suffix == "raw" else "develop"
            options = [] if suffix == "raw" else ["--algorithm", args.algorithm]
            dest = Path(folder) / f"out.{suffix}"
            reference = None
            for name, program in TARGETS.items():
                if args.target not in ("all", name):
                    continue
                times = []
                for _ in range(args.runs + 1):
                    start = perf_counter()
                    subprocess.run([*program, command, args.input, dest, *options], check=True)
                    times.append(perf_counter() - start)
                    digest = sha256(dest.read_bytes()).digest()
                    if not dest.stat().st_size or reference not in (None, digest):
                        raise ValueError(f"{name} {suffix}: empty or inconsistent output")
                    reference = digest
                    dest.unlink()
                samples = " ".join(f"{x:.3f}" for x in times[1:])
                print(f"{name:6} {suffix} median {median(times[1:]):.3f} s  [{samples}]", flush=True)


if __name__ == "__main__":
    main()
