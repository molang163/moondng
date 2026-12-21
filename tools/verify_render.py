#!/usr/bin/env python3
"""Compare every rendered pixel with a NumPy reference for the uncompressed CC0 DNGs.

Prepare the cache with verify_raw.py --fetch-only. Requires numpy, tifffile and Pillow.
Run: python3 tools/verify_render.py --cache /tmp/dngs --cli ./moondng
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image
import tifffile

from verify_raw import read_samples, sample_file


def numbers(tags, name, default=()):
    tag = tags.get(name)
    if tag is None:
        return np.asarray(default, dtype=float)
    values = np.atleast_1d(tag.value).astype(float)
    if tag.dtype in (5, 10):  # RATIONAL, SRATIONAL
        return values[::2] / values[1::2]
    return values


def xyz(x, y):
    return np.array([x, y, 1 - x - y]) / y


def adapt(source, dest):
    bradford = np.array([[.8951, .2664, -.1614], [-.7502, 1.7135, .0367], [.0389, -.0685, 1.0296]])
    scale = (bradford @ dest) / (bradford @ source)
    return np.linalg.solve(bradford, np.diag(scale) @ bradford)


def camera(tags):
    # moondng selects one calibration, preferring D65. No illuminant interpolation.
    def rank(index):
        light = tags.valueof(f"CalibrationIlluminant{index}")
        return (light == 21, light in (1, 9, 10, 11, 20, 22, 23), light not in (3, 17))

    i = max((1, 2), key=rank) if "ColorMatrix2" in tags else 1
    calibration = np.diag(numbers(tags, "AnalogBalance", [1, 1, 1]))
    if tags.valueof("CameraCalibrationSignature") == tags.valueof("ProfileCalibrationSignature"):
        calibration = calibration @ numbers(tags, f"CameraCalibration{i}", np.eye(3)).reshape(3, 3)
    xyz_to_camera = calibration @ numbers(tags, f"ColorMatrix{i}").reshape(3, 3)
    neutral = numbers(tags, "AsShotNeutral")
    if not neutral.size:
        neutral = xyz_to_camera @ xyz(*numbers(tags, "AsShotWhiteXY"))
    neutral /= neutral[1]

    # DNG 1.7.1 pp. 101-103. Transform *unbalanced* camera RGB to XYZ D50.
    forward = numbers(tags, f"ForwardMatrix{i}")
    if forward.size:
        ref = np.linalg.inv(calibration)
        to_xyz = forward.reshape(3, 3) @ np.diag(1 / (ref @ neutral)) @ ref
    else:
        to_xyz = np.linalg.inv(xyz_to_camera)
    d50, d65 = xyz(.34567, .35850), xyz(.3127, .3290)
    to_d50 = adapt(to_xyz @ neutral, d50) @ to_xyz  # includes ForwardMatrix rounding
    primaries = np.column_stack([xyz(.64, .33), xyz(.30, .60), xyz(.15, .06)])
    srgb_to_xyz = primaries @ np.diag(np.linalg.solve(primaries, d65))
    transform = np.linalg.solve(srgb_to_xyz, adapt(d50, d65) @ to_d50)
    ev = sum(numbers(tags, tag, [0])[0] for tag in ("BaselineExposure", "BaselineExposureOffset"))
    return 1 / neutral, transform * np.exp2(ev)


def bilinear(signal, color):
    # Normalized convolution on sparse color planes. A one-pixel border gives
    # access to samples outside DefaultCrop. Missing ActiveArea neighbors have
    # zero weight, even at corners.
    def convolve(a, green):
        rows = a[:, :-2] + a[:, 1:-1] + a[:, 2:]
        outer = a[:, 1:-1] if green else rows
        return rows[1:-1] + outer[:-2] + outer[2:]

    rgb = []
    for c in range(3):
        mask = (color == c).astype(np.uint8)
        rgb.append(convolve(signal * mask, c == 1) / convolve(mask, c == 1))
    return np.stack(rgb, axis=-1)


def natural(rgb):
    y = np.clip(rgb @ [.2126, .7152, .0722], 0, 1)[..., None]
    scale = (2 + y) / (1 + 2 * y)
    mapped = rgb * scale
    luma = y * scale
    # Reduce saturation until the peak fits. A mapped luma of 1 is white.
    room = 1 - luma
    excess = np.maximum(mapped.max(axis=-1, keepdims=True) - 1, 0)
    sat = np.divide(room, room + excess, out=np.zeros_like(room), where=room > 0)
    v = np.clip(luma + sat * (mapped - luma), 0, 1)
    return np.where(v <= .0031308, 12.92 * v, 1.055 * v ** (1 / 2.4) - .055)


def read_ppm16(ppm, w, h):
    header = f"P6\n{w} {h}\n65535\n".encode()
    with ppm.open("rb") as f:
        if f.read(len(header)) != header or ppm.stat().st_size != len(header) + w * h * 6:
            raise ValueError(f"{ppm.name}: expected {w}x{h} RGB16 PPM")
    return np.memmap(ppm, dtype=">u2", mode="r", offset=len(header), shape=(h, w, 3))


def compare_libraw(path, folder, image, width, height, x0, y0):
    # For the current fixtures LibRaw emits ActiveArea, without DefaultCrop.
    # Require that geometry before comparing. Use the same unrotated crop.
    ppm = folder / "libraw.ppm"
    subprocess.run(["dcraw_emu", "-w", "+M", "-4", "-q", "0", "-o", "1",
                    "-t", "0", "-Z", ppm, path], check=True)
    other = read_ppm16(ppm, width, height)
    h, w = image.shape[:2]
    reference = other[y0:y0 + h, x0:x0 + w]
    weights = np.array([.2126, .7152, .0722]) / 65535
    a, b = image @ weights, reference @ weights
    correlation = np.corrcoef(a.ravel(), b.ravel())[0, 1]
    if not np.isfinite(correlation):
        raise ValueError("undefined luminance correlation")
    # Signed subtraction is important even though both inputs are uint16.
    errors = [np.abs(image[..., c].astype(float) - reference[..., c]).mean() / 65535
              for c in range(3)]
    print(f"  LibRaw comparison: corr(Y)={correlation:.6f} "
          f"mean Y={a.mean():.5f}/{b.mean():.5f} mean abs RGB={np.mean(errors):.5f}")


def render(cli, path, folder, w, h, orientation):
    if orientation >= 5:
        w, h = h, w
    outputs = {}
    for stage in ("sensor", "demosaic", "balanced", "srgb"):
        ppm = folder / f"{stage}.ppm"
        subprocess.run([cli, "develop", path, ppm, "--stage", stage, "--tone", "linear",
                        "--bits", "16"], check=True)
        outputs[stage] = read_ppm16(ppm, w, h)
    png = folder / "default.png"
    subprocess.run([cli, "develop", path, png], check=True)
    with png.open("rb") as f, Image.open(png) as im:
        if (im.format, im.mode, im.size, f.read(26)[24:26]) != ("PNG", "RGB", (w, h), b"\x08\x02"):
            raise ValueError(f"expected {w}x{h} RGB8 PNG")
        outputs["default"] = np.asarray(im)
    # Undo TIFF orientation on the decoded files to compare in sensor coordinates.
    for name, a in outputs.items():
        if orientation >= 5:
            a = a.swapaxes(0, 1)
        if orientation in (3, 4, 6, 7):
            a = a[::-1]
        if orientation in (2, 3, 7, 8):
            a = a[:, ::-1]
        outputs[name] = a
    return outputs


def verify(cli, path, folder, libraw=False):
    with tifffile.TiffFile(path) as tif:
        root = tif.pages[0]
        raw = root if root.photometric == 32803 else next(
            p for p in root.pages if p.photometric == 32803)
        tags = raw.tags
        top, left, bottom, right = tags.valueof("ActiveArea", (0, 0, *raw.shape))
        active = raw.asarray()[top:bottom, left:right]
        height, width = active.shape
        origin = numbers(tags, "DefaultCropOrigin", [0, 0])
        size = numbers(tags, "DefaultCropSize", [width, height])
        x0, y0 = np.floor(origin + .5).astype(int)
        x1, y1 = np.floor(origin + size + .5).astype(int)
        cfa = np.frombuffer(tags.valueof("CFAPattern"), np.uint8).reshape(2, 2)
        repeat = tags.valueof("BlackLevelRepeatDim", (1, 1))
        black = numbers(tags, "BlackLevel", [0]).reshape(repeat)
        white = tags.valueof("WhiteLevel", 65535)
        gains, matrix = camera(root.tags)
        orientation = root.tags.valueof("Orientation", tags.valueof("Orientation", 1))
        expected = {
            "ifd_offset": raw.offset, "width": raw.imagewidth, "height": raw.imagelength,
            "bits": raw.bitspersample, "little_endian": tif.byteorder == "<",
            "strip_count": len(raw.dataoffsets), "rows_per_strip": raw.rowsperstrip,
            "bayer": "".join("RGB"[c] for c in cfa.flat), "orientation": orientation,
            "active": dict(x=left, y=top, width=width, height=height),
            "crop": dict(x=left + x0, y=top + y0, width=x1 - x0, height=y1 - y0),
            "white": white, "black": np.tile(black, (2, 2))[:2, :2].ravel().tolist(),
        }
    info = json.loads(subprocess.check_output([cli, "info", path]))
    for name, value in expected.items():
        if info.get(name) != value:
            raise ValueError(f"info.{name}: got {info.get(name)}, expected {value}")
    outputs = render(cli, path, folder, x1 - x0, y1 - y0, orientation)
    worst = dict.fromkeys(outputs, 0.)
    rows = 64  # Bound temporary arrays to one strip, even for a full-size camera image.
    for start in range(y0, y1, rows):
        end = min(start + rows, y1)
        y, x = np.ogrid[start - 1:end + 1, x0 - 1:x1 + 1]
        valid = (y >= 0) & (y < height) & (x >= 0) & (x < width)
        color = np.where(valid, cfa[y % 2, x % 2], 3)
        samples = active[y.clip(0, height - 1), x.clip(0, width - 1)]
        # DNG p. 99 normalizes a Bayer plane with one common denominator.
        offset = black[y % black.shape[0], x % black.shape[1]]
        signal = np.clip((samples - offset) / (white - black.max()), 0, 1)
        rgb = bilinear(signal, color)
        srgb = rgb @ matrix.T
        stages = {"sensor": signal[1:-1, 1:-1, None], "demosaic": rgb, "balanced": rgb * gains,
                  "srgb": srgb, "default": natural(srgb)}
        for name, data in stages.items():
            actual = outputs[name][start - y0:end - y0]
            ideal = np.clip(data, 0, 1) * (255 if name == "default" else 65535)
            error = np.abs(actual - ideal)
            peak = error.max()
            # Compare to the real-valued code: one half-step for rounding,
            # plus 1e-6 of one code for floating-point evaluation order.
            if not (peak <= .500001):
                row, col, channel = np.unravel_index(error.argmax(), error.shape)
                raise ValueError(f"{name} at active ({x0+col},{start+row}) {'RGB'[channel]}: "
                                 f"got {actual[row, col]}, ideal {ideal[row, col]}, "
                                 f"error {peak:.8f}")
            worst[name] = max(worst[name], peak)
    summary = " ".join(f"{k}={v:.6f}" for k, v in worst.items())
    print(f"crop {x1-x0}x{y1-y0} orientation={orientation}, max |code-ideal|: {summary}")
    if libraw:
        compare_libraw(path, folder, outputs["srgb"], width, height, x0, y0)


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--libraw", action="store_true",
                        help="also report descriptive metrics against dcraw_emu linear sRGB")
    args = parser.parse_args()
    samples = [s for s in read_samples() if s["compression"] == "1"]
    if not samples:
        raise ValueError("no uncompressed samples in samples.tsv")
    for sample in samples:
        print(f"#{sample['id']}", end=" ", flush=True)
        path = sample_file(sample, args.cache, False)
        with tempfile.TemporaryDirectory() as folder:
            verify(args.cli.resolve(), path, Path(folder), args.libraw)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
