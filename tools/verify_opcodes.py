#!/usr/bin/env python3
"""Check opcode domains and trim order using synthetic LinearRaw and CFA DNGs."""
import argparse
from pathlib import Path
from struct import pack
import subprocess
import sys
import tempfile

import numpy as np
import tifffile

from verify_render import compare_strip, read_ppm16
from verify_sensor import rational


def write(path, image, lists, extra=()):
    cfa = any(tag[0] == 33421 for tag in extra)
    tags = [(50706, "B", 4, (1, 7, 1, 0), False),
            (50708, "s", 0, "moondng opcode test", False), *extra]
    if image.ndim == 3 or cfa:
        tags += [(50721, "2i", 9, rational(np.eye(3), 1), False),
                 (50778, "H", 1, 21, False), (50728, "2I", 3, (3, 4, 1, 1, 4, 5), False)]
    for tag, records in lists.items():
        data = pack(">I", len(records)) + b"".join(records)
        tags.append((tag, 7, len(data), data, False))
    if cfa:
        tifffile.imwrite(path, image, metadata=None, extratags=tags, photometric="cfa")
        return
    tifffile.imwrite(path, image, metadata=None, extratags=tags,
                     photometric="rgb" if image.ndim == 3 else "minisblack")
    with tifffile.TiffFile(path, mode="r+") as tif:
        tif.pages[0].tags[262].overwrite(34892)  # LinearRaw without TIFF ExtraSamples


def opcode(kind, data, optional=False):
    return pack(">4I", kind, 0x01030000, optional, len(data)) + data


def vector(kind, area, values):
    return opcode(kind, area + pack(">I", len(values)) + np.asarray(values, ">f4").tobytes())


def trim(t, l, b, r, optional=False):
    return opcode(6, pack(">4I", t, l, b, r), optional)


def table(area, values):
    return opcode(7, area + pack(">I", len(values)) + np.asarray(values, ">u2").tobytes())


def cfa_trim():
    # The CFA starts at (1, 2) after lists 1 and 2. List 3 only crops RGB.
    y, x = np.indices((22, 22))
    image = np.array([[10000, 20000], [20000, 30000]], "u2")[y % 2, (x - 1) % 2]
    lists = {51008: [trim(1, 1, 21, 21)], 51009: [trim(1, 0, 20, 20, True)],
             51022: [trim(1, 1, 17, 17)]}
    extra = [(33421, "H", 2, (2, 2), False), (33422, "B", 4, (0, 1, 1, 2), False),
             (50829, "I", 4, (0, 0, 20, 20), False), (50720, "H", 2, (16, 16), False)]
    return image, lists, extra


def cases():
    rgb = np.broadcast_to(np.array([10000, 20000, 30000]) / 65535, (16, 16, 3))
    yield "cfa-trim", *cfa_trim(), {"on": rgb}
    # A warp in list 2 preserves a flat field, but the nearest stored
    # sample cannot be assigned the color of the transformed mosaic site.
    flat, lists, extra = cfa_trim()
    flat.fill(20000)
    lists[51009].append(opcode(1, pack(">I8d", 1, .5, 0, 0, 0, 0, 0, .5, .5)))
    yield "cfa-warp", flat, lists, extra, {"on": np.full_like(rgb, 20000 / 65535)}

    y, x, c = np.indices((17, 23, 3))
    rgb = ((1569*x + 2531*y + 317*x*y + 13807*c) % 65536).astype("u2")
    # Area coordinates extend beyond the raster. Counts include those entries.
    area = pack(">8I", 2, 1, 21, 26, 1, 2, 3, 4)
    roi = np.s_[2::3, 1::4, 1:]
    row = np.arange(7, dtype=float) - 3
    col = np.arange(7, dtype=float) - 2
    for tag in (51008, 51009, 51022):
        stored = tag == 51008
        unit = 65535 if stored else 1
        step = 4096
        expected = rgb.astype(float) if stored else rgb / 65535
        records = []
        for kind, values in ((10, row * step), (13, 1 + col/4),
                             (11, -col * step), (12, 1 - row/8)):
            records.append(vector(kind, area, values))
            window = expected[roi]
            v = (values[:window.shape[0], None, None] if kind in (10, 12)
                 else values[None, :window.shape[1], None])
            # The integer stage uses 16-bit delta units even after normalization.
            result = np.clip(window * v if kind >= 12 else window + v * (unit / 65535), 0, unit)
            window[:] = np.floor(result + .5) if stored else result
        # Table extension, normalized indexing and the following polynomial
        # are deliberately noncommutative. Keep unselected pixels untouched.
        lut = (3013 * np.arange(37007) + 23) % 65536
        records.append(table(area, lut))
        indices = np.floor(window * (65535 / unit) + .5).astype(int)
        window[:] = lut[np.minimum(indices, len(lut) - 1)] * (unit / 65535)
        records.append(opcode(8, area + pack(">I3d", 2, 0., .25, .5 / unit)))
        v = window * (.25 + .5 * window / unit)
        window[:] = np.floor(v + .5) if stored else v
        yield f"axis-{tag}", rgb, {tag: records}, (), {"on": expected / unit}

    mono = rgb[..., 0]
    full = pack(">8I", 0, 0, 17, 23, 0, 1, 1, 1)
    # Stage two is uint16 for integer codes up to 16 bits, float otherwise.
    for dtype, white, delta, change in (("u1", 255, 1024., 1024 / 65535),
                                        ("u2", 65535, .125, .125 / 65535),
                                        ("u4", 1 << 20, .125, .125),
                                        ("f4", 1, .125, .125)):
        codes = np.full(mono.shape, white / 4, dtype=dtype)
        tags = [(50717, "I", 1, white, False)]
        ops = {51009: [vector(10, full, [delta]*17)]}
        expected = codes.astype(float) / white + change
        yield f"linear-delta-{dtype}", codes, ops, tags, {"on": expected}
    # A list-1 result from 8 bits may exceed 255 before a later scale.
    codes = (mono % 256).astype("u1")
    ops = [vector(10, full, [300]*17), vector(13, full, [.375]*23)]
    expected = np.floor((codes.astype(float) + 300) * .375 + .5) / 255
    yield "byte", codes, {51008: ops}, (), {"on": expected}

    # Use a negative delta to expose an erroneous 16-bit clip before the LUT.
    codes = mono.astype("u4") + 65536
    codes[0, :5] = [65536, 65537, 65538, 65539, 65540]
    lut = [2100, 65000, 12000, 40000]
    ops = [vector(10, full, [-1]*17), table(full, lut)]
    expected = np.take(lut, (codes - 1) % 65536, mode="clip") / 65535
    yield "wide", codes, {51008: ops}, [(50717, "I", 1, 65535, False)], {"on": expected}

    # Full-range float data outside the LUT area must survive through list 1.
    codes = (mono / 16384).astype("f4")
    expected = codes.astype(float)
    partial = pack(">8I", 0, 0, 17, 23, 0, 1, 1, 2)
    lut = (np.arange(65536) * 73 + 3241) % 65536
    i = np.floor(expected[:, ::2].clip(0, 1) * 65535 + .5).astype(int)
    expected[:, ::2] = lut[i] / 65535
    yield "float", codes, {51008: [table(partial, lut)]}, [(50717, "I", 1, 4, False)], {"on": expected / 4}

    # Each trim re-establishes (0,0). ActiveArea follows list 1. The
    # default crop origin is moved back inside the final frame per axis.
    tags = [(50829, "I", 4, (1, 2, 15, 20), False),
            (50719, "I", 2, (4, 3), False), (50720, "I", 2, (11, 9), False)]
    area = pack(">8I", 1, 0, 10, 12, 0, 1, 1, 1)
    ops = {51008: [trim(2, 1, 17, 22)], 51009: [trim(1, 2, 13, 17, True)],
           51022: [trim(2, 1, 12, 13), vector(10, area, [4096]*9)]}
    active = mono[2:, 1:22][1:15, 2:20] / 65535
    expected = {}
    for flag, first in (("on", active[1:13, 2:17]), ("off", active)):
        result = first[2:12, 1:13].copy()
        result[1:] += 4096 / 65535
        expected[flag] = result[1:, 1:]
    yield "trim", mono, ops, tags, expected

    # Stored gain, clipping, then subtraction. With reversed order the
    # saturated sites and all nonsaturated sites would both differ.
    grid = opcode(9, full + pack(">2I4dIf", 1, 1, 1., 1., 0., 0., 1, 1.25))
    ops = [grid, vector(11, full, [-15000]*23)]
    expected = (np.floor(np.minimum(mono * 1.25, 65535) + .5) - 15000) / 65535
    yield "stored-gain", mono, {51008: ops}, (), {"on": expected}

    # A singleton axis has no interval. Only the other axis determines the
    # gain at each pixel center, including both repeated ends of the grid.
    y, x = np.indices(mono.shape)
    for name, dims, geometry, u in (
            ("row", (1, 2), (0., .5, np.nan, .25), (x + .5) / 23),
            ("column", (2, 1), (.5, -1., .25, np.nan), (y + .5) / 17)):
        grid = opcode(9, full + pack(">2I4dI2f", *dims, *geometry, 1, .5, 1.))
        gain = .5 + np.clip(u - .25, 0., .5)
        yield f"gain-{name}", mono, {51009: [grid]}, (), {"on": mono * gain / 65535}


def verify_probe(cli, probe, folder):
    source = folder / "probe-trim.dng"
    image, lists, extra = cfa_trim()
    image[3, 2] = 45000  # distinguish the correct blue site from a nearby one
    write(source, image, lists, extra)
    report = subprocess.check_output([probe, source], text=True)
    if "sensor (2, 3)  B=45000" not in report:
        raise ValueError(f"incorrect probe site after three trims:\n{report}")
    rgb = np.fromstring(report.strip().split(" = (")[-1].rstrip(")"), sep=",")
    ppm = folder / "probe-trim.ppm"
    subprocess.run([cli, "develop", source, ppm, "--stage", "demosaic", "--bits", "16",
                    "--algorithm", "bilinear", "--tone", "linear"], check=True)
    pixel = read_ppm16(ppm, 16, 16)[0, 0]
    if not np.array_equal(pixel, [10000, 20000, 45000]) or not np.array_equal(np.rint(rgb * 65535), pixel):
        raise ValueError(f"probe and RGB16 render disagree after trims: {pixel}\n{report}")
    print("probe: displayed corner matches stored CFA site and demosaic RGB16")


def verify(cli, folder, output):
    for name, image, lists, extra, results in cases():
        source = folder / f"ops-{name}.dng"
        write(source, image, lists, extra)
        for flag, reference in results.items():
            label = f"{name}-{flag}"
            ppm = folder / f"{label}.ppm"
            subprocess.run([cli, "develop", source, ppm, "--stage", "demosaic", "--bits", "16",
                            "--lens", flag, "--tone", "linear"], check=True)
            height, width = reference.shape[:2]
            actual = read_ppm16(ppm, width, height)
            expected = reference[..., None] if reference.ndim == 2 else reference
            worst = {label: 0.}
            compare_strip({label: actual}, {label: expected}, worst, 0, 0, 0)
            print(f"{label}: max |code-ideal|={worst[label]:.6f}")
        if output:
            with (output / source.name).open("xb") as dest:
                dest.write(source.read_bytes())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--probe", type=Path, help="also verify the compiled examples/probe")
    parser.add_argument("--output", type=Path, help="save passing DNGs in a fresh directory")
    args = parser.parse_args()
    if args.output:
        args.output.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory() as folder:
        if args.probe:
            verify_probe(args.cli.resolve(), args.probe.resolve(), Path(folder))
        verify(args.cli.resolve(), Path(folder), args.output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
