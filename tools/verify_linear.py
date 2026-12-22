#!/usr/bin/env python3
"""Compare CC0 LinearRaw DNGs with an independent NumPy reference.

Use the Python dependencies of verify_render.py and the verify_raw.py cache.
Run: python3 tools/verify_linear.py --cache /tmp/dngs --cli ./moondng
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
import tifffile

from render_reference import camera, gain_map, numbers, opcodes, profile_gain_table_map
from verify_raw import read_samples, sample_file
from verify_render import compare_strip, manual_edits, natural, render


def scan_info(tif, raw):
    """Read the short SOF3/SOS headers of the registered CC0 fixtures."""
    if raw.compression != 7:
        return None
    tif.filehandle.seek(raw.dataoffsets[0])
    hdr = tif.filehandle.read(min(4096, raw.databytecounts[0]))
    frame = hdr.index(b"\xff\xc3") + 4
    scan = hdr.index(b"\xff\xda") + 4
    params = scan + 1 + hdr[scan] * 2
    return {"precision": hdr[frame], "components": hdr[frame + 5],
            "predictor": hdr[params], "point_transform": hdr[params + 2] & 15}


def check_warning(cli, path, folder, count):
    """Require both decode commands to report the count seen by imagecodecs."""
    for command, name in [("raw", "codes.raw"), ("develop", "image.ppm")]:
        dest = folder / name
        result = subprocess.run([cli, command, path, dest], check=True, capture_output=True, text=True)
        if f"preserved {count} LinearRaw codes above SOF3 precision" not in result.stderr:
            raise ValueError(f"{command} did not warn about {count} over-precision codes")
        dest.unlink()


def verify(cli, path, folder):
    with tifffile.TiffFile(path) as tif:
        root = tif.pages[0]
        raw = root if root.photometric == 34892 else next(
            p for p in root.pages if p.photometric == 34892 and p.subfiletype == 0)
        tags = raw.tags
        top, left, bottom, right = tags.valueof("ActiveArea", (0, 0, *raw.shape[:2]))
        width, height = right - left, bottom - top
        origin = numbers(tags, "DefaultCropOrigin", [0, 0])
        size = numbers(tags, "DefaultCropSize", [width, height])
        x0, y0 = np.floor(origin + .5).astype(int)
        x1, y1 = np.floor(origin + size + .5).astype(int)
        orientation = root.tags.valueof("Orientation", tags.valueof("Orientation", 1))
        table = np.asarray(tags.valueof("LinearizationTable", ()), dtype=np.uint16)
        repeat = tags.valueof("BlackLevelRepeatDim", (1, 1))
        black = numbers(tags, "BlackLevel", np.zeros((*repeat, 3))).reshape(*repeat, 3)
        white = numbers(tags, "WhiteLevel", [(1 << raw.bitspersample) - 1] * 3)
        dims, lookup = [], None
        curves = tags.get(52525, root.tags.get(52525))
        if curves is not None and 52544 not in root.tags:
            dims, lookup = profile_gain_table_map(curves.value, tif.byteorder, width, height)
            _, unmapped = camera(root.tags)
        maps = [(flags, payload) for op, flags, payload in opcodes(tags, 51009) if op == 9]
        scan = scan_info(tif, raw)
        expected = {
            "profile_gain_dims": dims,
            "first_sof3": scan, "gain_map_count": len(maps),
            "lens_optional": any(flags & 1 for flags, _ in maps),
            "lens_required": any(not flags & 1 for flags, _ in maps),
            "ifd_offset": raw.offset, "width": raw.imagewidth, "height": raw.imagelength,
            "bits": raw.bitspersample, "little_endian": tif.byteorder == "<",
            "compression": raw.compression, "linearization_entries": table.size,
            "strip_count": 0 if raw.is_tiled else len(raw.dataoffsets),
            "rows_per_strip": 0 if raw.is_tiled else min(raw.rowsperstrip, raw.imagelength),
            "tile_width": raw.tilewidth, "tile_height": raw.tilelength,
            "tile_count": len(raw.dataoffsets) if raw.is_tiled else 0,
            "samples_per_pixel": 3, "bayer": "NoCFA", "orientation": orientation,
            "active": dict(x=left, y=top, width=width, height=height),
            "crop": dict(x=left + x0, y=top + y0, width=x1 - x0, height=y1 - y0),
            "black": np.broadcast_to(black, (2, 2, 3)).ravel().tolist(),
            "white": white[0], "white_levels": white.tolist(),
            "hue_sat_maps": sum(f"ProfileHueSatMapData{i}" in root.tags for i in (1, 2)),
        }
        info = json.loads(subprocess.check_output([cli, "info", path]))
        for key, value in expected.items():
            if info.get(key) != value:
                raise ValueError(f"info.{key}: got {info.get(key)}, expected {value}")
        gains, to_srgb = camera(root.tags, profile_gain=lookup)
        manual_gains, manual_srgb = camera(root.tags, 4500, 17, profile_gain=lookup)
        stored = raw.asarray(maxworkers=1)
        if scan and scan["precision"] < 16:
            over = np.count_nonzero(stored >= (1 << scan["precision"]))
            if over:
                check_warning(cli, path, folder, over)
        active = stored[top:bottom, left:right]

    outputs = render(cli, path, folder, x1 - x0, y1 - y0, orientation, True, False,
                     rgb=True, bypass_gain=lookup is not None)
    worst = dict.fromkeys(outputs, 0.)
    # DNG 1.7.1 p. 99: normalize each plane independently, in ActiveArea coordinates.
    # The Samsung fixtures have four maps with gain 1 everywhere.
    varied = [p for _, p in maps if np.any(np.frombuffer(p, ">f4", offset=76) != 1)]
    span = white - black.max(axis=(0, 1))
    for start in range(y0, y1, 64):
        end = min(start + 64, y1)
        y, x = np.ogrid[start:end, x0:x1]
        codes = active[start:end, x0:x1]
        if table.size:
            codes = np.take(table, codes, mode="clip")
        rgb = np.clip((codes - black[y % repeat[0], x % repeat[1]]) / span, 0, 1)
        for payload in varied:
            gain_map(rgb, payload, (height, width), start, x0, [1, 1, 1])
        balanced = rgb * gains
        srgb = to_srgb(balanced, x, y)
        stages = {"sensor": rgb, "demosaic": rgb, "balanced": balanced,
                  "srgb": srgb, "default": natural(srgb),
                  "manual": manual_edits(manual_srgb(rgb * manual_gains, x, y))}
        if lookup is not None:
            stages["unmapped"] = unmapped(balanced)
        compare_strip(outputs, stages, worst, start, x0, y0)
    summary = " ".join(f"{k}={v:.6f}" for k, v in worst.items())
    print(f"crop {x1-x0}x{y1-y0} orientation={orientation}, max |code-ideal|: {summary}")


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--cli", required=True, type=Path)
    samples = [s for s in read_samples() if s["expected"] in ("rgb", "rgb-lut")]
    if not samples:
        raise ValueError("no LinearRaw samples in samples.tsv")
    parser.add_argument("--sample", choices=[s["id"] for s in samples], action="append",
                        help="restrict to a camera file, repeat for several")
    args = parser.parse_args()
    for sample in samples:
        if args.sample and sample["id"] not in args.sample:
            continue
        print(f"#{sample['id']}", end=" ", flush=True)
        path = sample_file(sample, args.cache, False)
        with tempfile.TemporaryDirectory() as folder:
            verify(args.cli.resolve(), path, Path(folder))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
