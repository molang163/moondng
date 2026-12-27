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
from test_cli import fixture
from render_reference import (camera, camera_strip, correct_bayer, numbers, opcodes, repair,
                              profile_gain_table_map, rgb_opcodes, srgb_encode)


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
    return srgb_encode(v)


def default_render(tags, profile_gain=None):
    _, transform = camera(tags, profile_gain=profile_gain, display=True)
    has_curve = 50940 in tags

    def render(balanced, x, y):
        srgb = transform(np.minimum(balanced, 1), x, y)
        return srgb_encode(srgb.clip(0, 1)) if has_curve else natural(srgb)

    return render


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


def render(cli, path, folder, w, h, orientation, advanced, ahd, *, rgb=False, bypass_gain=False):
    if orientation >= 5:
        w, h = h, w
    outputs = {}
    for stage in ("sensor", "demosaic", "balanced", "srgb"):
        ppm = folder / f"{stage}.ppm"
        subprocess.run([cli, "develop", path, ppm, "--stage", stage, "--tone", "linear",
                        "--bits", "16"], check=True)
        outputs[stage] = read_ppm16(ppm, w, h)
    if bypass_gain:
        ppm = folder / "unmapped.ppm"
        subprocess.run([cli, "develop", path, ppm, "--tone", "linear", "--bits", "16",
                        "--profile-gain", "off"], check=True)
        outputs["unmapped"] = read_ppm16(ppm, w, h)
    if advanced:
        ppm = folder / "manual.ppm"
        algorithm = "bilinear" if rgb else "malvar"
        subprocess.run([cli, "develop", path, ppm, "--algorithm", algorithm, "--temperature",
                        "4500", "--tint", "17", "--exposure", "-0.5", "--brightness", "0.25",
                        "--saturation", "1.2", "--tone", "linear", "--bits", "16"], check=True)
        outputs["manual"] = read_ppm16(ppm, w, h)
    if ahd:
        ppm = folder / "ahd.ppm"
        subprocess.run([cli, "develop", path, ppm, "--stage", "demosaic", "--algorithm",
                        "ahd", "--tone", "linear", "--bits", "16"], check=True)
        outputs["ahd"] = read_ppm16(ppm, w, h)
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


def manual_edits(srgb):
    """-0.5 EV, +0.25 brightness and 1.2 saturation in linear light."""
    value = srgb / np.sqrt(2)
    y = (value @ [.2126, .7152, .0722])[..., None]
    a = y.clip(0, 1)
    scale = 1 / (a + (1 - a) / np.sqrt(2))
    return (1.2*value - 0.2*y) * scale


def compare_strip(outputs, stages, worst, start, x0, y0):
    for name, data in stages.items():
        actual = outputs[name][start - y0:start - y0 + len(data)]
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


def check_damaged_main(cli, path, folder, root, raw):
    # Keep the first IFD untouched and damage the final main-image tile.
    offset, size = raw.dataoffsets[-1], raw.databytecounts[-1]
    original = path.read_bytes()
    sos = original.index(b"\xff\xda", offset, offset + size) + 2
    entropy = sos + int.from_bytes(original[sos:sos+2], "big")
    damaged = folder / "damaged.dng"
    # Both lossy fixtures put their final tile after all the previews.
    edits = [(offset, b"JPEG"), (entropy, b"JPEG")]
    if raw.compression == 34892:
        edits.append((offset + size - 1, b"outside file"))
    for pos, reason in edits:
        damaged.write_bytes(original[:pos] + b"\xff\xd9" + original[pos+2:]
                            if pos in (offset, entropy) else original[:pos])
        with tifffile.TiffFile(damaged) as f:
            if not np.array_equal(root.asarray(), f.pages[0].asarray()):
                raise ValueError("test damage did not preserve the preview")
        commands = [["raw", damaged, folder / "bad.raw"], ["develop", damaged, folder / "bad.png"]]
        if pos != entropy:  # info reads the tile header, not the coded samples
            commands.insert(0, ["info", damaged])
        for command in commands:
            result = subprocess.run([cli, *command], capture_output=True)
            if (result.returncode != 1 or reason not in result.stderr or result.stdout or
                    (len(command) == 3 and command[2].exists())):
                raise ValueError(f"{command[0]}: expected damaged tile rejection at byte {pos}, "
                                 f"exit={result.returncode}: {result.stderr!r}")
    print(f"intact preview, {len(edits)} damaged main tiles rejected,", end=" ", flush=True)


def verify(cli, path, folder, reference, advanced=False, libraw=False, ahd=False, *, stored=None):
    with tifffile.TiffFile(path) as tif:
        root = tif.pages[0]
        raw = root if root.photometric == 32803 else next(
            p for p in root.pages if p.photometric == 32803)
        if raw.is_tiled and raw.compression == 7 and root.compression == 1:
            check_damaged_main(cli, path, folder, root, raw)
        tags = raw.tags
        top, left, bottom, right = tags.valueof("ActiveArea", (0, 0, *raw.shape))
        if stored is not None:
            # Independent sample decoder supplied by verify_storage (FP24).
            if stored.shape != raw.shape:
                raise ValueError("reference raster does not match the CFA dimensions")
        elif raw.compression == 7 and root.tags.valueof("DNGVersion")[:2] == b"\x01\x00":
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
        warp, effects, lens_flags = rgb_opcodes(tags)
        points = rects = 0
        marker = None
        for op, flags, payload in opcodes(tags, 51008):
            if op in (3, 4, 5):
                lens_flags.append(flags)
            if op in (4, 5):
                if op == 4:
                    marker = int.from_bytes(payload[:4], 'big')
                else:
                    points, rects = map(int, np.frombuffer(payload, ">u4", count=2, offset=4))
        lens_flags.extend(flags for op, flags, _ in opcodes(tags, 51009) if op == 9)
        dims, lookup = profile_gain_table_map(root.tags, tags, tif.byteorder, width, height)
        if lookup is not None:
            _, unmapped = camera(root.tags)
        manual_gains = None
        if advanced:
            manual_gains, manual_srgb = camera(root.tags, 4500, 17, profile_gain=lookup)
        gains, to_srgb = camera(root.tags, profile_gain=lookup)
        display = default_render(root.tags, lookup)
        orientation = root.tags.valueof("Orientation", tags.valueof("Orientation", 1))
        if orientation == 9:
            orientation = 1  # Unknown, display the stored order.
        expected = {
            "profile_gain_dims": dims,
            "ifd_offset": raw.offset, "width": raw.imagewidth, "height": raw.imagelength,
            "bits": raw.bitspersample, "little_endian": tif.byteorder == "<",
            "compression": raw.compression, "linearization_entries": 0 if table is None else len(table),
            "hue_sat_maps": sum(f"ProfileHueSatMapData{i}" in root.tags for i in (1, 2, 3)),
            "bad_pixel_constant": marker, "bad_point_count": points, "bad_rect_count": rects,
            "gain_map_count": sum(op == 9 for op, _, _ in opcodes(tags, 51009)),
            "vignette_count": sum(op == 3 for op, _ in effects),
            "warp_planes": len(warp[0]) if warp is not None else 0,
            "rgb_gain_map_count": sum(op == 9 for op, _ in effects),
            "lens_required": any(not f & 1 for f in lens_flags),
            "lens_optional": any(f & 1 for f in lens_flags),
            "recovered_strip_size": (raw.compression == 1 and raw.bitspersample == 16
                                     and not raw.is_tiled and len(raw.databytecounts) == 1
                                     and raw.databytecounts[0] != raw.size * 2),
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
        if info.get(name) != value or (name == "hue_sat_maps" and type(info[name]) is not int):
            raise ValueError(f"info.{name}: got {info.get(name)}, expected {value}")
    outputs = render(cli, path, folder, x1 - x0, y1 - y0, orientation, advanced, ahd,
                     bypass_gain=lookup is not None)
    worst = dict.fromkeys(outputs, 0.)
    rows = 64  # Bound temporary arrays to one strip, even for a full-size camera image.
    for start in range(y0, y1, rows):
        end = min(start + rows, y1)
        images = camera_strip(signal, cfa, manual_gains, warp, effects, start, end, x0, x1, ahd)
        rgb = images[0]
        y, x = np.ogrid[start:end, x0:x1]
        balanced = rgb * gains
        stages = {"sensor": signal[start:end, x0:x1, None], "demosaic": rgb,
                  "balanced": balanced, "srgb": to_srgb(balanced, x, y),
                  "default": display(balanced, x, y)}
        if lookup is not None:
            stages["unmapped"] = unmapped(balanced)
        if advanced:
            stages["manual"] = manual_edits(manual_srgb(images[1], x, y))
        if ahd:
            stages["ahd"] = images[-1]
        compare_strip(outputs, stages, worst, start, x0, y0)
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
    samples = [s for s in read_samples() if s["expected"] in ("ok", "lut")]
    parser.add_argument("--sample", choices=[s["id"] for s in samples], action="append",
                        help="restrict to a camera file, repeat for several")
    parser.add_argument("--shard", nargs=2, type=int, metavar=("INDEX", "COUNT"),
                        help="run one zero-based partition of the selected camera files")
    parser.add_argument("--advanced", action="store_true",
                        help="also check Malvar with 4500 K, +17 tint, -0.5 EV, +0.25 brightness and 1.2 saturation in RGB16")
    parser.add_argument("--ahd", action="store_true",
                        help="also check adaptive interpolation in unbalanced linear RGB16")
    args = parser.parse_args()
    if args.sample:
        samples = [s for s in samples if s["id"] in args.sample]
    if args.shard:
        index, count = args.shard
        if not 0 <= index < count:
            parser.error("--shard requires 0 <= INDEX < COUNT")
        # Stable across changes to the manifest order.
        samples = [s for s in samples if int(s["id"]) % count == index]
    if not samples:
        parser.error("no supported samples in this selection")
    with tempfile.TemporaryDirectory() as build:
        reference = build_reference(Path(build))
        # All real 52525 fixtures here are LinearRaw. Also cover the Bayer path.
        gain = Path(build) / "gain.dng"
        gain.write_bytes(fixture(profile_gain=True))
        print("Synthetic Bayer + profile gain:", end=" ", flush=True)
        verify(args.cli.resolve(), gain, Path(build), reference, advanced=True)
        for sample in samples:
            print(f"#{sample['id']}", end=" ", flush=True)
            path = sample_file(sample, args.cache, False)
            with tempfile.TemporaryDirectory() as folder:
                verify(args.cli.resolve(), path, Path(folder), reference, args.advanced, args.libraw, args.ahd)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
