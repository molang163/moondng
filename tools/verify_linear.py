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

import imagecodecs
import numpy as np
import tifffile

from render_reference import camera, gain_map, numbers, opcodes, polynomial, profile_gain_table_map
from verify_raw import read_samples, sample_file
from verify_render import (check_damaged_main, compare_strip, default_render, manual_edits,
                           read_ppm16, render)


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


def check_strips(cli, folder, strips, rows, expected):
    """Repackage intact JPEG streams with no color edits or camera curves."""
    path = folder / "strips.dng"
    # Write three color planes, then identify them as LinearRaw. Otherwise
    # tifffile describes G and B as TIFF ExtraSamples.
    tifffile.imwrite(path, iter(strips), shape=expected.shape, dtype="u1", rowsperstrip=rows,
                     compression=34892, photometric="rgb", planarconfig="contig", metadata=None,
                     extratags=[(50706, "B", 4, (1, 4, 0, 0), False)])
    with tifffile.TiffFile(path, mode="r+") as tif:
        tif.pages[0].tags[262].overwrite(34892)
    info = json.loads(subprocess.check_output([cli, "info", path]))
    if info["strip_count"] != len(strips) or info["rows_per_strip"] != rows:
        raise ValueError("lost JPEG strip boundaries")
    out = folder / "strips.raw"
    subprocess.run([cli, "raw", path, out], check=True)
    np.testing.assert_array_equal(np.fromfile(out, "<u2").reshape(expected.shape), expected)
    out.unlink()
    ppm = folder / "strips.ppm"
    subprocess.run([cli, "develop", path, ppm, "--stage", "sensor",
                    "--tone", "linear", "--bits", "16"], check=True)
    h, w, _ = expected.shape
    np.testing.assert_array_equal(read_ppm16(ppm, w, h), expected.astype(np.uint16) * 257)
    ppm.unlink()


def check_sampling(cli, folder):
    """Odd-size MCUs, horizontal/vertical chroma filters and direct RGB."""
    rgb = np.random.default_rng(572).integers(0, 256, (27, 37, 3), dtype=np.uint8)
    for mode in ("444", "422", "440", "420", "411", "RGB"):
        options = {"outcolorspace": "RGB"} if mode == "RGB" else {"subsampling": mode}
        strips = [imagecodecs.jpeg_encode(block, **options) for block in (rgb[:16], rgb[16:])]
        expected = np.concatenate([imagecodecs.jpeg_decode(s) for s in strips])
        check_strips(cli, folder, strips, 16, expected)


def verify(cli, path, folder):
    with tifffile.TiffFile(path) as tif:
        root = tif.pages[0]
        raw = root if root.photometric == 34892 else next(
            p for p in root.pages if p.photometric == 34892 and p.subfiletype == 0)
        if raw.compression == 34892:
            check_damaged_main(cli, path, folder, root, raw)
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
        dims, lookup = profile_gain_table_map(root.tags, tags, tif.byteorder, width, height)
        if lookup is not None:
            _, unmapped = camera(root.tags)
        ops = [(op, flags, p) for op, flags, p in opcodes(tags, 51009) if op in (8, 9)]
        scan = scan_info(tif, raw)
        expected = {
            "profile_gain_dims": dims,
            "first_sof3": scan, "gain_map_count": sum(op == 9 for op, _, _ in ops),
            "polynomial_count": sum(op == 8 for op, _, _ in ops),
            "lens_optional": any(flags & 1 for _, flags, _ in ops),
            "lens_required": any(not flags & 1 for _, flags, _ in ops),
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
        display = default_render(root.tags, lookup)
        manual_gains, manual_srgb = camera(root.tags, 4500, 17, profile_gain=lookup)
        stored = raw.asarray(maxworkers=1)
        if raw.compression == 34892:
            # Take the leftmost two vertically adjacent tiles verbatim.
            # This exercises strip layout with real payloads, not a new capture.
            strips = []
            for i in (0, (raw.imagewidth + raw.tilewidth - 1) // raw.tilewidth):
                tif.filehandle.seek(raw.dataoffsets[i])
                strips.append(tif.filehandle.read(raw.databytecounts[i]))
            check_strips(cli, folder, strips, raw.tilelength,
                         stored[:2 * raw.tilelength, :raw.tilewidth])
            print("repacked strips match,", end=" ", flush=True)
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
    varied = [(op, p) for op, _, p in ops
              if op == 8 or np.any(np.frombuffer(p, ">f4", offset=76) != 1)]
    span = white - black.max(axis=(0, 1))
    for start in range(y0, y1, 64):
        end = min(start + 64, y1)
        y, x = np.ogrid[start:end, x0:x1]
        codes = active[start:end, x0:x1]
        if table.size:
            codes = np.take(table, codes, mode="clip")
        rgb = np.clip((codes - black[y % repeat[0], x % repeat[1]]) / span, 0, 1)
        for op, payload in varied:
            if op == 9:
                gain_map(rgb, payload, (height, width), start, x0, [1, 1, 1])
            else:
                (t, l, b, r, c, n, dy, dx), coeffs = polynomial(payload)
                mask = ((y >= t) & (y < b) & ((y-t) % dy == 0)
                        & (x >= l) & (x < r) & ((x-l) % dx == 0))
                target = rgb[:, :, c:c+n]
                target[mask] = np.polynomial.polynomial.polyval(target[mask], coeffs).clip(0, 1)
        balanced = rgb * gains
        stages = {"sensor": rgb, "demosaic": rgb, "balanced": balanced,
                  "srgb": to_srgb(balanced, x, y), "default": display(balanced, x, y),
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
    samples = [s for s in read_samples() if s["expected"].startswith("rgb")]
    if not samples:
        raise ValueError("no LinearRaw samples in samples.tsv")
    parser.add_argument("--sample", choices=[s["id"] for s in samples], action="append",
                        help="restrict to a camera file, repeat for several")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as folder:
        check_sampling(args.cli.resolve(), Path(folder))
        print("synthetic sequential JPEG strips: 444, 422, 440, 420, 411 and RGB match")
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
