#!/usr/bin/env python3
"""Isolate rendering differences for the 20 highest block medians in the 0.4.0 survey.

Reuse the full-frame ranking. Check the five mono sensors and X-Trans on
384x384 raw crops. Give both renderers identical linear color patches with
each of the other 14 cameras' calibration tags, before and after one control.
These measurements are not full-frame scores. See tools/README.md.
"""
import argparse
import csv
from pathlib import Path
import subprocess
import tempfile

import numpy as np
import tifffile

from render_reference import locus, numbers, tangent, xyz
from verify_display import blocks
from verify_raw import read_samples, sample_file
from verify_render import read_ppm16

TOP = "4272 3466 974 7081 3215 1087 4128 3662 5140 2644 2489 3502 1143 5961 4438 5415 4354 4264 830 7823".split()
MONO = {"4272", "974", "7081", "3215", "1087"}
# Independently solved as-shot chromaticities documented in docs/verification.md.
XY = {"3466": (.40245573, .38020014), "3662": (.36934298, .35270151),
      "4128": (.38114379, .36489122)}
TAGS = (50721, 50722, 50723, 50724, 50727, 50728, 50730, 50778, 50779, 50931, 50932,
        50937, 50938, 50939, 50940, 50964, 50965, 50981, 50982, 51107, 51108, 51109)


def ranking(ledger, samples):
    with ledger.open(encoding="utf-8") as f:
        rows = [r for r in csv.DictReader(f, delimiter="\t") if r["sample_id"] in samples]
    if len(rows) != 257 or len({r["sample_id"] for r in rows}) != 257:
        raise ValueError("expected all 257 distinct photographs")
    scores = {}
    for row in rows:
        key = row["sample_id"]
        if row["dng_sha256"] != samples[key]["sha256"]:
            raise ValueError(f"#{key}: survey and manifest refer to different files")
        if row["rgb8_error_blocks_p50"]:
            scores[key] = float(row["rgb8_error_blocks_p50"])
    if len(scores) != 252 or sorted(scores, key=scores.get, reverse=True)[:20] != TOP:
        raise ValueError("survey differs from the 0.4.0 ranking")
    return scores


def fixed_calibration(tags):
    # Project the estimated neutral onto the black-body locus independently
    # of both renderers. Hold both calibration slots at the solution.
    a, b = [{17: 2856, 21: 6500}[tags[i].value] for i in (50778, 50779)]
    ab = np.diag(numbers(tags, 50727))
    neutral = numbers(tags, 50728)
    pairs = [np.stack([numbers(tags, j).reshape(3, 3) for j in (i, i+1)]) for i in (50721, 50723)]
    lo, hi = 1667, 15000
    for _ in range(45):
        k = (lo+hi) / 2
        weight = np.clip((1/k - 1/b) / (1/a - 1/b), 0, 1)
        cm, cc = (weight*m[0] + (1-weight)*m[1] for m in pairs)
        x, y, z = np.linalg.solve(ab @ cc @ cm, neutral)
        uv = np.array([4*x, 6*y]) / (x + 15*y + 3*z)
        if (uv-locus(k)) @ tangent(k) > 0:
            lo = k
        else:
            hi = k
    return {50721: cm, 50722: cm, 50723: cc, 50724: cc}


def rational(key, values, den):
    pairs = tuple(j for v in np.ravel(values) for j in (round(v*den), den))
    return key, "2I" if key == 50729 else "2i", len(pairs)//2, pairs, False


def control(key, tags, extra):
    if key in XY:
        del extra[50728]
        extra[50729] = rational(50729, XY[key], 10**8)
        return "explicit xy"
    if key in ("3502", "5961"):
        for i, matrix in fixed_calibration(tags).items():
            extra[i] = rational(i, matrix, 10000)
        return "fixed dual calibration"
    if key in ("4438", "5415", "4354", "830", "4264"):
        extra[50730] = rational(50730, numbers(tags, 50730), 100)
        if key != "4264":
            return "EV to 0.01"
    # dng_camera_profile::NormalizeColorMatrix in SDK 1.7.1.
    for i in (50721, 50722):
        cm = numbers(tags, i).reshape(3, 3)
        factor = max(cm @ xyz(.3457, .3585))
        if not .99 <= factor <= 1.01:
            cm /= factor
        extra[i] = rational(i, cm, 10000)
    return "D50 + EV" if key == "4264" else "D50 matrix normalization"


def write(path, pixels, extra, cfa=False):
    tags = [(254, "I", 1, 0, False), (274, "H", 1, 1, False),
            (50706, "B", 4, (1, 7, 1, 0), False), (50708, "s", 0, "Audit", False),
            (51110, "I", 1, 1, False), *extra.values()]
    if 50940 not in extra:
        tags.append((50940, "f", 4, (0, 0, 1, 1), False))
    photo = "cfa" if cfa else "rgb" if pixels.ndim == 3 else "minisblack"
    tifffile.imwrite(path, pixels, metadata=None, extratags=tags, photometric=photo)
    if not cfa:
        with tifffile.TiffFile(path, mode="r+") as tif:
            tif.pages[0].tags[262].overwrite(34892)


def run(*cmd):
    result = subprocess.run(cmd, capture_output=True, text=True, timeout=180)
    if result.returncode:
        raise ValueError(f"{cmd}: {result.stdout[-200:]} {result.stderr[-300:]}")


def compare(cli, adobe, path, stages=False):
    out = path.with_suffix("")
    stage2, stage3 = path.parent / "sensor", path.parent / "demosaic"
    options = ["-2", stage2, "-3", stage3] if stages else []
    run(adobe, "-16", *options, "-tif", out, path)
    for stem in ([stage2, stage3, out] if stages else [out]):
        ref = tifffile.imread(stem.with_suffix(".tif"), maxworkers=1)
        ppm = stem.with_suffix(".ppm")
        flags = ["--look", "on"] if stem == out else ["--tone", "linear", "--stage", stem.name]
        run(cli, "develop", path, ppm, "--bits", "16", *flags)
        actual = read_ppm16(ppm, ref.shape[1], ref.shape[0])
        yield ref, actual


def median(a, b):
    return float(np.median(np.abs(blocks(a) - blocks(b)).max(axis=-1)))


def copy_tags(tags, keys):
    return {i: (i, tags[i].dtype, tags[i].count, tags[i].value, False) for i in keys if i in tags}


def crop(cli, adobe, source, page, extra, folder):
    # Keep the original CFA phase. Omit lens corrections to separate
    # demosaicing from geometry. Repack in 16 bits after lossless decoding.
    raw = folder / "source.raw"
    run(cli, "raw", source, raw)
    h, w = page.shape
    x, y = [(n//2-192)//6*6 for n in (w, h)]
    values = np.memmap(raw, dtype="<u2", mode="r", shape=(h, w))[y:y+384, x:x+384]
    cfa = source.stem == "2644"
    levels = copy_tags(page.tags, (33421, 33422, 50710, 50711, 50714, 50717))
    if 50717 not in levels:
        levels[50717] = (50717, "I", 1, 65535, False)
    cut = folder / "cut.dng"
    write(cut, values, {**extra, **levels}, cfa)
    (s2, a2), (s3, a3), (ref, actual) = compare(cli, adobe, cut, stages=True)
    stage2, stage3, display = median(s2, a2), median(s3, a3), median(ref, actual)
    if stage2 > .005:
        raise ValueError(f"{source.stem}: sensor block error {stage2}")
    if cfa:
        common = folder / "common.dng"
        write(common, s3, extra)
        controlled = median(*next(compare(cli, adobe, common)))
        reason = "common SDK demosaic"
    else:
        # Sample the complete SDK monochrome transfer function for this EV.
        gray = folder / "gray.dng"
        write(gray, np.arange(65536, dtype="u2").reshape(256, 256), extra)
        run(adobe, "-16", "-tif", gray.with_suffix(""), gray)
        lut = tifffile.imread(gray.with_suffix(".tif")).reshape(65536, -1)
        controlled = median(ref, lut[a3[..., 0]])
        reason = "common SDK gray curve"
    print(f"crop sensor {stage2:.5f}, demosaic {stage3:.5f}, display {display:.5f}, "
          f"{reason} {controlled:.5f}", flush=True)
    return controlled < display


def check(cli, adobe, source, folder):
    key = source.stem
    with tifffile.TiffFile(source) as tif:
        root = tif.pages[0]
        tags = root.tags
        extra = copy_tags(tags, TAGS)
        if key in MONO or key == "2644":
            page = root.pages[0] if 330 in tags else root
            return crop(cli, adobe, source, page, extra, folder)
        neutral = numbers(tags, 50728)
        ev = numbers(tags, 50730, [0.])[0]
        patches = np.random.default_rng(14).uniform(.78, 1.22, (32, 32, 3))
        patches *= np.linspace(.06, .95, 32)[:, None, None] * (neutral / neutral.max())
        pixels = np.rint((patches * 2**-max(0, ev)).clip(0, 1) * 65535).astype("u2")
        before, after = folder / "original.dng", folder / "control.dng"
        write(before, pixels, extra)
        label = control(key, tags, extra)
        write(after, pixels, extra)
    a, b = next(compare(cli, adobe, before))
    c, d = next(compare(cli, adobe, after))
    # Each chart pixel is a separate test color, so do not average spatially.
    def delta(u, v):
        return float(np.median(np.abs(u.astype(float) - v).max(-1)) / 257)

    original, controlled = delta(a, b), delta(c, d)
    print(f"chart {original:.5f}, {label} {controlled:.5f}, change within SDK "
          f"{delta(a, c):.5f}, within CLI {delta(b, d):.5f}", flush=True)
    if label == "D50 matrix normalization":
        # Both inputs now get the same scale correction. The control also
        # rounds to four decimals. Bound RGB16 errors even in a tie.
        return (max(original, controlled) <= 3 / 257 and
                delta(a, c) == 0 and delta(b, d) <= 2 / 257)
    return controlled < original


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--adobe", required=True, type=Path)
    parser.add_argument("--cache", required=True, action="append", type=Path)
    parser.add_argument("--ledger", type=Path, default=Path(__file__).with_name("audit_display.tsv"),
                        help="substitute the original release TSV for the included extract")
    parser.add_argument("--sample", action="append", choices=TOP)
    args = parser.parse_args(argv)
    samples = {s["id"]: s for name in ("samples", "extra_samples", "compat_samples", "regression_samples")
               for s in read_samples(name + ".tsv")}
    scores = ranking(args.ledger, samples)
    failed = []
    for key in args.sample or TOP:
        cache = next((c for c in args.cache if (c / f"{key}.dng").is_file()), args.cache[0])
        source = sample_file(samples[key], cache, False)
        print(f"#{key} full {scores[key]:.5f}, ", end="", flush=True)
        with tempfile.TemporaryDirectory() as folder:
            if not check(args.cli.resolve(), args.adobe.resolve(), source, Path(folder)):
                failed.append(key)
    if failed:
        raise SystemExit("camera profile control failed: " + ", ".join(failed))


if __name__ == "__main__":
    main()
