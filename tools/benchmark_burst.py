#!/usr/bin/env python3
"""Alternate native/Wasm release CLIs and verify their full burst rasters."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
from statistics import median
import subprocess
import tempfile
from time import perf_counter

from benchmark import TARGETS


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", type=Path, nargs="+")
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--verify-all", action="store_true", help="also compare JS and Wasm-GC once")
    args = parser.parse_args()
    if args.runs < 1 or not 1 <= len(args.inputs) <= 15:
        parser.error("expected 1–15 inputs and a positive run count")
    times = {key: [] for key in TARGETS}
    expected = None
    with tempfile.TemporaryDirectory() as folder:
        output = Path(folder) / "burst.raw"

        def run(name, program):
            nonlocal expected
            start = perf_counter()
            report = subprocess.check_output([*program, "burst", output, *args.inputs])
            elapsed = perf_counter() - start
            info = json.loads(report)
            samples = output.read_bytes()
            output.unlink()
            if len(samples) != 2 * info["width"] * info["height"]:
                raise ValueError(f"{name}: wrong raster size")
            signature = (info["reference"], info["used"], sha256(samples).hexdigest())
            if expected is None:
                print(f"reference, frames and raw SHA-256: {signature}", flush=True)
                expected = signature
            if signature != expected:
                raise ValueError(f"{name}: inconsistent result {signature}")
            print(f"{name} {elapsed:.3f} s", flush=True)
            return elapsed

        for i in range(args.runs + 1):
            print("warm-up" if i == 0 else f"round {i}", flush=True)
            for name, cmd in TARGETS.items():
                times[name].append(run(name, cmd))
        for name, values in times.items():
            print(f"{name} median {median(values[1:]):.3f} s", flush=True)
        if args.verify_all:
            script = Path(__file__).resolve().parents[1] / "cmd/burst/main.mjs"
            for target in ("js", "wasm-gc"):
                run(target, ["node", script, "--target", target])


if __name__ == "__main__":
    main()
