#!/usr/bin/env python3
"""Compare same-exposure HDR+ bursts to Google's merged RAW (a comparator, not ground truth).

Usage: python compare_burst.py CLI DATA OUT [BURST ...] [--max-frames N]
DATA/<burst>/ holds payload_N000.dng ..., reference_frame.txt and merged.dng.
Requires NumPy, tifffile, imagecodecs and Pillow >= 10.1.
RMSE uses (code - black) / (white - max_black), without clipping. PSNR peak is 1.
Shadow/detail are defined on the Google merge. Change includes camera shake.
Each row of crops uses a common gain set from the reference and Google merge.
Hasinoff et al., SIGGRAPH Asia 2016. https://hdrplusdata.org/dataset.html
"""
import argparse
import csv
import json
import math
from pathlib import Path
import subprocess
import tempfile

import numpy as np
import tifffile
from PIL import Image, ImageDraw, ImageFont

# In these two shots, also show a subject that visibly moves between
# input frames. Coordinates refer to the common active area.
SUBJECTS = {
    "0127_20161107_171749_524": ("skateboard", 1736, 2200),
    "33TJ_20150607_135208_428": ("gull", 2024, 2352),
}
FIELDS = ("burst", "frames", "reference", "method", "aligned", "rmse", "psnr_db",
          "shadow_rmse", "detail_rmse", "change_rmse", "edge_response",
          "subject_rmse", "excluded_long", "flat_sigma", "trail_projection")


def normalize(raw, area, black, white):
    top, left, bottom, right = area
    h, w = raw.shape
    if not (0 <= top < bottom <= h and 0 <= left < right <= w):
        raise ValueError(f"invalid ActiveArea {area} for {raw.shape}")
    out = raw[top:bottom, left:right].astype(np.float32)
    black = np.broadcast_to(np.ravel(black), (4,))
    # BlackLevel and CFAPattern start at the active origin. Preserve signed noise.
    for i, b in enumerate(black):
        if not 0 <= b < white:
            raise ValueError(f"bad black/white levels {black}/{white}")
        plane = out[i // 2::2, i % 2::2]
        plane -= b
        plane /= white - black.max()
    return out


def exposure(path):
    with tifffile.TiffFile(path) as f:
        tag = f.pages[0].tags.valueof
        exif = tag(34665, {})
        t, d = exif.get("ExposureTime", tag(33434))
        a, b = exif.get("FNumber", tag(33437))
        iso = exif.get("ISOSpeedRatings", tag(34855))
        # Some early Nexus 5 inputs report zero for all three fields.
        return (t / d) * iso / (a / b)**2 if t and a and iso else 0.0


def read_dng(path):
    with tifffile.TiffFile(path) as f:
        p = next((p for s in f.series for p in s.pages if p.photometric == 32803), None)
        if p is None or any(tag in p.tags for tag in (50712, 50715, 50716)):
            raise ValueError(f"{path}: expected linear Bayer codes with fixed black levels")
        tag = p.tags.valueof
        area = tuple(tag(50829, (0, 0, *p.shape)))
        pattern = "".join("RGB"[i] for i in tag(33422))
        if tag(33421) != (2, 2) or pattern not in ("RGGB", "GRBG", "GBRG", "BGGR"):
            raise ValueError(f"{path}: expected 2x2 Bayer")
        black = np.atleast_1d(tag(50714))
        if p.tags[50714].dtype == tifffile.DATATYPE.RATIONAL:
            black = black[::2] / black[1::2]
        raw = normalize(p.asarray(maxworkers=1), area, black, tag(50717))
        wb = np.array(f.pages[0].tags.valueof(50728, (1, 1, 1, 1, 1, 1)))
        return raw, pattern, p.shape, area, wb[1::2] / wb[::2]


def blocks(img, n):
    h, w = (x // n for x in img.shape)
    return img[:h*n, :w*n].reshape(h, n, w, n).mean(axis=(1, 3))


def regions(google):
    # Classify complete 32x32 tiles only. Use 8x8 means to suppress CFA and shot noise.
    low = np.sqrt(blocks(google, 8).clip(min=0))
    light = blocks(low, 4)
    texture = blocks(low**2, 4) - light**2
    dark = light <= np.quantile(light, 1 / 3)
    return {
        "shadow": dark & (texture <= np.quantile(texture[dark], 0.25)),
        "detail": texture >= np.quantile(texture, 0.9),
    }


def edge_response(image, google):
    # Project onto strong *signed* reference edges so uncorrelated noise
    # doesn't look like extra contrast. Average one Bayer cell before taking
    # a derivative to avoid counting the color mosaic as high frequencies.
    test, ref = blocks(image, 2), blocks(google, 2)
    cross = energy = 0.0
    for axis in (0, 1):
        grad = np.diff(ref, axis=axis)
        mag = np.abs(grad)
        mask = mag >= np.quantile(mag, 0.99)
        selected = grad[mask].astype(np.float64)
        cross += np.sum(np.diff(test, axis=axis)[mask] * selected)
        energy += np.sum(selected**2)
    return f"{cross/energy:.5f}" if energy else ""


def flat_sigma(image, mask):
    # Diagonal differences two pixels apart stay on the same CFA plane.
    # Four independent samples have variance 4 sigma². Slopes cancel.
    h, w = mask.shape
    tiles = image[:h*32, :w*32].reshape(h, 32, w, 32).transpose(0, 2, 1, 3)[mask]
    d = (tiles[:, 2:, 2:] - tiles[:, 2:, :-2] -
         tiles[:, :-2, 2:] + tiles[:, :-2, :-2]) * 0.5
    return np.median(np.sqrt(np.mean(d*d, axis=(1, 2))))


def trail_projection(image, mean, google, change):
    # Measure the component of the residual that resembles the unaligned
    # mean. Both subject motion and camera shake can contribute to it.
    h, w = change.shape
    mask = change.repeat(4, axis=0).repeat(4, axis=1)

    def low(raw):
        return blocks(raw[:h*32, :w*32], 8)[mask].astype(np.float64)

    reference = low(google)
    trail = low(mean) - reference
    power = np.sum(trail**2)
    return f"{np.sum((low(image) - reference) * trail)/power:.5f}" if power else ""


def metrics(image, google, masks, subject):
    error = np.square(image - google)
    rmse = math.sqrt(error.mean(dtype=np.float64))
    psnr = -20 * math.log10(rmse) if rmse else math.inf
    tiles = blocks(error, 32)
    moving = ""
    if subject:
        _, x, y = subject
        moving = f"{math.sqrt(error[y:y+192, x:x+192].mean(dtype=np.float64)):.8f}"
    return [f"{rmse:.8f}", f"{psnr:.3f}",
            *(f"{math.sqrt(tiles[m].mean()):.8f}" for m in masks.values()),
            edge_response(image, google), moving]


def contact_sheet(output, images, cfa, masks, wb, omitted):
    # Show the densest non-overlapping 192x192 window of each class, first tie wins.
    windows = []
    for name, mask in masks.items():
        density = blocks(mask, 6)
        for _, x, y in windows:
            density[y // 192, x // 192] = -1
        y, x = np.array(np.unravel_index(density.argmax(), density.shape)) * 192
        windows.append((name, x, y))
    if output.stem in SUBJECTS:
        windows.append(SUBJECTS[output.stem])
    bottom = 82 + len(windows)*336
    sheet = Image.new("RGB", (1312, bottom+60), "#141820")
    draw = ImageDraw.Draw(sheet)
    font = ImageFont.load_default(size=18)
    title = output.stem + "   /   2x2 sensor RGB, reference WB, gamma 2.2, nearest 3x"
    if omitted:
        title += f"   /   excluded {omitted} (long exposure)"
    draw.text((12, 10), title, font=font)
    for col, label in enumerate(images):
        draw.text((12 + 325*col, 44), label, font=font)
    red, green1, green2, blue = sorted(range(4), key=lambda i: "RGB".index(cfa[i]))
    for row, (name, x, y) in enumerate(windows):
        crops = []
        for raw in images.values():
            tile = raw[y:y+192, x:x+192].reshape(96, 2, 96, 2)
            cells = tile.transpose(0, 2, 1, 3).reshape(96, 96, 4)
            green = (cells[..., green1] + cells[..., green2]) * 0.5
            crops.append(np.stack([cells[..., red], green, cells[..., blue]], axis=2) * wb)
        gain = 0.85 / max(0.001, np.quantile(crops[0], 0.99), np.quantile(crops[-1], 0.99))
        top = 78 + row*336
        draw.text((12, top), f"{name}   /   active x={x}, y={y}   /   192x192   /   gain {gain:.2f}x", font=font)
        for col, crop in enumerate(crops):
            rgb = np.clip(crop * gain, 0, 1) ** (1/2.2)
            panel = Image.fromarray(np.rint(rgb*255).astype("uint8"))
            sheet.paste(panel.resize((288, 288), Image.Resampling.NEAREST), (12 + col*325, top+28))
    draw.text((12, bottom), "Crops and adaptations of the Google HDR+ Burst Photography Dataset, Hasinoff et al. (2016)  /  https://hdrplusdata.org/dataset.html", font=font)
    draw.text((12, bottom+28), "CC BY-SA 4.0  /  https://creativecommons.org/licenses/by-sa/4.0/", font=font)
    sheet.save(output)


def compare(cli, group, out, max_frames=None, *, dng=None):
    files = sorted(group.glob("payload_N*.dng"))
    ref = int((group / "reference_frame.txt").read_text())
    if len(files) < 2 or not 0 <= ref < len(files) or any(
        p.name != f"payload_N{i:03d}.dng" for i, p in enumerate(files)
    ):
        raise ValueError(f"{group}: expected contiguous frames and valid reference")
    exposures = [exposure(path) for path in files]
    omitted = ""
    # Google excludes a final longer exposure on early bursts (dataset notes).
    if (len(files) >= 3 and ref < len(files) - 1 and min(exposures) > 0
            and exposures[-1] > 1.08 * max(exposures[:-1])):
        omitted = files.pop().name
        exposures.pop()
    if max(exposures) > 1.08 * min(exposures):
        raise ValueError(f"{group}: mixed exposures {exposures}")
    files = files[:max_frames]
    if ref >= len(files):
        raise ValueError(f"{group}: first {len(files)} frames omit reference N{ref:03d}")
    google, cfa, sensor, bounds, _ = read_dng(group / "merged.dng")

    def match(pixels, shape, area, pattern):
        # Pixel XL inputs may include 8 shielded rows with no ActiveArea tag.
        # Other payloads are already cropped to the Google active dimensions.
        if shape == sensor and area != bounds:
            y, x = bounds[0] - area[0], bounds[1] - area[1]
            if min(y, x) < 0 or y % 2 or x % 2:
                raise ValueError(f"{group}: incompatible active origins")
            pixels = pixels[y:y+google.shape[0], x:x+google.shape[1]]
        if pixels.shape != google.shape or pattern != cfa:
            raise ValueError(f"{group}: ActiveArea dimensions or CFA disagree with merged.dng")
        return pixels

    avg = np.zeros_like(google)
    low = []
    for i, path in enumerate(files):
        frame, pattern, shape, area, wb = read_dng(path)
        frame = match(frame, shape, area, pattern)
        if i == ref:
            reference, full, active, gains = frame, shape, area, wb
        avg += frame
        low.append(np.sqrt(blocks(frame, 8).clip(min=0)))
    avg /= len(files)
    masks = regions(google)
    change = blocks(np.var(low, axis=0), 4)
    masks["change"] = change >= np.quantile(change, 0.9)
    with tempfile.TemporaryDirectory(dir=out) as scratch:
        path = dng or Path(scratch) / "burst.raw"
        result = subprocess.check_output([cli, "burst", *files, path, "--reference", files[ref].name])
        info = json.loads(result)
        if info["reference"] != files[ref].name:
            raise ValueError(f"{group}: CLI reference mismatch")
        if dng:
            # The demo measures the same saved photograph that it develops.
            merged, pattern, shape, area, _ = read_dng(dng)
            merged = match(merged, shape, area, pattern)
        else:
            if path.stat().st_size != 2 * math.prod(full):
                raise ValueError(f"{group}: CLI output size mismatch")
            merged = normalize(np.fromfile(path, "<u2").reshape(full), active, info["black"], info["white"])
            merged = match(merged, full, active, cfa)
    images = {f"Single N{ref:03d}": reference, "Mean (unaligned)": avg, f"moondng ({len(files)})": merged,
              "Google HDR+": google}
    contact_sheet(out / f"{group.name}.png", images, cfa, masks, gains, omitted)
    for method, image in zip(("single", "mean", "moondng"), images.values()):
        aligned = info["aligned"] if method == "moondng" else ""
        yield [group.name, len(files), ref, method, aligned,
               *metrics(image, google, masks, SUBJECTS.get(group.name)), omitted,
               f"{flat_sigma(image, masks['shadow']):.8f}",
               trail_projection(image, avg, google, masks["change"])]


def write_metrics(out, rows):
    with (out / "metrics.tsv").open("w", newline="") as f:
        writer = csv.writer(f, delimiter="\t", lineterminator="\n")
        writer.writerow(FIELDS)
        writer.writerows(rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli")
    parser.add_argument("data", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("bursts", nargs="*")
    parser.add_argument("--max-frames", type=int, choices=range(2, 16),
                        help="use at most the first N same-exposure frames, including the reference")
    args = parser.parse_args()
    groups = [args.data / name for name in args.bursts] or sorted(
        p for p in args.data.iterdir() if p.is_dir() and any(p.glob("*.dng")))
    if not groups:
        parser.error("no bursts found")
    args.out.mkdir(parents=True, exist_ok=True)
    rows = []
    for group in groups:
        rows.extend(compare(args.cli, group, args.out, args.max_frames))
        print(group.name, *rows[-1][5:], flush=True)
    write_metrics(args.out, rows)


if __name__ == "__main__":
    main()
