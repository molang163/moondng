#!/usr/bin/env python3
"""Compare monochrome LinearRaw repairs with Adobe DNG SDK 1.7.1.

python3 tools/verify_mono_bad_pixels.py --cli ./moondng --adobe ./dng_validate
"""
import argparse
from pathlib import Path
from struct import pack
import subprocess
import tempfile

import numpy as np
import tifffile

from verify_opcodes import opcode, write
from verify_render import read_ppm16


def listed(phase, points=(), rects=(), optional=False):
    payload = (pack(">3I", phase, len(points), len(rects))
               + b"".join(pack(">2I", *point) for point in points)
               + b"".join(pack(">4I", *rect) for rect in rects))
    return opcode(5, payload, optional)


def cases():
    ramp = np.random.default_rng(56628).integers(1, 65535, (31, 32), dtype="u2")
    for phase in range(4):
        for marker in (0, 32768, 65535):
            image = ramp.copy()
            image[[0, 0, -1, -1, 0, 9, -1, 15], [0, -1, 0, -1, 7, -1, 17, 0]] = marker
            image[10:16, 7:15] = marker
            image[21, 13:18] = marker
            yield f"marker-{phase}-{marker}", image, opcode(4, pack(">II", marker, phase)), None

        for name, points, rects in [
            ("points", [(0, 0), (0, 31), (30, 0), (30, 31), (18, 31), (2, 2),
                        (4, 18), (13, 12), (14, 13), (13, 13), (22, 19), (22, 19)], []),
            ("boxes", [(5, 4), (13, 20)], [(0, 0, 5, 4), (9, 15, 25, 24), (14, 17, 19, 28)]),
            ("column", [(9, 8)], [(0, 9, 31, 10)]),
            ("adjacent", [], [(2, 6, 19, 7), (14, 10, 30, 11), (16, 0, 31, 1)]),
            ("row", [], [(7, 3, 8, 16)]),
        ]:
            # SDK 1.7.1 displaces an isolated row write by (-4, +4).
            # Use the transposed column as the reference for the declared row.
            transpose = None
            if name == "row":
                (t, l, b, r), = rects
                transpose = listed(phase, rects=[(l, t, r, b)])
            yield f"{name}-{phase}", ramp, listed(phase, points, rects), transpose


def verify(cli, adobe, folder):
    accepted = rejected = checked = changed = 0
    tags = [(254, "I", 1, 0, False), (274, "H", 1, 1, False),
            (50707, "B", 4, (1, 7, 1, 0), False)]
    for tag in (51008, 51009, 51022):
        stage = "demosaic" if tag == 51022 else "sensor"
        for name, image, op, transpose in cases():
            src = folder / f"{tag}-{name}.dng"
            write(src, image, {tag: [op]}, tags)
            ref = src
            if transpose:
                ref = folder / f"{tag}-{name}-column.dng"
                write(ref, image.T, {tag: [transpose]}, tags)
            subprocess.run([adobe, "-3" if tag == 51022 else "-2", ref.with_suffix(""), ref],
                           capture_output=True, check=True, timeout=15)
            expected = tifffile.imread(ref.with_suffix(".tif"))
            if transpose:
                expected = expected.T
            raw, ppm = src.with_suffix(".raw"), src.with_suffix(".ppm")
            subprocess.run([cli, "raw", src, raw], check=True, timeout=15)
            if raw.read_bytes() != image.astype("<u2").tobytes():
                raise ValueError(f"{src.name}: stored pixels changed")
            subprocess.run([cli, "develop", src, ppm, "--stage", stage, "--tone", "linear",
                            "--bits", "16"], check=True, timeout=15)
            actual = read_ppm16(ppm, *image.shape[::-1])
            np.testing.assert_array_equal(actual, np.broadcast_to(expected[..., None], actual.shape),
                                          err_msg=src.name)
            accepted += 1
            checked += expected.size
            changed += np.count_nonzero(image != expected)

        # The SDK checks the stage's plane count even for a known optional opcode.
        rgb = np.full((19, 23, 3), (1111, 2222, 3333), dtype="u2")
        rgb[8, 9, 1] = 0
        for optional in (False, True):
            for op in (opcode(4, pack(">II", 0, 2), optional),
                       listed(2, [(8, 9)], optional=optional)):
                src = folder / f"rgb-{tag}-{op[3]}-{optional}.dng"
                write(src, rgb, {tag: [op]}, tags)
                sdk = subprocess.run([adobe, "-3", src.with_suffix(""), src],
                                     capture_output=True, timeout=15)
                info = subprocess.run([cli, "info", src], capture_output=True, timeout=15)
                if sdk.returncode != 106 or info.returncode != 1 or b"bad-pixel" not in info.stderr:
                    raise ValueError(f"{src.name}: unexpected SDK or CLI status {sdk}, {info}")
                rejected += 1
    print(f"{accepted} monochrome DNGs, {checked} pixels, {changed} repaired, "
          f"all RGB16 channels exact, {rejected} RGB DNGs rejected")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--adobe", required=True, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        verify(args.cli.resolve(), args.adobe.resolve(), Path(tmp))
