#!/usr/bin/env python3
"""Check staggered CFA geometry and four-plane color against synthetic DNGs.

Run: python3 tools/verify_multicolor.py --cli ./moondng
Uses the verify_render.py environment. No downloads or camera files needed.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
import tifffile

from render_reference import adapt, rgb_to_xyz, xyz
from verify_render import read_ppm16

# Plane order C, M, Y, G. The physical filter tile below is C Y / G M.
CM = np.array([[.10, .30, .40], [.40, .10, .50], [.66, .55, .04], [.03, .92, .05]])
AB = np.array([1.25, 1., .8, 1.])
CC = np.array([[.95, .04, 0, 0], [0, .86, 0, .14], [0, .05, .96, 0], [0, .10, 0, .90]])
RM = np.array([[1, .1, 0, .4], [0, 1, .04, .1], [0, .02, .95, .3]])
FM = np.array([[.13, .42, .35, .064212], [.26, .12, .32, .30], [.47, .29, .04, .025188]])


def srgb(planes, to_xyz, neutral, white=None):
    """Unbalanced camera values to linear sRGB, via a Bradford adaptation."""
    d65 = xyz(.3127, .3290)
    primaries = rgb_to_xyz(d65, (.64, .33), (.30, .60), (.15, .06))
    if white is None:
        white = to_xyz @ neutral
    matrix = np.linalg.solve(primaries, adapt(white, d65) @ to_xyz)
    return np.rint(np.clip(planes @ matrix.T, 0, 1) * 65535).astype(int)


def bayer(layout, order):
    # DNG 1.7.1 pp. 22, 26. The ActiveArea origin is (0, 0) here, so
    # one-based even rows/columns have odd array indices. GR/BG places R
    # and B on different parities. The two gradients distinguish both axes.
    y, x = np.indices((25, 29))
    row, col = (y % 2) / 2, (x % 2) / 2
    dy, dx = {1: (0, 0), 2: (col, 0), 3: (-col, 0), 4: (0, row), 5: (0, -row),
              6: (-row, -col), 7: (-row, col), 8: (row, -col), 9: (row, col)}[layout]

    def field(y, x):
        return np.stack([16500 + 90*x + 200*y, np.full(x.shape, 28000),
                         18500 - 124*x + 80*y], axis=-1)

    pattern = np.array([[1, 0], [2, 1]])
    sites = field(y + dy, x + dx)[y, x, pattern[y % 2, x % 2]]
    # Odd margins detect accidental use of TIFF or crop coordinates for phase.
    samples = np.pad(sites, ((1, 0), (3, 0))).astype("u2")
    neutral = np.array([.78, 1., .72])
    tags = {33421: ("H", (2, 2)), 33422: ("B", pattern), 50710: ("B", order),
            50711: ("H", layout), 50829: ("I", (1, 3, *samples.shape)),
            50719: ("I", (5, 5)), 50720: ("I", (19, 15)),
            50721: ("2i", np.eye(3)[order]), 50728: ("2I", neutral[order])}
    # Evaluate the continuous scene at the regular output centers. No
    # interpolation kernel or boundary extension is assumed by the oracle.
    target = field(y, x)[5:-5, 5:-5] / 65535
    return samples, tags, srgb(target, np.eye(3), neutral)


def four_plane(cfa=False, reduction=False, forward=False, custom=False):
    # DNG pp. 99-103. AB * CC * CM maps XYZ (1,1,1) exactly to the
    # all-ones neutral. The scene also varies outside this matrix's range,
    # so least squares, explicit reduction and forward mapping must differ.
    neutral = np.array([.82, .93, 1., .9]) if custom else np.ones(4)
    tags = {50721: ("2i", CM), 50723: ("2i", CC), 50727: ("2I", AB), 50728: ("2I", neutral)}
    calibration = np.diag(AB) @ CC
    to_camera = calibration @ CM
    if reduction:
        tags[50725] = ("2i", RM)
    white = None
    if forward:
        tags[50964] = ("2i", FM)
        inv = np.linalg.inv(calibration)
        to_xyz = FM @ np.diag(1 / (inv @ neutral)) @ inv
    elif reduction:
        to_xyz = np.linalg.solve(RM @ to_camera, RM)
        # The white balance xy comes from the least-squares inverse, even
        # when a separate reduction matrix is used on scene colors (p. 102).
        white = np.linalg.lstsq(to_camera, neutral, rcond=None)[0]
    else:
        to_xyz = np.linalg.pinv(to_camera)

    if cfa:
        tags.update({33421: ("H", (2, 2)), 33422: ("B", (3, 5, 1, 4)),
                     50710: ("B", (3, 4, 5, 1))})
        c, m, y, g = 24900, 27500, 26800, 26200
        samples = np.tile([[c, y], [g, m]], (8, 10))
        scene = np.broadcast_to([c, m, y, g], (*samples.shape, 4)) / 65535
    else:
        black = np.array([40, 124, 80, 92])
        levels = np.array([54000, 59000, 61200, 64400])
        tags.update({50714: ("I", black), 50717: ("I", levels)})
        # Vary each channel independently, including the fourth.
        scene = np.random.default_rng(50710).uniform(.37, .43, (13, 17, 4))
        samples = np.rint(scene * (levels - black) + black)
        samples[0, 0], samples[0, 1] = 0, 65535
        scene = np.clip((samples - black) / (levels - black), 0, 1)
    return samples.astype("u2"), tags, srgb(scene, to_xyz, neutral, white)


def write(path, samples, tags, planar=False):
    extra = [(254, "I", 1, 0, False), (274, "H", 1, 1, False), (50706, "B", 4, (1, 7, 1, 0), False),
             (50708, "s", 0, "moondng synthetic", False), (50778, "H", 1, 21, False)]
    for code, (kind, values) in tags.items():
        data = np.asarray(values).ravel()
        count = data.size
        if kind in ("2i", "2I"):
            data = np.column_stack([np.rint(data * 1e6), np.full(count, 1e6)]).astype(int).ravel()
        extra.append((code, kind, count, data.tolist(), False))
    multi = samples.ndim == 3
    linear = 33421 not in tags
    data = np.moveaxis(samples, -1, 0) if planar else samples
    photo = "minisblack" if multi else "cfa"
    if linear:
        photo = "rgb" if samples.shape[-1] == 3 else "separated"
    tifffile.imwrite(path, data, photometric=photo,
                     planarconfig=2 if planar else 1, rowsperstrip=7, metadata=None, extratags=extra)
    if multi:
        # tifffile only writes single-sample CFA. Restore DNG's interpretation.
        with tifffile.TiffFile(path, mode="r+") as tif:
            tif.pages[0].tags[262].overwrite(34892 if linear else 32803)


def write_dual(path):
    # Two distinct readings on a staggered RGBG/BGRG grid. Synthetic, with
    # the pattern and offsets of the S3 Pro, but separate ramps per reading.
    y, x = np.indices((96, 128))
    samples = np.stack((640 + x + 8*y, 9000 - 3*x - 10*y), axis=-1).astype("u2")
    black, white = np.array([64, 1024]), np.array([4095, 12000])
    tags = {33421: ("H", (2, 4)), 33422: ("B", (0, 1, 2, 1, 2, 1, 0, 1)),
            50711: ("H", 2), 50714: ("I", black), 50717: ("I", white),
            50721: ("2i", np.eye(3)), 50728: ("2I", np.ones(3))}
    write(path, samples, tags)
    return samples, (samples - black) / (white - black)


def check_readings(cli, path):
    samples, signal = write_dual(path)
    raw = path.with_suffix(".raw")
    subprocess.run([cli, "raw", path, raw], check=True)
    np.testing.assert_array_equal(np.fromfile(raw, "<u2"), samples.ravel())
    for i in range(2):
        ppm = path.with_suffix(f".{i}.ppm")
        subprocess.run([cli, "develop", path, ppm, "--sample", str(i), "--stage", "sensor",
                        "--tone", "linear", "--bits", "16"], check=True)
        target = np.repeat(signal[:, :, i, None], 3, axis=2) * 65535
        np.testing.assert_allclose(read_ppm16(ppm, 128, 96), target, rtol=0, atol=.500001)
    print(f"{path.name}: interleaved RAW and both separately normalized readings match")


def check(cli, path, samples, tags, expected, planar=False):
    write(path, samples, tags, planar)
    ppm = path.with_suffix(".ppm")
    cmd = [cli, "develop", path, ppm, "--stage", "srgb", "--tone", "linear", "--bits", "16"]
    if expected is None:
        result = subprocess.run(cmd, capture_output=True)
        if result.returncode != 1 or b"moondng:" not in result.stderr or ppm.exists():
            raise ValueError(f"{path.name}: expected clean refusal, got {result.returncode}")
        return
    raw = path.with_suffix(".raw")
    subprocess.run([cli, "raw", path, raw], check=True)
    if raw.read_bytes() != samples.astype("<u2").tobytes():
        raise ValueError(f"{path.name}: uncropped raw samples changed")
    subprocess.run(cmd, check=True)
    h, w = expected.shape[:2]
    actual = read_ppm16(ppm, w, h).astype(int)
    diff = np.abs(actual - expected)
    print(f"{path.name}: max_abs RGB16={diff.max()}")
    if diff.max() > 1:
        y, x, c = np.unravel_index(diff.argmax(), diff.shape)
        raise ValueError(f"{path.name}: x={x} y={y} channel={c}: "
                         f"got {actual[y, x, c]}, expected {expected[y, x, c]}")


def check_off_white(cli, path):
    # The forward matrix is invertible but maps balanced white to Y=1.05.
    samples = np.array([[[20000, 21000, 14000], [31000, 45000, 33000]],
                        [[8000, 9000, 11000], [46000, 29000, 25000]]], dtype="u2")
    write(path, samples, {50721: ("2i", np.eye(3)), 50728: ("2I", np.ones(3)),
                          50964: ("2i", np.diag([.964212, 1.05, .825188]))})
    ppm = path.with_suffix(".ppm")
    subprocess.run([cli, "develop", path, ppm, "--bits", "16"], check=True)
    # Complete RGB16 PPM from moondng 0.5.1, including the header.
    expected = b"P6\n2 2\n65535\n" + bytes.fromhex(
        "b3b6 b6ef 8fed 6da7 fe65 bfaf 6736 8a77 92b3 ffff b319 c35e")
    if ppm.read_bytes() != expected:
        raise ValueError(f"{path.name}: invertible ForwardMatrix rendering changed since 0.5.1")


def check_display_white(cli, path):
    # With four coordinates the recorded neutral need not be exactly in
    # the range of XYZtoCamera. At saturation the projected white (not
    # the raw four-vector) must reach all three display channels at once.
    for tone in ("natural", "clip"):
        ppm = path.with_suffix(f".{tone}.ppm")
        subprocess.run([cli, "develop", path, ppm, "--tone", tone, "--bits", "16"], check=True)
        white = read_ppm16(ppm, 17, 13)[0, 1]
        np.testing.assert_array_equal(white, [65535] * 3, err_msg=f"{path.name} {tone}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--output", type=Path, help="keep valid DNGs for verify_backends.mjs")
    args = parser.parse_args()
    cli = args.cli.resolve()
    with tempfile.TemporaryDirectory() as folder:
        keep = []

        def run(name, case, planar=False):
            path = Path(folder) / f"sensor-{name}.dng"
            check(cli, path, *case, planar)
            keep.append(path)
            return path

        for layout in range(1, 10):
            run(f"layout-{layout}", bayer(layout, [0, 1, 2]))
        run("planes-GBR", bayer(1, [1, 2, 0]))
        samples, tags, expected = four_plane(cfa=True)
        cygm = run("CYGM", (samples, tags, expected))
        # A 3x3 matrix cannot describe four planes. Ignore just the optional tag.
        for field, tag, matrix in [("ReductionMatrix1", 50725, RM), ("ForwardMatrix1", 50964, FM)]:
            short = tags | {tag: ("2i", matrix[:, :3])}
            path = run(f"short-{field}", (samples, short, expected))
            report = subprocess.run([cli, "check", path], capture_output=True)
            issues = json.loads(report.stdout)["issues"]
            if report.returncode != 1 or [i["field"] for i in issues] != [field]:
                raise ValueError(f"{path.name}: expected one {field} warning, got {issues}")
            if path.with_suffix(".ppm").read_bytes() != cygm.with_suffix(".ppm").read_bytes():
                raise ValueError(f"{path.name}: ignoring {field} changed RGB16")
        run("linear-pinv", four_plane())
        run("linear-wb", four_plane(custom=True))
        run("linear-forward-wb", four_plane(forward=True, custom=True))
        run("linear-reduction-wb", four_plane(reduction=True, custom=True))
        check_display_white(cli, keep[-1])
        run("linear-reduction", four_plane(reduction=True), planar=True)
        run("linear-forward", four_plane(reduction=True, forward=True))
        check_off_white(cli, Path(folder) / "off-white.dng")
        dual = Path(folder) / "sensor-dual.dng"
        check_readings(cli, dual)
        keep.append(dual)
        for source, count in [(dual, 2), (Path(folder) / "sensor-linear-pinv.dng", 1)]:
            out = Path(folder) / "bad-sample.png"
            result = subprocess.run([cli, "develop", source, out, "--sample", str(count)], capture_output=True)
            bounds = f"[0, {count - 1}]"
            if (result.returncode != 2 or b"moondng: --sample" not in result.stderr or
                    bounds.encode() not in result.stderr or result.stdout or out.exists()):
                raise ValueError(f"{source.name}: expected --sample range {bounds} and exit 2, "
                                 f"got {result.returncode}: {result.stderr!r}")

        invalid = {
            "layout-10": {50711: ("H", 10)},
            "duplicate-color": {50710: ("B", (3, 4, 4, 1))},
            "undeclared-color": {33422: ("B", (3, 5, 6, 4))},
            "short-color": {50721: ("2i", CM[:3])},
            "singular-forward": {50964: ("2i", FM[[0, 1, 1]])},
            "singular-color": {50721: ("2i", CM[:, [0, 1, 1]])},
            "singular-reduction": {50725: ("2i", RM[[0, 1, 1]])},
        }
        for name, override in invalid.items():
            check(cli, Path(folder) / f"{name}.dng", samples, tags | override, None)
        print(f"{len(invalid)} malformed DNGs rejected without output")
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            for path in keep:
                with (args.output / path.name).open("xb") as out:
                    out.write(path.read_bytes())


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
