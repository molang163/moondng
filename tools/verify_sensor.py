#!/usr/bin/env python3
"""Check synthetic Bayer, RGB and monochrome DNGs with NumPy. No downloads.

Use the Python dependencies of verify_render.py.
Run: python3 tools/verify_sensor.py --cli ./moondng
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
import tifffile

from render_reference import camera, camera_strip
from verify_render import compare_strip, natural, read_ppm16, render


def rational(values, denominator):
    a = np.asarray(values).ravel()
    return np.column_stack((a * denominator, np.full(a.size, denominator))).astype(int).ravel().tolist()


def fixture(path, kind, scaled=False, fractional=False):
    """DNG 1.7.1 pp. 27-31, 99. Work in ActiveArea coordinates throughout."""
    planes = 3 if kind == "rgb" else 1
    y, x = np.indices((17, 23))
    phase = np.arange(12).reshape(3, 4, 1)
    base = 200.25 + 100 * np.arange(planes) + 8 * ((phase + [0, 6, 1][:planes]) % 12)
    dx = 7*(x[0] % 7 - 3) + .25
    dy = 11*(y[:, 0] % 5 - 2) + .5
    # Peaks lie outside the crop and do not coincide with the largest base.
    dx[-1], dy[0] = 150.25, 200.5
    if not scaled:
        dx[8] -= .5  # Preserve a fractional black level through normalization.
    black = base[y % 3, x % 4] + dx[None, :, None] + dy[:, None, None]
    white = np.array([4095, 5100, 6200][:planes])
    if scaled:
        # Two directional ramps and one constant channel after subtraction.
        codes = black + np.stack((80*x, 120*y, np.full_like(x, 1500)), axis=-1)
    else:
        codes = np.random.default_rng(50715).integers(0, white + 500, black.shape)
    signal = np.clip((codes - black) / (white - black.max(axis=(0, 1))), 0, 1)
    stored = np.pad(codes.astype("u2"), ((3, 2), (5, 1), (0, 0)), constant_values=65535)
    tags = [
        (274, "H", 1, 6, False), (50706, "B", 4, (1, 7, 1, 0), False),
        (50708, "s", 0, f"moondng {kind}", False),
        (50829, "I", 4, (3, 5, 20, 28), False),
        (50719, "H", 2, (3, 3), False), (50720, "H", 2, (16, 12), False),
        (50713, "H", 2, (3, 4), False), (50714, "2I", base.size, rational(base, 4), False),
        (50715, "2i", dx.size, rational(dx, 4), False),
        (50716, "2i", dy.size, rational(dy, 2), False),
        (50717, "I", planes, white.tolist(), False),
    ]
    if fractional:
        tags = [t for t in tags if t[0] not in [50719, 50720]]
        tags += [(50719, "2I", 2, (13, 4, 25, 8), False),
                 (50720, "2I", 2, (31, 2, 47, 4), False)]
    if kind == "cfa":
        tags += [(33421, "H", 2, (2, 2), False), (33422, "B", 4, (0, 1, 1, 2), False)]
    if kind != "mono":
        tags += [(50721, "2i", 9, rational(np.eye(3), 1), False),
                 (50778, "H", 1, 21, False), (50728, "2I", 3, (3, 4, 1, 1, 4, 5), False)]
    if scaled:
        tags += [(50718, "2I", 2, (3, 2, 2, 3), False), (50780, "2I", 1, (3, 2), False)]
    # Write RGB first so tifffile does not mark two LinearRaw channels as extras.
    tifffile.imwrite(path, stored.squeeze(), photometric="minisblack" if kind == "mono" else kind,
                     subfiletype=0, metadata=None, extratags=tags)
    if kind != "cfa":
        with tifffile.TiffFile(path, mode="r+") as tif:
            tif.pages[0].tags[262].overwrite(34892)
    return stored, signal


def check(cli, folder, kind):
    path = folder / f"{kind}.dng"
    stored, signal = fixture(path, kind)
    out = path.with_suffix(".raw")
    subprocess.run([cli, "raw", path, out], check=True)
    np.testing.assert_array_equal(np.fromfile(out, "<u2"), stored.ravel())
    sensor = signal[3:15, 3:19]
    if kind == "cfa":
        cfa = np.array([[0, 1], [1, 2]])
        rgb = camera_strip(signal[..., 0], cfa, None, None, [], 3, 15, 3, 19)[0]
    else:
        rgb = np.broadcast_to(sensor, (12, 16, 3))
    balanced = srgb = display = rgb
    if kind != "mono":
        with tifffile.TiffFile(path) as tif:
            gains, transform = camera(tif.pages[0].tags)
        balanced = rgb * gains
        srgb = transform(balanced)
        display = transform(np.minimum(balanced, 1))
    stages = dict(sensor=sensor, demosaic=rgb, balanced=balanced, srgb=srgb, default=natural(display))
    outputs = render(cli, path, folder, 16, 12, 6, False, False)
    worst = dict.fromkeys(stages, 0.)
    compare_strip(outputs, stages, worst, 3, 3, 3)
    print(f"{kind}: raw matches, peak |code-ideal| {max(worst.values()):.6f}")


def resample_ramp(row, start, extent, count):
    """Integrate the piecewise-constant signal or interpolate at output centers."""
    edges = np.linspace(start, start + extent, count + 1)
    if extent >= count:
        integral = np.interp(edges, np.arange(len(row)+1), np.r_[0., row.cumsum()])
        return np.diff(integral) / np.diff(edges)
    centers = (edges[1:] + edges[:-1]) * .5
    sites = np.arange(int(start), int(np.ceil(start + extent)))
    return np.interp(centers, sites + .5, row[sites])


def check_scale(cli, folder, fractional):
    path = folder / ("subpixel.dng" if fractional else "scale.dng")
    _, signal = fixture(path, "rgb", scaled=True, fractional=fractional)
    # Scale by (3/2, 2/3), optionally multiply by 3/2, then rotate CW.
    if fractional:
        x, y, width, height = 3.25, 3.125, 15.5, 11.75
        sizes = [(8, 23), (12, 35)]
    else:
        x, y, width, height = 3, 3, 16, 12
        sizes = [(8, 24), (12, 36)]
    for (w, h), flags in zip(sizes, [[], ["--best-quality"]]):
        ppm = folder / f"{path.stem}-{h}.ppm"
        subprocess.run([cli, "develop", path, ppm, "--stage", "sensor", "--tone", "linear",
                        "--bits", "16", *flags], check=True)
        rgb = read_ppm16(ppm, w, h)
        target = np.empty((h, w, 3))
        target[..., 0] = resample_ramp(signal[0, :, 0], x, width, h)[:, None]
        target[..., 1] = resample_ramp(signal[:, 0, 1], y, height, w)[None, ::-1]
        target[..., 2] = signal[0, 0, 2]
        np.testing.assert_allclose(rgb, target * 65535, rtol=0, atol=.500001)
        print(f"{ppm.name}: {w}x{h}, all three planes within half a code")


def check_undefined_delta(cli, folder):
    """Recover individual undefined row corrections, but report the damaged tag."""
    source = folder / "scale.dng"
    with tifffile.TiffFile(source) as tif:
        dy = tif.pages[0].tags[50716].value
    # Keep the all-bad case and exercise a partial repair inside the crop.
    for name, values, expected in [
        ("all", (1, 0) * 17, (0, 1) * 17),
        ("mixed", dy[:8] + (0, 0, 1, 0) + dy[12:], dy[:8] + (0, 1, 0, 1) + dy[12:]),
    ]:
        for label, delta in [("undefined", values), ("zero", expected)]:
            path = folder / f"{name}-{label}.dng"
            path.write_bytes(source.read_bytes())
            with tifffile.TiffFile(path, mode="r+") as tif:
                tif.pages[0].tags[50716].overwrite(delta)
            report = subprocess.run([cli, "check", path], capture_output=True)
            if not report.stdout:
                raise ValueError(f"{path.name}: check returned no report: {report.stderr!r}")
            issues = json.loads(report.stdout)["issues"]
            fields = [issue["field"] for issue in issues]
            if label == "undefined":
                if (report.returncode != 1 or fields != ["BlackLevelDeltaV"]
                        or "zero denominator" not in issues[0]["message"]):
                    raise ValueError(f"{path.name}: missing row correction warning: {issues}")
            elif report.returncode != 0 or issues:
                raise ValueError(f"{path.name}: unexpected check failure: {issues}")
            subprocess.run([cli, "raw", path, path.with_suffix(".raw")], check=True)
            subprocess.run([cli, "develop", path, path.with_suffix(".ppm"), "--stage", "sensor",
                            "--tone", "linear", "--bits", "16", "--best-quality"], check=True)
        for suffix in ("raw", "ppm"):
            actual = folder / f"{name}-undefined.{suffix}"
            if actual.read_bytes() != (folder / f"{name}-zero.{suffix}").read_bytes():
                raise ValueError(f"{name}: recovered {suffix} differs from explicit zero corrections")
    print("undefined row corrections reported once and recovered as zero")


def check_invalid(cli, folder):
    source = folder / "scale.dng"
    path = folder / "invalid.dng"
    # A red white level of 567 equals the actual peak, above every base entry.
    for tag, value in [(50713, (3, 3)), (50715, (1, 2)), (50716, (1, 2)),
                       (50717, (567, 5100, 6200)), (50718, (0, 1, 1, 1)), (50780, (0, 1)),
                       (50718, (1000000, 1, 1, 1)), (50780, (1, 1000))]:
        path.write_bytes(source.read_bytes())
        with tifffile.TiffFile(path, mode="r+") as tif:
            tif.pages[0].tags[tag].overwrite(value)
        out = path.with_suffix(".ppm")
        result = subprocess.run([cli, "develop", path, out, "--best-quality"], capture_output=True)
        if result.returncode != 1 or b"moondng:" not in result.stderr or out.exists():
            raise ValueError(f"invalid tag {tag} not rejected cleanly: {result.stderr!r}")
    print("invalid level and scale tags rejected")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--output", type=Path, help="keep readable DNGs for verify_backends.mjs")
    args = parser.parse_args()
    cli = args.cli.resolve()
    with tempfile.TemporaryDirectory() as folder:
        for kind in ("cfa", "rgb", "mono"):
            sub = Path(folder) / kind
            sub.mkdir()
            check(cli, sub, kind)
        for fractional in (False, True):
            check_scale(cli, Path(folder), fractional)
        check_undefined_delta(cli, Path(folder))
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            for path in Path(folder).rglob("*.dng"):
                with (args.output / path.name).open("xb") as out:
                    out.write(path.read_bytes())
        check_invalid(cli, Path(folder))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
