#!/usr/bin/env python3
"""Check synthetic DNG opcodes against NumPy and Adobe DNG SDK 1.7.1 stages.

Run: python3 tools/audit_opcodes.py --cli ./moondng --adobe ./dng_validate
The SDK supplies an independent acceptance and pixel check. For lens geometry,
compare the CLI to the specification math, reporting the SDK difference separately.
"""
import argparse
from pathlib import Path
from struct import pack
import subprocess
import tempfile

import numpy as np
import tifffile

from verify_opcodes import opcode, table, trim, vector, write
from verify_render import read_ppm16
from verify_warp import Warp, warp


def cases():
    """Yield name, pixels, lists, linear 16-bit expectations by lens mode, extra tags."""
    y, x, c = np.indices((17, 19, 3))
    rgb = np.array([10000, 20000, 30000], "u2")[c]
    area = pack(">8I", 1, 3, 17, 19, 1, 2, 3, 4)
    roi = np.s_[1::3, 3::4, 1:]
    mapped = rgb.copy()
    mapped[roi] = 45000
    lut = table(area, [45000])

    # p. 105. A future version of a known ID must also be skipped. Bit 1 alone
    # cannot excuse a required opcode during full-quality rendering.
    boundary = pack(">3I", 7, 0x01070100, 2) + lut[12:]
    unknown = opcode(1000, b"xyz", True)
    future = pack(">3I", 7, 0x01070101, 1) + table(area, [1234])[12:]
    yield "flags", rgb, {51009: [unknown, boundary, future]}, {"on": mapped, "off": mapped}, ()
    for name, op in (
        ("required-unknown", opcode(1000, b"xyz", 2)),
        ("required-future", future[:8] + pack(">I", 0) + future[12:]),
        ("truncated-optional", unknown[:-1]),
        ("degree-9", opcode(8, area + pack(">I10d", 9, *np.ones(10)))),
        ("short-row", vector(10, area, [1] * 5)),
    ):
        yield name, rgb, {51009: [op]}, {"on": None}, ()

    # pp. 58–59, 113. Each list establishes a new local origin. List 1
    # precedes ActiveArea. Include a full-size LUT and a one-entry table.
    ramp = (rgb + 3*x + 100*y).astype("u2")
    tags = [(50829, "I", 4, (1, 1, 15, 17), False), (50720, "H", 2, (12, 11), False)]
    full = pack(">8I", 0, 0, 11, 12, 2, 1, 1, 1)
    lists = {51008: [trim(1, 1, 17, 19)], 51009: [trim(1, 1, 14, 16)],
             51022: [trim(1, 1, 12, 13), table(full, np.arange(65535, -1, -1))]}
    expected = ramp[4:15, 4:16].copy()
    expected[..., 2] = 65535 - expected[..., 2]
    yield "three-trims", ramp, lists, {"on": expected}, tags
    pitch = pack(">8I", 1, 3, 17, 19, 1, 2, 0xffffffff, 1)
    expected = rgb.copy()
    expected[1, 3:, 1:] = 45000
    yield "long-pitch", rgb, {51009: [table(pitch, [45000])]}, {"on": expected}, ()

    # SDK intersects a nonempty plane span with the available channels.
    extra_planes = pack(">8I", 1, 3, 17, 19, 1, 3, 3, 4)
    yield "extra-planes", rgb, {51009: [table(extra_planes, [45000])]}, {"on": mapped}, ()

    # pp. 111–112. The same-phase neighborhood is uniform, so the answer
    # does not depend on the bad-pixel interpolation kernel.
    for tag, phase, marker in ((51008, 0, 65535), (51009, 3, 65535), (51009, 3, 1)):
        cfa = np.full((25, 27), 20000, "u2")
        cfa[13, 9] = marker
        cfa[8:11, 17:19] = 4567
        cfa[19, 15] = 34567
        expected = np.full_like(cfa, 20000)
        if marker == 1:
            cfa[6, 7] = expected[6, 7] = 65535  # not the marker
        ops = [opcode(4, pack(">2I", marker, phase)),
               opcode(5, pack(">9I", phase, 1, 1, 19, 15, 8, 17, 11, 19))]
        tags = [(33421, "H", 2, (2, 2), False),
                (33422, "B", 4, (2, 1, 1, 0) if phase else (0, 1, 1, 2), False),
                (50719, "H", 2, (4, 4), False), (50720, "H", 2, (19, 17), False)]
        yield f"bayer-{tag}-{marker}", cfa, {tag: ops}, {"on": expected}, tags

    # p. 114. Degree zero followed by degree eight. Reversing or deferring
    # clipping gives different results.
    ops = [opcode(8, area + pack(">Id", 0, 1.25)),
           opcode(8, area + pack(">I9d", 8, .125, *([0]*7), .25))]
    expected = rgb.astype(float)
    expected[roi] = .375 * 65535
    yield "polynomial", rgb, {51022: ops}, {"on": expected}, ()

    # pp. 115–116. SDK indexes map planes by absolute image plane and
    # repeats the last map plane when the image has more channels.
    for tag, gains in ((51008, (.5, .75, 1.5)), (51009, (.5, .75)),
                       (51022, (.5, .75, 1.5)), (51009, (-.125,))):
        n = len(gains)
        op = opcode(9, area + pack(f">2I4dI{n}f", 1, 1, 1, 1, 0, 0, n, *gains))
        expected = rgb.astype(float)
        expected[roi] *= np.take(gains, [1, 2], mode="clip")
        yield f"gain-{tag}-{n}", rgb, {tag: [op]}, {"on": expected.clip(0, 65535)}, ()

    # pp. 116–119. Odd top and left, both pitches > 1, partial last stride.
    # Use exact binary factors so integer-stage rounding cannot hide order.
    row = np.arange(6)[:, None, None]
    col = np.arange(4)[None, :, None]
    ops = []
    expected = rgb.astype(float)
    selected = expected[roi]
    for kind, a in ((10, (row-3)*1024), (13, 1+col/2), (11, (col-1)*2048), (12, 1-row/8)):
        ops.append(vector(kind, area, a.ravel()))
        selected[:] = np.floor(np.clip(selected*a if kind >= 12 else selected+a, 0, 65535) + .5)
    yield "axis-order", rgb, {51008: ops}, {"on": expected}, ()
    for tag, kind, count in ((51009, 10, 6), (51022, 11, 4)):
        for dtype, amount in (("u1", 1024), ("u2", 1024), ("u4", .125), ("f4", .125)):
            # SDK 1.7.1 adds in 16-bit codes on integer stages, in units of
            # linear white on floating-point stages. Compare both paths.
            if dtype == "f4":
                image = (rgb / 65535).astype(dtype)
                expected = image.astype(float) * 65535
            else:
                white = np.iinfo(dtype).max
                image = np.rint(rgb / 65535 * white).astype(dtype)
                expected = image.astype(float) / white * 65535
            expected[roi] += amount if dtype in ("u1", "u2") else amount * 65535
            op = vector(kind, area, [amount] * count)
            yield f"delta-{tag}-{dtype}", image, {tag: [op]}, {"on": expected}, ()

    # pp. 107–111. Use an optical center on the corner.
    dist2 = x*x + (y-16)**2
    op = opcode(3, pack(">7d", .125, 0, 0, 0, 0, 0, 1))
    yield "vignette", rgb, {51009: [op]}, {"on": rgb*(1+.125*dist2/dist2.max())}, ()

    # PR #60. w'(r) for the radial part reaches 1e-5 at r^2 = .5
    # (or theta^2 = .5 for the fisheye). Exercise a reciprocal model too.
    image = ramp[:, :9]
    rect = Warp(1, ((.25001, -1/3, .2, 0, 1.e-6, 0),), (.25, .5))
    fish = Warp(2, ((.25001, -1/3, .2, 0),), (.25, .5))
    inv = Warp(14, ((.25001, 0, 3, -2)+(0,)*11+(8.e-7, 0, 0, 1),), (.25, .5), 1, True)
    for op in (rect, fish):
        yield f"warp-{op.kind}", image, {51022: [op.encode()]}, {
            "on": warp(image/65535, op)*65535}, ()
    yield "warp-fallback", image, {51022: [inv.encode(), fish.encode()]}, {
        "on": warp(image/65535, inv)*65535, "off": warp(image/65535, fish)*65535}, ()
    # At y=-.8 the Jacobian determinant attains its minimum at
    # r=(24-9*a)/28. For a=.0352 the fold lies between pixel centers.
    for a in (.0352, .0353):
        op = Warp(14, ((a, 3)+(0,)*13+(1, 0, 0, 1),), (.25, .5))
        r = (24-9*a)/28
        det = (a+6*r-4.8)*(a+3*r-1.6)-4*(r*r-.64)
        expected = warp(image/65535, op)*65535 if det > 0 else None
        yield f"warp-edge-{a}", image, {51022: [op.encode()]}, {"on": expected}, ()
        if det < 0:
            yield "warp-skip", image, {51022: [op._replace(optional=True).encode()]}, {"on": image}, ()


def verify(cli, adobe, folder):
    files = renders = rejected = failures = checked = sdk_checked = 0
    sdk_rejected = geometry_checked = 0
    peak = sdk_peak = geometry_peak = 0.
    for name, image, lists, expected, tags in cases():
        files += 1
        source = folder / f"{name}.dng"
        write(source, image, lists, [(254, "I", 1, 0, False), (274, "H", 1, 1, False),
                                     (50707, "B", 4, (1, 7, 1, 0), False), *tags])
        bayer = image.ndim == 2
        geometry = name.startswith("warp-") or name == "vignette"
        ref = expected["on"]
        sdk = subprocess.run([adobe, "-2" if bayer else "-3", source.with_suffix(""), source],
                             capture_output=True, text=True, timeout=15)
        # The SDK renders even the non-invertible curve. Check it against
        # the continuous determinant criterion instead of SDK acceptance.
        if ref is None and not geometry:
            sdk_rejected += 1
            if sdk.returncode != 106 or "File format is invalid" not in sdk.stderr + sdk.stdout:
                raise ValueError(f"{name}: expected SDK format error, got {sdk}")
        else:
            sdk.check_returncode()
            stage = tifffile.imread(source.with_suffix(".tif"))
            if stage.dtype.kind == "f":
                stage = stage.astype(float) * 65535
            if ref is not None:
                if stage.shape != ref.shape:
                    raise ValueError(f"{name}: SDK {stage.shape} vs expected {ref.shape}")
                error = np.abs(stage.astype(float) - ref).max()
                if name == "warp-skip":
                    print(f"SDK applied the optional folded warp, peak vs unwarped {error:.6f}")
                elif geometry:
                    geometry_checked += ref.size
                    geometry_peak = max(geometry_peak, error)
                else:
                    if not error <= .500001:
                        raise ValueError(f"{name}: SDK vs NumPy peak {error}")
                    sdk_checked += ref.size
                    sdk_peak = max(sdk_peak, error)

        for lens, target in expected.items():
            out = folder / f"{name}-{lens}.ppm"
            result = subprocess.run([cli, "develop", source, out, "--bits", "16", "--tone", "linear",
                                     "--stage", "sensor" if bayer else "demosaic", "--lens", lens],
                                    capture_output=True, text=True, timeout=15)
            if target is None:
                if result.returncode == 1 and not out.exists() and "DNG" in result.stderr:
                    rejected += 1
                else:
                    failures += 1
                    print(f"FAIL {name}: expected rejection, got {result.returncode} {result.stderr.strip()}")
                continue
            if result.returncode:
                failures += 1
                print(f"FAIL {name}-{lens}: {result.returncode} {result.stderr.strip()}")
                continue
            if bayer:
                target = target[4:-4, 4:-4, None]
            h, w = target.shape[:2]
            actual = read_ppm16(out, w, h)
            diff = np.abs(actual.astype(float) - target)
            renders += 1
            checked += actual.size
            peak = max(peak, diff.max())
            if not diff.max() <= .500001:
                failures += 1
                print(f"FAIL {name}-{lens}: {np.count_nonzero(diff > .500001)} channels, peak {diff.max()}")
    print(f"{files} DNGs, SDK {files-sdk_rejected} accepted (including two folded warps), "
          f"{sdk_rejected} rejected")
    print(f"SDK vs NumPy {sdk_checked} non-geometric samples, peak {sdk_peak:.6f}, "
          f"{geometry_checked} valid geometry samples, peak {geometry_peak:.6f}")
    print(f"CLI {renders} renders, {checked} RGB16 values, peak {peak:.6f}, "
          f"{rejected} expected rejections, {failures} failures")
    return failures


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--adobe", required=True, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as folder:
        raise SystemExit(int(verify(args.cli.resolve(), args.adobe.resolve(), Path(folder)) != 0))
