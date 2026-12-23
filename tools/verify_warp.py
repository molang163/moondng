#!/usr/bin/env python3
"""Check DNG warp opcodes against a NumPy reference on synthetic LinearRaw images.

Run: python3 tools/verify_warp.py --cli ./moondng [--output /tmp/warp-dngs]
"""
import argparse
from pathlib import Path
from struct import pack
import subprocess
import sys
import tempfile
from typing import NamedTuple

import numpy as np

from verify_opcodes import write
from verify_render import compare_strip, read_ppm16


class Warp(NamedTuple):
    kind: int
    coeffs: tuple
    center: tuple
    reciprocal: int = 0
    optional: bool = False

    def encode(self):
        data = pack(">I", len(self.coeffs)) + np.asarray(self.coeffs, ">f8").tobytes()
        data += pack(">dd", *self.center)
        if self.kind == 14:
            data += pack(">I", self.reciprocal)
        version = 0x01060000 if self.kind == 14 else 0x01030000
        return pack(">4I", self.kind, version, self.optional, len(data)) + data


def taps(t, size):
    """Catmull-Rom convolution with repeated border samples."""
    t = t.clip(0, size - 1)  # Extend the boundary value beyond the image.
    base = np.floor(t).astype(int)
    for i in range(-1, 3):
        d = np.abs(t - (base + i))
        weight = np.where(d <= 1, 1 - 2.5*d**2 + 1.5*d**3, -.5*(d - 1)*(2 - d)**2)
        yield (base + i).clip(0, size - 1), weight


def warp(rgb, op):
    # DNG 1.7.1, pp. 107, 109 and 120-121. Map output pixels back to the input.
    h, w, _ = rgb.shape
    cx, cy = np.array(op.center) * (w - 1, h - 1)
    y, x = np.indices((h, w))
    m = np.hypot(x - cx, y - cy).max()
    dx, dy = (x - cx) / m, (y - cy) / m
    r = np.hypot(dx, dy)
    result = np.zeros_like(rgb)
    for c in range(3):
        k = op.coeffs[c % len(op.coeffs)]
        tx = ty = 0
        if op.kind == 2:
            theta = np.arctan(r)
            radial = sum(a * theta**(2*i + 1) for i, a in enumerate(k))
            f = np.divide(radial, r, out=np.full_like(r, k[0]), where=r != 0)
        else:
            if op.kind == 1:
                f = sum(a * r**(2*i) for i, a in enumerate(k[:4]))
                t0, t1 = k[4:]
            else:
                t0, t1, lo, hi = k[15:]
                f = np.polynomial.polynomial.polyval(r.clip(lo, hi), k[:15])
                if op.reciprocal:
                    f = 1 / f
            tx = t0*2*dx*dy + t1*(r**2 + 2*dx**2)
            ty = t1*2*dx*dy + t0*(r**2 + 2*dy**2)
        xt = list(taps(cx + m*(dx*f + tx), w))
        for iy, wy in taps(cy + m*(dy*f + ty), h):
            for ix, wx in xt:
                result[..., c] += rgb[iy, ix, c] * wx * wy
    return result.clip(0, 1)


def cases():
    rect = Warp(1, ((.93, -.026, .014, -.007, .012, -.016),), (.37, .62))
    fish = Warp(2, ((1.02, .15, -.04, .01), (.98, .08, .03, -.02),
                    (1.06, .19, .04, .01)), (.5, .5))
    extra = Warp(14, (
        (1.01, .08, -.01, .03) + (0,)*10 + (.024, .005, -.009, .2, .75),
        (.97, .06, .02, -.01) + (0,)*10 + (.038, -.008, .01, .1, .85),
        (1.03, .05, .015, .01) + (0,)*10 + (.016, -.01, .014, .3, .95),
    ), (.62, .41))
    inv = extra._replace(reciprocal=2)  # Any non-zero LONG enables division.
    opt = inv._replace(optional=True)
    yield "optional", {51022: [opt]}, [inv], []
    for tag in (51008, 51009, 51022):
        for op in (rect, fish, inv):
            yield f"list{tag}-id{op.kind}", {tag: [op]}, [op], None
        yield f"list{tag}-chain", {tag: [inv, rect, fish]}, [inv, rect, fish], None
    yield "direct", {51022: [extra]}, [extra], None
    yield "across", {51008: [rect], 51009: [inv], 51022: [fish]}, [rect, inv, fish], None
    # Optional ID 14 suppresses only its immediate ID 1/2 fallback in the same list.
    yield "skip1", {51022: [opt, rect, fish]}, [inv, fish], [rect, fish]
    yield "skip2", {51022: [opt, fish, rect]}, [inv, rect], [fish, rect]
    yield "gap", {51022: [opt, extra, rect]}, [inv, extra, rect], [extra, rect]
    yield "separate", {51009: [opt], 51022: [rect]}, [inv, rect], [rect]


def verify(cli, folder, output):
    y, x, c = np.indices((25, 33, 3))
    image = ((1879*x + 2483*y + 317*x*y + 13807*c) % 65536).astype(np.uint16)
    for name, lists, on, off in cases():
        path = folder / f"warp-{name}.dng"
        write(path, image, {tag: [op.encode() for op in ops] for tag, ops in lists.items()})
        for lens, ops in (("on", on), ("off", off)):
            if ops is None:
                continue
            label = f"{name}-{lens}"
            ppm = folder / f"{label}.ppm"
            subprocess.run([cli, "develop", path, ppm, "--stage", "demosaic", "--bits", "16",
                            "--tone", "linear", "--lens", lens], check=True)
            expected = image / 65535
            for i, op in enumerate(ops):
                expected = warp(expected, op)
                # List 1 writes raw integer codes after each required operation.
                if i < len(lists.get(51008, ())):
                    expected = np.floor(expected * 65535 + .5) / 65535
            actual = read_ppm16(ppm, image.shape[1], image.shape[0])
            worst = {label: 0.}
            compare_strip({label: actual}, {label: expected}, worst, 0, 0, 0)
            print(f"{label}: max |code-ideal|={worst[label]:.6f}")
        if output:
            with (output / path.name).open("xb") as dest:
                dest.write(path.read_bytes())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--output", type=Path, help="save passing DNGs in a fresh directory")
    args = parser.parse_args()
    if args.output:
        args.output.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory() as folder:
        verify(args.cli.resolve(), Path(folder), args.output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
