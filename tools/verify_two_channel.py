#!/usr/bin/env python3
"""Verify two-channel LinearRaw and two-color CFA with NumPy and imagecodecs.

Run: python3 tools/verify_two_channel.py --cli ./moondng
"""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

import imagecodecs as ic
import numpy as np
import tifffile

from render_reference import adapt, locus, srgb_encode, xyz
from verify_profile_math import D65, SRGB, render
from verify_render import read_ppm16

CM = np.array([[.6, .35, .05], [.1, .32, .58]])
CC = np.array([[.92, .08], [.12, .88]])
AB = np.array([1.25, .9])
FM = np.array([[.63, .3342], [.42, .58], [.15, .6749]])
NEUTRAL = np.array([1., .8])
CAL = np.diag(AB) @ CC
M = CAL @ CM


def rationals(code, values):
    a = np.asarray(values).ravel()
    data = np.column_stack((np.rint(a * 10000), np.full(a.size, 10000))).astype(int)
    return code, "2I" if code in (50727, 50728, 50729) else "2i", a.size, data.ravel().tolist(), False


def write(path, samples, *, planar=False, compression=1, forward=False, white=None, cm=CM):
    cfa = samples.ndim == 2
    tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50708, "s", 0, "Two planes", False),
            (274, "H", 1, 1, False), (50778, "H", 1, 21, False), rationals(50721, cm),
            rationals(50723, CC), rationals(50727, AB),
            rationals(50728, NEUTRAL) if white is None else rationals(50729, white)]
    if forward:
        tags.append(rationals(50964, FM))
    if cfa:
        # Reverse the physical codes relative to their order in the tile.
        tags.extend([(33421, "H", 2, (2, 2), False), (33422, "B", 4, (3, 5, 5, 3), False),
                     (50710, "B", 2, (5, 3), False)])
    data = np.moveaxis(samples, -1, 0) if planar else samples
    options = {}
    expected = samples
    if compression in (7, 34892):
        # DNG p. 21 permits SOF3 segments with the same total sample count.
        if compression == 7:
            chunks = [ic.ljpeg_encode(samples.reshape(len(samples), -1), bitspersample=16)]
        elif not planar:
            chunks = [ic.jpeg8_encode(samples, level=91)]
            expected = ic.jpeg8_decode(chunks[0])
        else:
            chunks = [ic.jpeg8_encode(np.ascontiguousarray(plane), level=91) for plane in data]
            expected = np.stack([ic.jpeg8_decode(chunk) for chunk in chunks], axis=-1)
        options = dict(shape=data.shape, dtype=data.dtype, tile=(16, 16))
        data = iter(chunks)
    elif compression == 8:
        options = dict(predictor=3 if samples.dtype.kind == "f" else 2, rowsperstrip=7)
    # tifffile defaults to one LinearRaw channel plus TIFF ExtraSamples.
    counts = tifffile.TIFF.PHOTOMETRIC_SAMPLES
    original = counts[34892]
    try:
        counts[34892] = 2
        tifffile.imwrite(path, data, photometric=32803 if cfa else 34892, metadata=None,
                         compression=compression, planarconfig=2 if planar else 1, extratags=tags, **options)
    finally:
        counts[34892] = original
    if compression == 7:
        with tifffile.TiffFile(path, mode="r+") as tif:
            tif.pages[0].tags[258].overwrite((16, 16))
    return expected


def check_raw(cli, path, samples):
    info = json.loads(subprocess.check_output([cli, "info", path]))
    if info["color_planes"] != 2 or info["samples_per_pixel"] != (2 if samples.ndim == 3 else 1):
        raise ValueError(f"{path.name}: incorrect plane count")
    raw = path.with_suffix(".raw")
    subprocess.run([cli, "raw", path, raw], check=True)
    dtype = "<f4" if samples.dtype.kind == "f" else "<u4" if samples.itemsize > 2 else "<u2"
    if raw.read_bytes() != samples.astype(dtype).tobytes():
        raise ValueError(f"{path.name}: raw samples changed")


def expected_rgb(scene, white=None, forward=False):
    # DNG pp. 101–103. Solve in unbalanced camera space. An explicit
    # illuminant need not lie in the row space of a two-plane ColorMatrix.
    neutral = NEUTRAL if white is None else M @ white
    neutral = neutral / neutral.max()
    if forward:
        to_xyz = FM @ np.diag(1 / np.linalg.solve(CAL, neutral)) @ np.linalg.inv(CAL)
        source = FM.sum(axis=1)
    else:
        to_xyz = np.linalg.pinv(M)
        source = to_xyz @ neutral if white is None else white / (M @ white).max()
    return scene @ np.linalg.solve(SRGB, adapt(source, D65) @ to_xyz).T


def check_display(cli, folder):
    # An explicit illuminant cannot generally be reconstructed from two
    # coordinates. SDR white must still land on the neutral axis.
    for name, xy in [("a", (.4476, .4074)), ("d50", (.3457, .3585))]:
        path = folder / f"white-{name}.dng"
        out = path.with_suffix(".ppm")
        white = np.full((16, 16, 2), 65535, dtype="u2")
        write(path, white, white=xy)
        subprocess.run([cli, "develop", path, out, "--bits", "16"], check=True)
        rgb = read_ppm16(out, 16, 16)
        if not np.all(rgb == 65535):
            raise ValueError(f"{name} clipped white has a cast: {rgb[0, 0]}")
    # A red/green pair sees very little Z. Its minimum-norm estimate of
    # D65 alone would give a negative short-wave Bradford response.
    cm = np.array([[.7, .3, .006], [.1, .9, .004]])
    xy = (.3127, .329)
    codes = np.array([[0, 0], [3100, 9900], [18700, 12200], [65535, 65535]], dtype="u2")
    samples = np.tile(codes, (16, 4, 1))
    path = folder / "two-weak-z.dng"
    write(path, samples, white=xy, cm=cm)
    matrix = CAL @ cm
    neutral = matrix @ D65
    white = D65 / neutral.max()
    neutral /= neutral.max()
    # Solve for XYZ subject to both observed responses and one independent
    # constraint on the unobserved axis at the mean balanced intensity.
    axis = np.cross(*matrix)
    balanced = np.minimum(samples / 65535 / neutral, 1)
    rhs = np.dstack((balanced * neutral, balanced.mean(axis=-1) * (axis @ white)))
    scene = rhs @ np.linalg.inv(np.vstack((matrix, axis))).T
    expected = srgb_encode((scene @ np.linalg.solve(SRGB, adapt(white, D65)).T).clip(0, 1))
    out = path.with_suffix(".ppm")
    subprocess.run([cli, "develop", path, out, "--tone", "clip", "--bits", "16"], check=True)
    error = np.max(np.abs(read_ppm16(out, 16, 16) - expected * 65535))
    if not error <= .500001:
        raise ValueError(f"two-plane constrained inverse: {error} codes")
    print(f"Two-plane SDR at explicit white: max |code-ideal|={error:.6f}")


def verify(cli, folder):
    check_display(cli, folder)
    rng = np.random.default_rng(50710)
    samples = rng.integers(0, 65536, (16, 16, 2), dtype="u2")
    for name, codes, options in [
        ("pinv", samples, {}),
        ("forward", samples, dict(forward=True, planar=True)),
        ("xy", samples, dict(white=(.3127, .329))),
        ("sof3", samples, dict(compression=7)),
        ("dct", (samples >> 8).astype("u1"), dict(compression=34892)),
        ("dct-planar", (samples >> 8).astype("u1"), dict(compression=34892, planar=True)),
        ("u32", samples.astype("u4") * 65537, dict(compression=8)),
        ("float", (samples / 65535).astype("f4"), dict(compression=8, planar=True)),
        ("cfa", np.tile([[29000, 34000], [34000, 29000]], (8, 8)).astype("u2"), {}),
    ]:
        path = folder / f"two-{name}.dng"
        values = write(path, codes, **options)
        check_raw(cli, path, values)
        signal = values if values.dtype.kind == "f" else values / np.iinfo(values.dtype).max
        if name == "cfa":
            sensor = np.repeat(signal[..., None], 3, axis=-1)
            scene = np.broadcast_to([34000, 29000], samples.shape) / 65535
        else:
            scene = signal
            sensor = np.pad(scene, ((0, 0), (0, 0), (0, 1)))
        render(cli, path, name + "-sensor", sensor, "--stage", "sensor")
        target = expected_rgb(scene, D65 if name == "xy" else None, name == "forward")
        render(cli, path, name, target, pfm=True)
        if name in ("pinv", "forward", "cfa"):
            u, v = locus(4300)
            white = xyz(*(np.array([3*u, 2*v]) / (2*u - 8*v + 4)))
            target = expected_rgb(scene, white, name == "forward")
            render(cli, path, name + "-manual", target, "--temperature", "4300", pfm=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--output", type=Path, help="keep valid DNGs for verify_backends.mjs")
    args = parser.parse_args()
    cli = args.cli.resolve()
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        verify(cli, folder)
        invalid = folder / "singular.dng"
        samples = np.ones((4, 5, 2), dtype="u2")
        write(invalid, samples, cm=CM[[0, 0]])
        check_raw(cli, invalid, samples)
        output = invalid.with_suffix(".png")
        result = subprocess.run([cli, "develop", invalid, output], capture_output=True)
        if result.returncode != 1 or b"ColorMatrix" not in result.stderr or output.exists():
            raise ValueError(f"rank-deficient ColorMatrix: {result.returncode} {result.stderr!r}")
        print("Rank-deficient ColorMatrix rejected, raw export unchanged")
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            for path in folder.glob("two-*.dng"):
                with (args.output / path.name).open("xb") as stream:
                    stream.write(path.read_bytes())


if __name__ == "__main__":
    main()
