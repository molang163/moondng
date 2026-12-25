#!/usr/bin/env python3
"""Check two ColorChecker Classic targets, clipped whites and an iPhone highlight.

Run with --cli ./moondng --cache /path/to/verified/dngs. Requires the same
Python packages as verify_render.py. No illuminant or absolute Lab reference
is assumed. Temperature/tint are settings fitted to patch 22 of each shot.
"""
import argparse
from hashlib import sha256
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image
import tifffile

from render_reference import camera, numbers
from verify_raw import read_samples, sample_file
from verify_render import read_ppm16

# Display coordinates, after DefaultCrop. Both shots have Orientation 1 and
# even crop offsets. The chart in #1376 is rotated counterclockwise.
# Third row is blue, green, red, yellow, magenta, cyan. Fourth is white to black.
CHARTS = {
    "1376": ((6016, 4000), [(4628 + 464*r + 6*c, 3080 - 462*c)
                            for r in range(2) for c in range(6)]),
    "4169": ((4056, 3040), [(932 + 450*c, 1856 + 428*r)
                            for r in range(2) for c in range(6)]),
}

# Largest square of adjacent 16x16 blocks whose means are >=250 in all
# three channels in the independent Adobe render. Coordinates are (x, y, side)
# after crop and orientation. No camera-specific logic in the decoder.
WHITES = {
    "4169": (768, 2128, 320),
    "753": (3744, 0, 512),
    "915": (1632, 0, 208),
    "943": (2176, 0, 96),
    "1988": (1392, 448, 64),
    "1372": (2736, 1280, 80),
    "8041": (2576, 3488, 112),
    "1110": (1168, 2512, 432),
}


def patches(image, centers):
    return np.stack([image[y-64:y+64, x-64:x+64] for x, y in centers])


def fit_white(source, centers):
    """Fit camera gains to one raw grey, independently of the CLI and output PNG."""
    with tifffile.TiffFile(source) as f:
        root = f.pages[0]
        raw = root if root.photometric == 32803 else root.pages[0]
        top, left, *_ = raw.tags.valueof("ActiveArea", (0, 0))
        x, y = raw.tags.valueof("DefaultCropOrigin", (0, 0))
        windows = patches(raw.asarray()[top+y:, left+x:], centers)
        # Both files have a constant BlackLevel, no LUT and no lens corrections.
        cfa = np.frombuffer(raw.tags.valueof("CFAPattern"), np.uint8).reshape(2, 2)
        color = np.tile(cfa, (64, 64))
        sites = [windows[:, color == c] for c in range(3)]
        clipped = np.stack([(v >= raw.tags.valueof("WhiteLevel")).sum(axis=1)
                            for v in sites], axis=1)
        for i in np.flatnonzero(clipped.any(axis=1)):
            print(f"  patch {i+13} raw sites at WhiteLevel RGB={clipped[i].tolist()}")
        measured = np.array([np.median(v[22-13]) for v in sites]) - numbers(raw.tags, "BlackLevel")[0]
        measured /= measured[1]
        shot = numbers(root.tags, "AsShotNeutral")
        print(f"  AsShotNeutral={shot.round(5)}, raw patch 22 RGB/G={measured.round(5)}")

        # Two unknowns, R/G and B/G after camera gain should both be 1.
        # Newton iteration with one-unit finite differences in the CLI controls.
        def residual(settings):
            gains, _ = camera(root.tags, *settings)
            return (gains * measured / gains[1] - 1)[::2]

        settings = np.array([5500., 0.])
        for _ in range(6):
            error = residual(settings)
            jac = np.column_stack([residual(settings + d) - error for d in np.eye(2)])
            settings -= np.linalg.solve(jac, error)
        return np.rint(settings).astype(int), ~clipped.any(axis=1)


def luminance(rgb):
    # Relative display luminance of the patch median RGB, after inverse sRGB.
    s = rgb / 255
    linear = np.where(s <= .04045, s / 12.92, ((s + .055) / 1.055) ** 2.4)
    return linear @ [.2126, .7152, .0722]


def verify(cli, source, folder, size, centers):
    def render(name, *options):
        path = folder / f"{name}.png"
        subprocess.run([cli, "develop", source, path, *options], check=True)
        with Image.open(path) as image:
            if image.mode != "RGB" or image.size != size:
                raise ValueError(f"{name}: expected RGB {size}, got {image.mode} {image.size}")
            values = np.asarray(image)
            regions = patches(values, centers)
            return np.median(regions, axis=(1, 2)), sha256(values).hexdigest(), regions

    (temperature, tint), clean = fit_white(source, centers)
    rgb, digest, original = render("default")
    gray = rgb[6:]
    y = luminance(gray)
    print(f"  default 13-18 RGB={rgb[:6].tolist()}")
    print(f"  default 19-24 RGB={gray.tolist()}, Y={y.round(5)}")
    # Saturated green sites in #4169 can reverse the two brightest grays.
    # Report every step, but only test luminance order where no site hit white.
    print(f"  unsaturated gray patches={np.arange(19, 25)[clean[6:]].tolist()}")
    if not np.all(np.diff(y[clean[6:]]) < 0):
        raise ValueError("unsaturated grays do not strictly decrease in luminance")
    for i, channel in enumerate([2, 1, 0, 2, 1, 0]):
        scores = rgb[i] if i < 3 else -rgb[i]
        if scores[channel] <= max(np.delete(scores, channel)):
            raise ValueError(f"unexpected channel order on patch {13+i}: {rgb[i]}")
    if render("repeat")[1] != digest:
        raise ValueError("default RGB pixels changed between runs")
    print(f"  repeated RGB pixels identical, SHA-256={digest}")
    recovered, _, regions = render("recovered", "--highlights", "on")
    corrected = luminance(recovered[6:])
    print(f"  recovered 19-24 RGB={recovered[6:].tolist()}, Y={corrected.round(5)}")
    # Even the real clipped yellow must not be treated as a white highlight.
    protected = clean | (np.arange(len(clean)) < 6)
    if not np.array_equal(regions[protected], original[protected]):
        raise ValueError("highlight recovery changed a color or unclipped gray patch")
    if not clean[6]:
        # In #4169, both lightest grays reach display white at 0 EV. Test
        # the recovered separation with enough room to actually display it.
        if not (np.all(gray[:2] == 255) and np.all(recovered[6:8] == 255)):
            raise ValueError("clipped chart whites have a cast at 0 EV")
        dim, _, plain = render("dim", "--exposure", "-1")
        lifted, _, restored = render("lifted", "--exposure", "-1", "--highlights", "on")
        if not np.array_equal(restored[protected], plain[protected]):
            raise ValueError("highlight recovery changed protected patches at -1 EV")
        corrected = luminance(lifted[6:])
        before = luminance(dim[6:])
        print(f"  -1 EV grays Y={before.round(5)} -> {corrected.round(5)}")
        if corrected[0] - corrected[1] <= before[0] - before[1]:
            raise ValueError("no recovered separation of the two brightest grays")
    if not np.all(np.diff(corrected) < 0):
        raise ValueError("highlight recovery did not restore the full gray ramp")
    manual, _, _ = render("manual", "--temperature", str(temperature), "--tint", str(tint))
    # Only compare held-out, unclipped grays adjacent to patch 22. In #4169
    # the white and light gray are already saturated in the sensor data.
    held = [21-13, 23-13]
    before, after = (np.ptp(data[held], axis=1) for data in (rgb, manual))
    print(f"  --temperature {temperature} --tint {tint}, patches 21/23 max-min RGB8 "
          f"{before.tolist()} -> {after.tolist()}")
    if not np.all(after < before):
        raise ValueError("patch 22 white balance did not reduce both held-out gray spreads")


def verify_vignette(cli, source, folder):
    # #915 has a required FixVignetteRadial, no crop, RGGB and no warp.
    # Derive the eligible sites from the original file, not the output.
    with tifffile.TiffFile(source) as f:
        raw = f.pages[0].pages[0]
        clipped = raw.asarray() >= raw.tags.valueof("WhiteLevel")
    green = clipped.copy()
    green[::2, ::2] = green[1::2, 1::2] = False
    green[[0, -1], :] = green[:, [0, -1]] = False
    neighbors = [(axis, d) for axis in (0, 1) for d in (-1, 1)]
    for axis, d in neighbors:
        green &= ~np.roll(clipped, d, axis)
    allowed = green.copy()
    for axis, d in neighbors:
        allowed |= np.roll(green, d, axis)

    def render(mode):
        path = folder / f"{mode}.ppm"
        subprocess.run([cli, "develop", source, path, "--highlights", mode,
                        "--tone", "linear", "--bits", "16", "--exposure", "-2"], check=True)
        return read_ppm16(path, *clipped.shape[::-1])

    before, after = render("off"), render("on")
    changed = np.any(before != after, axis=-1)
    if np.any(changed & ~allowed):
        raise ValueError("bilinear recovery affected pixels outside the clipped green cross")
    spreads = [np.median(np.ptp(image[green], axis=-1)) for image in (before, after)]
    print(f"#915 recovered {np.sum(green & changed)}/{green.sum()} eligible green sites, "
          f"median RGB16 max-min {spreads[0]} -> {spreads[1]}, {changed.sum()} changed pixels")
    if not spreads[1] < spreads[0]:
        raise ValueError("highlight recovery did not reduce the iPhone highlight cast")


def verify_whites(cli, source, folder, box):
    x, y, side = box
    for mode, flags in (("default", []), ("look", ["--look", "on"])):
        path = folder / f"{mode}.png"
        subprocess.run([cli, "develop", source, path, *flags], check=True)
        with Image.open(path) as image:
            crop = np.asarray(image.crop((x, y, x+side, y+side)))
        rgb = crop.mean(axis=(0, 1))
        print(f"{source.name} {mode} white RGB8={rgb.round(2)}", flush=True)
        if rgb.min() < 250 or np.ptp(rgb) > 4:
            raise ValueError(f"{source.name} {mode} clipped white is dark or tinted")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--cache", type=Path, required=True)
    args = parser.parse_args()
    samples = {row["id"]: row for row in read_samples()}
    for key, (size, centers) in CHARTS.items():
        print(f"#{key}", flush=True)
        source = sample_file(samples[key], args.cache, False)
        with tempfile.TemporaryDirectory() as folder:
            verify(args.cli.resolve(), source, Path(folder), size, centers)
    with tempfile.TemporaryDirectory() as folder:
        verify_vignette(args.cli.resolve(), sample_file(samples["915"], args.cache, False), Path(folder))
    for key, box in WHITES.items():
        with tempfile.TemporaryDirectory() as folder:
            verify_whites(args.cli.resolve(), sample_file(samples[key], args.cache, False),
                          Path(folder), box)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
