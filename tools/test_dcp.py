#!/usr/bin/env python3
"""Compare standalone and embedded profiles through the CLI and Adobe DNG SDK."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import tempfile

import numpy as np

from benchmark import TARGETS


def run(command, error=None):
    process = subprocess.run(command, capture_output=True, text=True)
    if error is None and process.returncode == 0:
        return process.stdout
    if error and process.returncode != 0 and error in process.stderr:
        return
    raise RuntimeError(f"{command}: exit {process.returncode}, expected {error or 'success'}"
                       f"\n{process.stdout}\n{process.stderr}")


def render(ppm, source, profile, target="native"):
    run([*TARGETS[target], "develop", source, ppm, "--bits", "16", "--look", "on",
         "--camera-profile", profile])
    with ppm.open("rb") as f:
        magic = f.readline()
        width, height = map(int, f.readline().split())
        if magic != b"P6\n" or f.readline() != b"65535\n":
            raise ValueError("expected a 16-bit PPM")
        pixels = np.memmap(ppm, dtype=">u2", mode="r", offset=f.tell())
    if pixels.size != width * height * 3 or not pixels.size:
        raise ValueError("wrong image size")
    return pixels.reshape(height, width, 3)


def compare(embedded, other):
    if embedded.shape != other.shape:
        raise ValueError("image dimensions changed")
    total, peak = 0, 0
    for i in range(0, len(embedded), 64):
        block = slice(i, i + 64)
        delta = np.abs(embedded[block].astype(np.int32) - other[block])
        total += int(delta.sum())
        peak = max(peak, int(delta.max()))
    return total / embedded.size, peak


def check_rejections(folder, sdk, cache):
    cli = TARGETS["native"]
    lumia = cache / "2916.dng"
    existing = folder / "2916-1.dcp"
    saved = existing.read_bytes()
    new = folder / "new.dcp"
    run([*cli, "export-profile", lumia, existing], "cannot write")
    run([*cli, "export-profile", lumia, new, "--camera-profile", "3"], "index out of range")
    run([*cli, "export-profile", cache / "7280.dng", new], "ProfileEmbedPolicy")
    run([sdk, lumia, existing, existing], "output already exists")
    run([sdk, cache / "1031.dng", existing, new], "external model mismatch")
    # The SDK rewrite of this profile has no model restriction. The color
    # data comparison itself must still distinguish it from the Canon profile.
    run([sdk, cache / "1031.dng", folder / "2916-1.sdk.DCP", new], "render data differs")
    broken = folder / "bad.dcp"
    broken.write_bytes(saved[:6])
    out = folder / "bad.ppm"
    develop = [*cli, "develop", lumia, out, "--camera-profile"]
    run([*develop, broken], "truncated camera profile")
    run([*develop, folder / "1031-0.dcp"], "UniqueCameraModel")
    run([*develop, existing, "--icc", "current"], "choose either")
    run([*develop, "Unknown"], "unknown camera profile")
    if existing.read_bytes() != saved or new.exists() or out.exists():
        raise ValueError("failed command changed an output file")
    print("Rejections and existing output protection passed", flush=True)


def check_profiles(args, folder):
    cases = [(args.cache / f"{n}.dng", i) for n, i in
             [(6757, 6), (2916, 0), (2916, 1), (2916, 2), (1031, 0), (7751, 0)]]
    if args.hdrplus:
        cases.extend((args.hdrplus / scene / "payload_N000.dng", 0) for scene in
                     ("0030_20151214_101221_477", "0047_20160609_133132_746",
                      "0132_20160917_175200_202"))
    lumia = set()
    for source, index in cases:
        name = source.stem if source.stem.isdigit() else source.parent.name
        ours = folder / f"{name}-{index}.dcp"
        adobe = ours.with_suffix(".sdk.DCP")
        args_out = ["--camera-profile", str(index)]
        run([*TARGETS["native"], "export-profile", source, ours, *args_out])
        other = ours.with_suffix(".wasm.dcp")
        run([*TARGETS["wasm"], "export-profile", source, other, *args_out])
        if ours.read_bytes() != other.read_bytes():
            raise ValueError(f"{name}: native and Wasm exported different data")
        report = run([args.sdk, source, ours, adobe])
        # Pixel 8 Pro has custom IlluminantData3, written in host byte order
        # by the SDK. The other samples exercise the reverse byte order.
        marks = {ours.read_bytes()[:2], adobe.read_bytes()[:2]}
        if (not report.startswith(f"SDK profile {index} matches,") or
                (name != "7751" and marks != {b"II", b"MM"})):
            raise ValueError(report)
        original = folder / "original.ppm"
        external = folder / "external.ppm"
        rewritten = folder / "rewritten.ppm"
        embedded = render(original, source, str(index))
        if name == "6757":
            if embedded.min() == embedded.max() or not np.array_equal(
                    embedded[..., :2], embedded[..., 1:]):
                raise ValueError("Sigma Monochrome did not produce a grayscale photo")
            if not np.array_equal(embedded, render(external, source, "Monochrome", "wasm")):
                raise ValueError("Sigma Monochrome changed between index and name or backends")
            external.unlink()
        if not np.array_equal(embedded, render(external, source, ours)):
            raise ValueError(f"{name} profile {index}: exported DCP changed the pixels")
        external.unlink()
        # Adobe normalizes and rounds ColorMatrix entries before writing a
        # profile. Measure the resulting change separately from our export.
        sdk_pixels = render(rewritten, source, adobe)
        mean, peak = compare(embedded, sdk_pixels)
        if name == "2916":
            lumia.add(hashlib.sha256(embedded).digest())
            if index == 0:
                default = folder / "default.dcp"
                run([*TARGETS["native"], "export-profile", source, default])
                if default.read_bytes() != ours.read_bytes():
                    raise ValueError("default export did not select Generic")
            if index == 1:
                if not np.array_equal(embedded, render(external, source, "Flash")):
                    raise ValueError("selection by name no longer matches the index")
                external.unlink()
                if not np.array_equal(sdk_pixels, render(external, source, adobe, "wasm")):
                    raise ValueError("Wasm and native rendered the SDK profile differently")
                external.unlink()
        del embedded, sdk_pixels
        original.unlink()
        rewritten.unlink()
        print(name, report.strip(), f"RGB16 export exact, SDK rewrite MAE {mean:.5f} max {peak}",
              flush=True)
    if len(lumia) != 3:
        raise ValueError("the three Lumia profiles no longer change the pixels")
    check_rejections(folder, args.sdk, args.cache)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True, help="raw.pixls.us DNG directory")
    parser.add_argument("--sdk", type=Path, required=True, help="local build of dcp_sdk.cpp")
    parser.add_argument("--hdrplus", type=Path, help="HDR+ bursts directory")
    with tempfile.TemporaryDirectory() as tmp:
        check_profiles(parser.parse_args(), Path(tmp))
