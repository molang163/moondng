#!/usr/bin/env python3
"""Compare synthetic LinearRaw profiles to independent NumPy calculations.

Run: python3 tools/verify_profile_math.py --cli ./moondng
Uses the verify_render.py environment. No downloads or camera files needed.
"""
import argparse
import colorsys
from pathlib import Path
import shutil
from struct import pack
import subprocess
import sys
import tempfile

import numpy as np
import tifffile

from render_reference import adapt, hue_sat_map, locus, rgb_to_xyz, srgb_encode, xyz
from verify_multicolor import CM, RM, write as write_four
from verify_render import compare_strip, read_ppm16
from verify_sensor import rational


D65, D50 = xyz(.3127, .329), xyz(.34567, .35850)
SRGB = rgb_to_xyz(D65, (.64, .33), (.30, .60), (.15, .06))
RIMM = rgb_to_xyz(D50, (.7347, .2653), (.1596, .8404), (.0366, .0001))
TO_SRGB = np.linalg.solve(SRGB, adapt(D50, D65) @ RIMM)


def check_pfm(out, expected):
    h, w = expected.shape[:2]
    with out.open("rb") as stream:
        if (stream.readline().strip() != b"PF" or stream.readline().strip() != f"{w} {h}".encode()
                or float(stream.readline()) != -1):
            raise ValueError(f"{out.name}: expected {w}x{h} little-endian RGB PFM")
        actual = np.frombuffer(stream.read(), "<f4").reshape(h, w, 3)[::-1]
    np.testing.assert_allclose(actual, expected, rtol=2e-7, atol=1e-7, equal_nan=False, err_msg=out.name)
    print(f"{out.stem}: max abs linear RGB error {np.abs(actual - expected).max():.3g}")


def render(cli, path, name, expected, *options, pfm=False):
    out = path.with_name(name + (".pfm" if pfm else ".ppm"))
    args = [] if pfm else ["--bits", "16"]
    subprocess.run([cli, "develop", path, out, "--tone", "linear", *args, *options], check=True)
    if pfm:
        check_pfm(out, expected)
    else:
        h, w = expected.shape[:2]
        actual = read_ppm16(out, w, h)
        worst = {name: 0.}
        compare_strip({name: actual}, {name: expected}, worst, 0, 0, 0)
        print(f"{name}: max |code-ideal| {worst[name]:.6f}")


def check_reduction(cli, folder):
    # DNG pp. 100–102. Mix both pairs at an interior CCT before inverting.
    # The fourth reading varies independently so the two projections differ.
    kelvin = 4300
    weight = (1/kelvin - 1/6500) / (1/2856 - 1/6500)
    u, v = locus(kelvin)
    white = xyz(*(np.array([3*u, 2*v]) / (2*u - 8*v + 4)))
    cm2 = CM * [.8, 1.05, 1.2]
    rm2 = RM.copy()
    rm2[:, 3] = [.05, .6, .12]
    matrix = (1-weight)*CM + weight*cm2
    reduction = (1-weight)*RM + weight*rm2
    white /= (matrix @ white).max()
    samples = np.random.default_rng(50725).integers(17000, 32000, (9, 13, 4), dtype="u2")
    tags = {50779: ("H", 17), 50721: ("2i", CM), 50722: ("2i", cm2), 50728: ("2I", np.ones(4))}
    for name, inverse in [("pinv", np.linalg.pinv(matrix)),
                          ("reduction", np.linalg.solve(reduction @ matrix, reduction))]:
        if name == "reduction":
            tags.update({50725: ("2i", RM), 50726: ("2i", rm2)})
        path = folder / f"{name}.dng"
        write_four(path, samples, tags)
        expected = samples / 65535 @ np.linalg.solve(SRGB, adapt(white, D65) @ inverse).T
        render(cli, path, name, expected, "--temperature", str(kelvin))


def write_rgb(path, extra, hdr=False, triple=False, bright=False, pixels=None):
    # Nearly ProPhoto primaries. Account for the rational ForwardMatrix's
    # actual white point and keep the reference independent of the CLI.
    scale = 2**20
    fm = np.rint(RIMM * scale) / scale
    cm = np.rint(np.linalg.inv(RIMM) * scale) / scale
    forward, color = rational(fm, scale), rational(cm, scale)
    tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50708, "s", 0, "Profile math", False),
            (50778, "H", 1, 21, False), (50721, "2i", 9, color, False), (50964, "2i", 9, forward, False)]
    if triple:
        # Third white is exactly D50. No assumptions about the reader's
        # interpolation scheme between three distinct calibration lights.
        tags += [(50729, "2I", 2, (34567, 100000, 35850, 100000), False),
                 (50779, "H", 1, 17, False), (52529, "H", 1, 23, False),
                 (50722, "2i", 9, color, False), (52531, "2i", 9, color, False),
                 (50965, "2i", 9, forward, False), (52532, "2i", 9, forward, False)]
        neutral = cm @ D50
        neutral /= neutral.max()
    else:
        neutral = np.array([.05, 1., .25]) if hdr or bright else np.ones(3)
        tags.append((50728, "2I", 3, rational(neutral, 100), False))
    if hdr:
        tags.append((52551, 7, 8, pack("<HHf", 1, 1, 32.), False))
    if pixels is None:
        pixels = np.random.default_rng(52551).integers(100, 65536, (11, 17, 3), dtype="u2")
        pixels[0, :4] = [[0, 0, 0], [2, 35, 7], [1200, 42000, 6000], [65535, 42000, 7000]]
    tifffile.imwrite(path, pixels, byteorder="<", photometric="rgb", subfiletype=0,
                     metadata=None, extratags=tags + extra)
    with tifffile.TiffFile(path, mode="r+") as tif:
        tif.pages[0].tags[262].overwrite(34892)
    return pixels / 65535 / neutral @ np.linalg.solve(RIMM, adapt(fm.sum(1), D50) @ fm).T


def interpolate(grid, *coordinates):
    """Tensor product of linear basis functions on a small regular grid."""
    def basis(x, n):
        return np.maximum(1 - abs(x.clip(0, n-1)[..., None] - np.arange(n)), 0)

    weights = [basis(x, n) for x, n in zip(coordinates, grid.shape)]
    return np.einsum("...i,...j,...k,ijkc->...c", *weights, grid)


def check_gain(cli, folder):
    # DNG pp. 71–73, 86–88. Include conflicting v1 gains and nonzero EV.
    weights = np.array([.125, .25, .0625, .1875, .375])
    header = pack("<2I4dI5f", 2, 3, .7, .4, .15, .1, 7, *weights)
    grid = np.random.default_rng(52544).random((2, 3, 7))
    old = header + np.full(grid.shape, .25, "<f4").tobytes()
    for kind, dtype in enumerate(("u1", "<u2", "<f2", "<f4")):
        gamma = (.25, 4., .75, 1.)[kind]
        low, high = .375, 1.625
        if kind < 2:
            maximum = np.iinfo(dtype).max
            stored = np.rint(grid * maximum).astype(dtype)
        else:
            stored = (low + grid * (high-low)).astype(dtype)
        payload = header + pack("<I3f", kind, gamma, low, high) + stored.tobytes()
        name = f"gain2-{dtype[-2:]}"
        path = folder / f"{name}.dng"
        rgb = np.sqrt(2) * write_rgb(path, [(50730, "2i", 1, (1, 2), False),
                                            (52525, 7, len(old), old, False),
                                            (52544, 7, len(payload), payload, False)])
        h, w = rgb.shape[:2]
        y, x = np.indices((h, w))
        inputs = np.dstack((rgb, rgb.min(-1), rgb.max(-1))) @ weights
        gain = interpolate(stored[..., None].astype(float), ((y+.5)/h-.15)/.7, ((x+.5)/w-.1)/.4,
                           inputs.clip(0, 1)**gamma * grid.shape[2])
        if kind < 2:
            gain = low + gain / maximum * (high-low)
        render(cli, path, name, (rgb * gain) @ TO_SRGB.T)
        if kind == 0:
            render(cli, path, "gain-off", rgb @ TO_SRGB.T, "--profile-gain", "off")


def encode(x):
    return x * (256+x) / (256*(1+x))


def decode(x):
    return 16 * (8*x - 8 + np.sqrt(64*x**2 - 127*x + 64))


def hdr_table(rgb, table, encoding):
    # DNG pp. 63–65, 94–95, 103. Only the lookup index saturates at V=1.
    levels, hues, sats, _ = table.shape
    data = encode(rgb) if levels > 1 else rgb
    hsv = np.apply_along_axis(lambda p: colorsys.rgb_to_hsv(*p), -1, data)
    h, s, v = np.moveaxis(hsv, -1, 0)
    if levels > 1 and encoding:
        v = srgb_encode(v)
    wrapped = np.concatenate([table, table[:, :1]], axis=1)
    correction = interpolate(wrapped, v*(levels-1), h*hues, s*(sats-1))
    shift, saturation, value = np.moveaxis(correction, -1, 0)
    v = v * value
    if levels > 1 and encoding:
        v = np.where(v <= .04045, v/12.92, ((v+.055)/1.055)**2.4)
    mapped = np.dstack(((h+shift/360) % 1, np.minimum(1, s*saturation), v))
    rgb = np.apply_along_axis(lambda p: colorsys.hsv_to_rgb(*p), -1, mapped)
    return decode(rgb) if levels > 1 else rgb


def check_tables(cli, folder):
    rng = np.random.default_rng(50938)
    for look in (False, True):
        dims, data, enc = (50981, 50982, 51108) if look else (50937, 50938, 51107)
        for levels, encoding in [(1, 1), (3, 0), (3, 1)]:
            name = f"hdr-{'look' if look else 'hsm'}-{levels}-{encoding}"
            path = folder / f"{name}.dng"
            table = rng.uniform([-25, .7, .85], [25, 1.2, 1.1], (levels, 5, 4, 3)).astype("f4")
            table[:, :, 0, 2] = 1.
            tags = [(dims, "I", 3, (5, 4, levels), False), (enc, "I", 1, encoding, False),
                    (data, "f", table.size, table.ravel(), False)]
            rgb = write_rgb(path, tags, hdr=True)
            target = hdr_table(rgb, table, encoding) @ TO_SRGB.T
            options = ["--look", "on"] if look else []
            render(cli, path, name, target, *options, pfm=True)
            if look:
                # Positive exposure drives highlights out of the SDR range.
                # Index at the endpoint but clip V only after applying the scale.
                sdr_path = folder / f"sdr-look-{levels}-{encoding}.dng"
                exposed = 2 * write_rgb(sdr_path, tags)
                mapped = hue_sat_map(exposed, table, encoding, preserve_ratios=True)
                render(cli, sdr_path, sdr_path.stem, mapped @ TO_SRGB.T,
                       "--look", "on", "--exposure", "1", pfm=True)
            else:
                # Calibration precedes exposure. Use white balance to push
                # these colours past unity before a standalone HueSatMap.
                sdr_path = folder / f"sdr-hsm-{levels}-{encoding}.dng"
                bright = write_rgb(sdr_path, tags, bright=True)
                for enabled in (False, True):
                    mapped = hue_sat_map(bright, table, encoding, preserve_ratios=enabled)
                    mode = "on" if enabled else "off"
                    render(cli, sdr_path, f"{sdr_path.stem}-{mode}", mapped @ TO_SRGB.T,
                           "--look", mode, pfm=True)
            if look and levels == 1:
                render(cli, path, "look-default", rgb @ TO_SRGB.T, pfm=True)


def check_triple(cli, folder):
    path = folder / "triple.dng"
    tables = np.array([[[[0, 1, 1], [angle, .85, 1.05]]] for angle in (20, -30, 45)], dtype="f4")
    tags = [(50937, "I", 3, (1, 2, 1), False)]
    tags += [(code, "f", 6, table.ravel(), False) for code, table in zip((50938, 50939, 52537), tables)]
    rgb = write_rgb(path, tags, triple=True)
    target = hue_sat_map(rgb, tables[2].reshape(1, 1, 2, 3), 0) @ TO_SRGB.T
    render(cli, path, "hsm-third-white", target)


def check_curve(cli, folder):
    # Three exact, nonuniform knots. The natural spline has one unknown
    # second derivative, 3*(1 - .75)/.625 = 1.2 at x=.25.
    path = folder / "curve.dng"
    knots = (0., 0., .25, .1875, .625, .5625)
    rgb = write_rgb(path, [(50940, "f", 6, knots, False)], hdr=True)

    def spline(t):
        first = .75*t + .2*t*(t*t - .25**2)/.25
        u = .625 - t
        second = .5625 - u + .2*u*(u*u - .375**2)/.375
        # Match the final tangent (1.075), not the last secant (1).
        return np.where(t < .25, first, np.where(t < .625, second, .5625 - 1.075*u))

    encoded = encode(rgb)
    lo, hi = encoded.min(-1, keepdims=True), encoded.max(-1, keepdims=True)
    fraction = np.divide(encoded-lo, hi-lo, out=np.zeros_like(encoded), where=hi > lo)
    target = decode((1-fraction)*spline(lo) + fraction*spline(hi)) @ TO_SRGB.T
    render(cli, path, "curve-default", rgb @ TO_SRGB.T, pfm=True)
    render(cli, path, "hdr-curve", target, "--look", "on", pfm=True)


def measure_baseline(sdk, path, pixels, target, gain):
    # Independent observation in the same primaries. Undo ProPhoto RGB gamma
    # and fit a line plus a smooth quadratic with an unknown starting point.
    result = subprocess.run([sdk, "-cs3", "-16", "-tif", path.with_suffix(""), path],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    image = path.with_suffix(".tif")
    if result.returncode or not image.is_file():
        raise ValueError(f"dng_validate failed on {path.name}: {result.stdout}")
    observed = (tifffile.imread(image) / 65535) ** 1.8
    np.testing.assert_allclose(observed, target, rtol=0, atol=.0004, equal_nan=False)
    if gain == 1:
        return
    x, y = pixels[1, :, 1] / 65535, observed[1, :, 1]

    def fit(pivot):
        basis = np.stack([x, np.maximum(0, x-pivot)**2], axis=1)
        coef = np.linalg.lstsq(basis, y, rcond=None)[0]
        return np.mean((basis @ coef - y)**2), pivot, coef[0]

    error, pivot, slope = min(fit(t) for t in np.arange(.04, .76, .0005))
    print(f"  Adobe ramp: bend {pivot:.4f}, slope {slope:.6f}, RMS {np.sqrt(error):.3g}")
    if abs(pivot-.25) > .0005 or abs(slope-gain) > .0001 or error > 1e-10:
        raise ValueError("unexpected negative exposure curve in the SDK render")


def check_baseline(cli, folder, sdk):
    # A 2049-step ramp, plus colors with distinct middle channels. Suppress
    # the SDK's own contrast curve and automatic black point in this fixture.
    values = np.tile(np.linspace(0, 1, 2049)[None, :, None], (12, 1, 3))
    values[0, :7] = [[.9, .6, .3], [.5, .3, .15], [.7, .45, .1], [1, .4, .03],
                     [.8, .3, .1], [.99, .52, .51], [.32, .31, .22]]
    pixels = np.rint(65535 * values).astype("u2")
    for i, (ev, offset) in enumerate([(0, 0), (-1, 0), (-.25, 0), (-1.7, 0),
                                      (0, -.5), (-1, .25), (.5, -1)]):
        path = folder / f"baseline-{i}.dng"
        tags = [(50707, "B", 4, (1, 4, 0, 0), False),
                (50730, "2i", 1, (round(ev*100), 100), False),
                (51109, "2i", 1, (round(offset*100), 100), False),
                (50940, "f", 4, (0., 0., 1., 1.), False), (51110, "I", 1, 1, False)]
        rgb = write_rgb(path, tags, pixels=pixels).clip(0, 1)
        gain = 2**(ev + offset)
        # Preserve the middle channel's position between the two endpoints.
        # Compute the lift separately from the linear contribution.
        lo, hi = rgb.min(-1, keepdims=True), rgb.max(-1, keepdims=True)
        f = np.divide(rgb-lo, hi-lo, out=np.zeros_like(rgb), where=hi > lo)
        a, b = (np.maximum(0, 4*v-1)**2 / 9 for v in (lo, hi))
        target = gain*rgb + (1-gain)*((1-f)*a + f*b)
        out = path.with_suffix(".ppm")
        subprocess.run([cli, "develop", path, out, "--bits", "16"], check=True)
        expected = srgb_encode((target @ TO_SRGB.T).clip(0, 1))
        actual = read_ppm16(out, pixels.shape[1], pixels.shape[0])
        worst = {"ramp": 0.}
        compare_strip({"ramp": actual}, {"ramp": expected}, worst, 0, 0, 0)
        print(f"EV {ev} offset {offset}: max |code-ideal| {worst['ramp']:.6f}")
        if sdk:
            measure_baseline(sdk, path, pixels, target, gain)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--dng-validate", type=Path, help="also measure the DNG SDK 1.7.1 ramp")
    parser.add_argument("--output", type=Path, help="keep synthetic DNGs for verify_backends.mjs")
    args = parser.parse_args()
    cli = args.cli.resolve()
    with tempfile.TemporaryDirectory() as folder:
        for check in (check_gain, check_reduction, check_triple, check_tables, check_curve):
            check(cli, Path(folder))
        check_baseline(cli, Path(folder), args.dng_validate and args.dng_validate.resolve())
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            for path in Path(folder).glob("*.dng"):
                shutil.copyfile(path, args.output / path.name)


if __name__ == "__main__":
    try:
        main()
    except (AssertionError, OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
