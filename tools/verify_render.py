#!/usr/bin/env python3
"""Compare every rendered pixel with a NumPy reference for CC0 Bayer DNGs.

Prepare the cache with verify_raw.py --fetch-only. Requires numpy, tifffile, imagecodecs, Pillow and LibRaw.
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

from verify_raw import read_samples, sample_file, build_reference
from render_reference import bilinear, camera, correct_bayer, malvar, numbers, opcodes, repair, shading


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


def render(cli, path, folder, w, h, orientation, advanced):
    if orientation >= 5:
        w, h = h, w
    outputs = {}
    for stage in ("sensor", "demosaic", "balanced", "srgb"):
        ppm = folder / f"{stage}.ppm"
        subprocess.run([cli, "develop", path, ppm, "--stage", stage, "--tone", "linear",
                        "--bits", "16"], check=True)
        outputs[stage] = read_ppm16(ppm, w, h)
    if advanced:
        ppm = folder / "manual.ppm"
        subprocess.run([cli, "develop", path, ppm, "--algorithm", "malvar", "--temperature",
                        "4500", "--tint", "17", "--tone", "linear", "--bits", "16"], check=True)
        outputs["manual"] = read_ppm16(ppm, w, h)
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


def verify(cli, path, folder, reference, advanced=False, libraw=False):
    with tifffile.TiffFile(path) as tif:
        root = tif.pages[0]
        raw = root if root.photometric == 32803 else next(
            p for p in root.pages if p.photometric == 32803)
        tags = raw.tags
        top, left, bottom, right = tags.valueof("ActiveArea", (0, 0, *raw.shape))
        if raw.compression == 7 and root.tags.valueof("DNGVersion")[:2] == b"\x01\x00":
            # Legacy category 16 has 16 following bits, unlike T.81 and imagecodecs.
            data = subprocess.check_output([reference, path, "-", "--stored"])
            stored = np.frombuffer(data, dtype=np.uint16).reshape(raw.shape)
        else:
            stored = raw.asarray()
        active = repair(stored, tags, (top, left, bottom, right))
        table = tags.valueof("LinearizationTable")
        if table is not None:
            active = np.take(np.asarray(table, dtype=np.uint16), active, mode="clip")
        del stored
        height, width = active.shape
        origin = numbers(tags, "DefaultCropOrigin", [0, 0])
        size = numbers(tags, "DefaultCropSize", [width, height])
        x0, y0 = np.floor(origin + .5).astype(int)
        x1, y1 = np.floor(origin + size + .5).astype(int)
        cfa = np.frombuffer(tags.valueof("CFAPattern"), np.uint8).reshape(2, 2)
        repeat = tags.valueof("BlackLevelRepeatDim", (1, 1))
        black = numbers(tags, "BlackLevel", [0]).reshape(repeat)
        white = tags.valueof("WhiteLevel", (1 << raw.bitspersample) - 1)
        signal = active.astype(float)
        for (row, col), offset in np.ndenumerate(black):
            signal[row::black.shape[0], col::black.shape[1]] -= offset
        del active
        signal /= white - black.max()
        np.clip(signal, 0, 1, out=signal)
        correct_bayer(signal, tags)
        effects = list(opcodes(tags, 51022))
        radial = [payload for op, _, payload in effects if op == 3]
        if any(op != 3 and not flags & 1 for op, flags, _ in effects):
            raise ValueError("unsupported required RGB opcode in test")
        if advanced:
            manual_gains, manual_matrix = camera(root.tags, 4500, 17)
        gains, matrix = camera(root.tags)
        orientation = root.tags.valueof("Orientation", tags.valueof("Orientation", 1))
        expected = {
            "ifd_offset": raw.offset, "width": raw.imagewidth, "height": raw.imagelength,
            "bits": raw.bitspersample, "little_endian": tif.byteorder == "<",
            "compression": raw.compression, "linearization_entries": 0 if table is None else len(table),
            "gain_map_count": sum(op == 9 for op, _, _ in opcodes(tags, 51009)),
            "vignette_count": len(radial),
            "strip_count": 0 if raw.is_tiled else len(raw.dataoffsets),
            "rows_per_strip": min(raw.rowsperstrip, raw.imagelength) if not raw.is_tiled else 0,
            "tile_width": raw.tilewidth, "tile_height": raw.tilelength,
            "tile_count": len(raw.dataoffsets) if raw.is_tiled else 0,
            "bayer": "".join("RGB"[c] for c in cfa.flat), "orientation": orientation,
            "active": dict(x=left, y=top, width=width, height=height),
            "crop": dict(x=left + x0, y=top + y0, width=x1 - x0, height=y1 - y0),
            "white": white, "black": np.tile(black, (2, 2))[:2, :2].ravel().tolist(),
        }
    info = json.loads(subprocess.check_output([cli, "info", path]))
    for name, value in expected.items():
        if info.get(name) != value:
            raise ValueError(f"info.{name}: got {info.get(name)}, expected {value}")
    outputs = render(cli, path, folder, x1 - x0, y1 - y0, orientation, advanced)
    worst = dict.fromkeys(outputs, 0.)
    rows = 64  # Bound temporary arrays to one strip, even for a full-size camera image.
    for start in range(y0, y1, rows):
        end = min(start + rows, y1)
        y, x = np.ogrid[start - 2:end + 2, x0 - 2:x1 + 2]
        valid = (y >= 0) & (y < height) & (x >= 0) & (x < width)
        color = np.where(valid, cfa[y % 2, x % 2], 3)
        plane = signal[y.clip(0, height - 1), x.clip(0, width - 1)]
        rgb = bilinear(plane[1:-1, 1:-1], color[1:-1, 1:-1])
        yi, xi = np.ogrid[start:end, x0:x1]
        if advanced:
            inside = (yi >= 2) & (yi + 2 < height) & (xi >= 2) & (xi + 2 < width)
            balanced = plane * np.append(manual_gains, 0)[color]
            mhc = malvar(balanced, color, inside)
        for payload in radial:
            scale = shading(payload, yi, xi, height, width)
            rgb = np.clip(rgb * scale, 0, 1)
            if advanced:
                mhc = np.clip(mhc * scale, 0, manual_gains)
        srgb = (rgb * gains) @ matrix.T
        stages = {"sensor": signal[start:end, x0:x1, None], "demosaic": rgb,
                  "balanced": rgb * gains, "srgb": srgb, "default": natural(srgb)}
        if advanced:
            stages["manual"] = mhc @ manual_matrix.T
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
    samples = [s for s in read_samples() if s["expected"] != "lossy"]
    parser.add_argument("--sample", choices=[s["id"] for s in samples], action="append",
                        help="restrict to a camera file, repeat for several")
    parser.add_argument("--advanced", action="store_true",
                        help="also check Malvar with manual 4500 K, +17 tint in linear RGB16")
    args = parser.parse_args()
    if not samples:
        raise ValueError("no supported samples in samples.tsv")
    with tempfile.TemporaryDirectory() as build:
        reference = build_reference(Path(build))
        for sample in samples:
            if args.sample and sample["id"] not in args.sample:
                continue
            print(f"#{sample['id']}", end=" ", flush=True)
            path = sample_file(sample, args.cache, False)
            with tempfile.TemporaryDirectory() as folder:
                verify(args.cli.resolve(), path, Path(folder), reference, args.advanced, args.libraw)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
