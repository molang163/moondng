#!/usr/bin/env python3
"""Check X100S linear RGB16 stages against LibRaw and DNG metadata (no lens/maps)."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
import tifffile

from render_reference import camera, numbers
from verify_raw import build_reference, read_samples, sample_file
from verify_render import read_ppm16


def metadata(path):
    with tifffile.TiffFile(path) as tif:
        root = tif.pages[0]
        raw = next(p for p in root.pages if p.photometric == 32803 and not p.subfiletype)
        tags = raw.tags
        h, w = raw.shape
        if (tags.valueof("ActiveArea") != (0, 0, h, w) or root.tags.valueof("Orientation") != 1
                or tags.valueof("CFARepeatPatternDim") != (6, 6)
                or tags.valueof("CFAPlaneColor") != bytes(range(3))):
            raise ValueError("expected an unrotated 6x6 RGB CFA covering the raster")
        x, y = numbers(tags, "DefaultCropOrigin").astype(int)
        width, height = numbers(tags, "DefaultCropSize").astype(int)
        crop = np.s_[y:y+height, x:x+width]
        pattern = np.frombuffer(tags.valueof("CFAPattern"), np.uint8).reshape(6, 6)
        cfa = pattern[(y + np.arange(height))[:, None] % 6, (x + np.arange(width)) % 6]
        black, = numbers(tags, "BlackLevel")
        white, = numbers(tags, "WhiteLevel")
        # Remove the two tables from tifffile's in-memory tag dictionary only.
        del root.tags[50938], root.tags[50939]
        gains, transform = camera(root.tags)
        ev = numbers(root.tags, "BaselineExposure")[0]
        print(f"{path.name}: {w}x{h}, crop {width}x{height}+{x}+{y}, black={black:g} "
              f"white={white:g}, WB={gains}, baseline={ev:+g} EV", flush=True)
        return (h, w), crop, cfa, black, white, gains, transform


def check_sites(stage, image, cfa, signal, gains, tolerance=.500001):
    worst = 0.
    for start in range(0, len(signal), 96):
        strip = slice(start, start + 96)
        codes = image[strip]
        ideal = signal[strip] * 65535
        if stage == "sensor":
            error = np.abs(codes - ideal[..., None])
        else:
            colors = cfa[strip]
            actual = np.take_along_axis(codes, colors[..., None], axis=-1)[..., 0]
            error = np.abs(actual - np.minimum(ideal * gains[colors], 65535))
        peak = error.max()
        if not peak <= tolerance:
            y, x = np.unravel_index(error.argmax(), error.shape)[:2]
            raise ValueError(f"{stage} at crop ({x},{start+y}): error {peak:.6f} codes")
        worst = max(worst, peak)
    print(f"  {stage} max |code-ideal|={worst:.6f}", flush=True)


def check_matrix(balanced, srgb, transform):
    # Each input and output can round by half a code. Clipped camera values
    # have no finite error bound, so count and exclude them from this test.
    bound = .500001 + .5 * np.abs(transform(np.eye(3))).sum(axis=0)
    valid = 0
    for start in range(0, len(srgb), 96):
        strip = slice(start, start + 96)
        rgb = balanced[strip].astype(float)
        use = ((rgb > 0) & (rgb < 65535)).all(axis=-1)
        expected = transform(rgb).clip(0, 65535)
        bad = use & (np.abs(srgb[strip] - expected) > bound).any(axis=-1)
        if bad.any():
            y, x = np.argwhere(bad)[0]
            raise ValueError(f"linear sRGB at crop ({x},{start+y}): "
                             f"got {srgb[strip][y,x]}, expected {expected[y,x]} ± {bound}")
        valid += np.count_nonzero(use)
    if not valid:
        raise ValueError("no unclipped balanced pixels")
    print(f"  linear sRGB matrix and exposure: {valid}/{srgb.shape[0]*srgb.shape[1]} "
          f"unclipped balanced pixels, RGB tolerance {bound} codes", flush=True)


def compare(stage, image, reference, transform=None):
    # Different interpolators. Gross regression limits, not a per-pixel oracle.
    errors = np.zeros(3)
    moments = np.zeros((2, 2))
    sums = np.zeros(2)
    weights = np.array([.2126, .7152, .0722])
    count = image.shape[0] * image.shape[1]
    for start in range(0, len(image), 96):
        strip = slice(start, start + 96)
        a, b = image[strip] / 65535., reference[strip] / 65535.
        if transform is not None:
            b = transform(b).clip(0, 1)
        errors += np.abs(a - b).sum(axis=(0, 1))
        luma = np.stack([(a @ weights).ravel(), (b @ weights).ravel()])
        moments += luma @ luma.T
        sums += luma.sum(axis=1)
    cov = moments - np.outer(sums, sums) / count
    corr = cov[0, 1] / np.sqrt(cov[0, 0] * cov[1, 1])
    errors /= count
    print(f"  {stage} vs LibRaw -q 3: {count} pixels, mean abs RGB={errors}, "
          f"corr(weighted RGB)={corr:.6f}", flush=True)
    # On #2644 even nearest-site interpolation gives sRGB channel MAE
    # <= 0.0072 and luma correlation > 0.994 against this reference.
    if not (errors.max() < .01 and corr > .99):
        raise ValueError(f"{stage} differs materially from LibRaw")


def verify(cli, source, folder):
    shape, crop, cfa, black, white, gains, transform = metadata(source)
    height, width = cfa.shape
    data = subprocess.check_output([build_reference(folder), source, "-"])
    raw = np.frombuffer(data, np.uint16).reshape(shape)
    signal = np.clip((raw[crop] - black) / (white - black), 0, 1)
    stages = {}
    for stage in ("sensor", "demosaic", "balanced", "srgb"):
        ppm = folder / f"{stage}.ppm"
        subprocess.run([cli, "develop", source, ppm, "--stage", stage, "--bits", "16",
                        "--tone", "linear", "--lens", "off", "--hue-sat", "off",
                        "--profile-gain", "off"], check=True)
        image = stages[stage] = read_ppm16(ppm, width, height)
        if stage != "srgb":
            check_sites(stage, image, cfa, signal, gains if stage == "balanced" else np.ones(3))
    check_matrix(stages["balanced"], stages["srgb"], transform)

    # Output camera space, same gains before interpolation, no auto-bright
    # or auto-white-level adjustment. Use the DNG color transform for both.
    for stage, wb in [("demosaic", np.ones(3)), ("balanced", gains)]:
        ppm = folder / f"libraw-{stage}.ppm"
        subprocess.run(["dcraw_emu", "-4", "-q", "3", "-o", "0", "-t", "0", "-c", "0",
                        "-r", *map(str, wb), "1", "-Z", ppm, source], check=True)
        other = read_ppm16(ppm, shape[1], shape[0])[crop]
        # LibRaw scales using floats and truncates. Check registration and scale.
        check_sites(f"LibRaw {stage}", other, cfa, signal, wb, tolerance=1.1)
        compare(stage, stages[stage], other)
        if stage == "balanced":
            compare("srgb", stages["srgb"], other, transform)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--cache", required=True, type=Path)
    args = parser.parse_args()
    sample = next(row for row in read_samples() if row["id"] == "2644")
    path = sample_file(sample, args.cache, False)
    with tempfile.TemporaryDirectory() as folder:
        verify(args.cli.resolve(), path, Path(folder))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
