#!/usr/bin/env python3
"""Compare the CLI with independent TIFF arrays, coverage, crop and mask calculations.

Run: python3 tools/verify_auxiliary.py --cli ./moondng [--output /tmp/layers]
Use --sparse on a sparse filesystem to also exercise reads above 4 GiB.
"""
import argparse
from itertools import product
import json
from pathlib import Path
import shutil
from struct import pack
import subprocess
import tempfile

import imagecodecs
import numpy as np
import tifffile

from render_reference import srgb_encode
from verify_icc import curve, profile
from verify_opcodes import opcode, trim
from verify_rgb_tables import mask_weights
from verify_warp import Warp


def auxiliary_pages(tif, images):
    """Use with TiffFile(mode='r+') to edit a tag, e.g. pages['depth'].tags[277].overwrite(3)."""
    root = tif.pages[0]
    return dict(zip(images, (root, *root.pages), strict=True))


def write_auxiliary(path, *, order="<", big=False, extra=(), root_extra=(), float_alpha=False,
                    ramp=False, params=True):
    """Return arrays in IFD order, before crop, orientation or any mask resampling."""
    y, x = np.indices((18, 25))
    raw = np.stack((1000 + 1800*x, 2000 + 2500*y, 3000 + 800*x + 900*y), -1).astype("u2")
    alpha = ((7*x + 13*y) % 256).astype("u1")
    alpha[4, 5], alpha[13, 18] = 0, 255
    if float_alpha:
        alpha = (alpha / 255).astype("f4")
    images = {
        "preview": (raw[4:14:2, 5:19:2] >> 8).astype("u1"),
        "enhanced": 65535 - raw,
        "reduced": raw[1:17:2, 3:23:2],
        "small_alpha": alpha[1:17:2, 3:23:2],
        "small_depth": np.arange(20, dtype="u1").reshape(4, 5) * 13,
        "raw": raw,
        "alpha": alpha,
        "depth": np.linspace(0, 65535, 80, dtype="u2").reshape(8, 10),
        "person_a": np.linspace(0, 65535, 20, dtype="u2").reshape(4, 5),
        "person_b": np.linspace(1, 0, 12, dtype="f4").reshape(4, 3),
    }
    area_a = (1, 2, 10, 8)
    if ramp:
        # The same affine signal in all four coordinate systems.
        codes = (x * 2570).astype("u2")
        images["raw"] = np.repeat(codes[..., None], 3, axis=2)
        images["alpha"] = (x * 10).astype("u1")
        images["depth"] = images["person_a"] = codes[1:17, 3:23]
        area_a = (0, 0, 20, 16)
    # IFD0 is a thumbnail. The two higher-priority auxiliary planes come
    # after their reduced versions, and the enhanced LinearRaw precedes raw.
    matrix = (32405, -15371, -4985, -9693, 18760, 415, 556, -2040, 10572)
    root_tags = [
        (274, "H", 1, 6, False), (50706, "B", 4, (1, 7, 1, 0), False),
        (50707, "B", 4, (1, 4, 0, 0), False), (50708, "s", 0, "Auxiliary test", False),
        (50778, "H", 1, 21, False), (50728, "2I", 3, (1, 1)*3, False),
        (50721, "2i", 9, tuple(n for v in matrix for n in (v, 10000)), False),
        (51177, "H", 1, 2, False), (51178, "2I", 1, (1, 2), False),
        (51179, "2I", 1, (1, 0), False), (51180, "H", 1, 1, False), (51181, "H", 1, 2, False),
    ]
    # Active width x height is 20 x 16. Crop starts at sensor (5, 4).
    geometry = [(50829, "I", 4, (1, 3, 17, 23), False),
                (50719, "I", 2, (2, 3), False), (50720, "I", 2, (14, 10), False)]
    photos = {}
    with tifffile.TiffWriter(path, byteorder=order, bigtiff=big) as tif:
        def plane(key, role, photo, tags=(), **kwargs):
            array = images[key]
            photos[key] = photo
            tif.write(array, photometric="rgb" if array.ndim == 3 else "minisblack",
                      metadata=None, extratags=[(254, "I", 1, role, False), *tags], **kwargs)

        plane("preview", 1, 2, root_tags + list(root_extra), subifds=len(images)-1)
        description = [(51182, "s", 0, "moondng inverted", False)] if params else []
        plane("enhanced", 16, 34892, geometry + description)
        plane("reduced", 1, 34892)
        plane("small_alpha", 5, 4)
        plane("small_depth", 9, 51177)
        plane("raw", 0, 34892, geometry + list(extra))
        plane("alpha", 4, 4, rowsperstrip=5, compression=8, predictor=3 if float_alpha else 2)
        plane("depth", 8, 51177, tile=(16, 16), compression=8, predictor=2)
        for key, area in [("person_a", area_a), ("person_b", (2, 5, 10, 8))]:
            plane(key, 65540, 52527, [(52526, "s", 0, "skin_mask", False),
                                     (52528, "s", 0, key + "_instance", False),
                                     (52536, "I", 4, area, False)])
    # Avoid TIFF ExtraSamples on LinearRaw and the TIFF bilevel mask convention.
    with tifffile.TiffFile(path, mode="r+") as tif:
        for key, page in auxiliary_pages(tif, images).items():
            page.tags[262].overwrite(photos[key])
    return images


def relocate_big_blocks(path):
    """Move a fresh BigTIFF fixture's blocks above 4 GiB on a sparse filesystem."""
    # The low 32 bits now point to a hole, so a truncated offset cannot pass.
    shift = (1 << 32) + 65536
    with tifffile.TiffFile(path, mode="r+") as tif:
        if not tif.is_bigtiff:
            raise ValueError("write_auxiliary requires big=True for sparse blocks")
        f = tif.filehandle
        root = tif.pages[0]
        for page in (root, *root.pages):
            for pos, size in zip(page.dataoffsets, page.databytecounts, strict=True):
                f.seek(pos)
                payload = f.read(size)
                f.seek(pos + shift)
                f.write(payload)
            page.tags[324 if page.is_tiled else 273].overwrite(tuple(p + shift for p in page.dataoffsets))


def orient(array, orientation):
    """Apply TIFF orientation to the two spatial axes after cropping."""
    if orientation >= 5:
        array = array.swapaxes(0, 1)
    if orientation in (2, 3, 6, 7):
        array = array[:, ::-1]
    if orientation in (3, 4, 7, 8):
        array = array[::-1]
    return array


def expected_auxiliary(images, orientation=6, *, clip=False):
    """Normalized arrays for --stage sensor with --tone linear or clip."""
    # Raw, enhanced and transparency share the full 25 x 18 sensor grid.
    sensor = np.s_[4:14, 5:19]
    rgb = images["raw"][sensor] / 65535
    enhanced = images["enhanced"][sensor] / 65535
    alpha = images["alpha"][sensor]
    if alpha.dtype.kind == "u":
        alpha = alpha / 255

    # Map the full depth and semantic canvases to ActiveArea before cropping.
    # Keep same-name masks separate by instance, including their zero borders.
    planes = mask_weights([
        ("depth", images["depth"], None),
        ("person_a", images["person_a"], (1, 2, 10, 8)),
        ("person_b", images["person_b"], (2, 5, 10, 8)),
    ], (16, 20))
    result = {name: plane[3:13, 2:16, 0] for name, plane in planes.items()}
    a = alpha[..., None]
    colors = dict(raw=rgb, enhanced=enhanced, black=rgb*a, white=rgb*a + (1-a))
    if clip:
        colors = {name: srgb_encode(value) for name, value in colors.items()}
    result.update(colors, alpha=alpha, rgba=np.dstack((colors["raw"], alpha)))
    return {name: orient(value, orientation) for name, value in result.items()}


def output(cli, src, *options, suffix="png", reject=False):
    dest = src.with_suffix("." + suffix)
    op, *args = options
    command = [*cli, op, src]
    if op == "extract":
        command.append(str(args.pop(0)))
    command.extend([dest, *map(str, args)])
    if reject:
        result = subprocess.run(command, capture_output=True)
        if result.returncode not in (1, 2) or not result.stderr.startswith(b"moondng: ") or dest.exists():
            raise AssertionError((command, result.returncode, result.stderr))
        return
    subprocess.run(command, check=True)
    data = dest.read_bytes()
    dest.unlink()
    return imagecodecs.png_decode(data) if suffix == "png" else data


def compare(actual, expected, bits=16):
    if expected.ndim == 2:
        expected = np.repeat(expected[..., None], 3, axis=2)
    if actual.shape != expected.shape or actual.dtype != np.dtype(f"u{bits//8}"):
        raise AssertionError((actual.shape, expected.shape, actual.dtype, bits))
    err = np.abs(actual - expected*((1 << bits) - 1))
    if not np.all(err <= .500001):
        at = np.unravel_index(err.argmax(), err.shape)
        raise AssertionError(f"error {err[at]} at {at}, got {actual[at]}, expected {expected[at]}")


def verify_preview_gain(cli, src, gray):
    # A camera preview stores *twice* the scene codes, without clipping.
    # Correcting after a nonlinear transform gives a different hue or luminance.
    tags = [(274, "H", 1, 1, False), (50706, "B", 4, (1, 7, 1, 0), False),
            (50707, "B", 4, (1, 4, 0, 0), False), (50708, "s", 0, "Preview gain", False)]
    if gray:
        photo, raw = "minisblack", np.full((16, 16), 16384, dtype="u2")
        icc = profile(2, b"GRAY", b"XYZ ", {b"kTRC": curve(512)})
        tags.extend((t, 7, len(icc), icc, False) for t in (50831, 50833))
        options = [("--icc", name) for name in ("off", "as-shot", "current")]
    else:
        photo, raw = "rgb", np.full((16, 16, 3), (22000, 7600, 4000), dtype="u2")
        matrix = (32405, -15371, -4985, -9693, 18760, 415, 556, -2040, 10572)
        tags.extend([(50778, "H", 1, 21, False), (50728, "2I", 3, (1, 1)*3, False),
                     (50721, "2i", 9, tuple(n for v in matrix for n in (v, 10000)), False),
                     (50937, "I", 3, (1, 2, 2), False),
                     (50938, "f", 12, (0., 1., 1.)*3 + (60., 1., 1.), False)])
        options = [(), ("--hue-sat", "off")]
    reduced = raw[::2, ::2]*2
    with tifffile.TiffWriter(src, bigtiff=gray) as tif:
        tif.write(raw, photometric=photo, metadata=None, subifds=1, extratags=tags)
        tif.write(reduced, photometric=photo, metadata=None, subfiletype=1,
                  extratags=[(51112, "d", 1, 2., False)])
    with tifffile.TiffFile(src, mode="r+") as tif:
        root = tif.pages[0]
        for page in (root, root.pages[0]):
            page.tags[262].overwrite(34892)
    if output(cli, src, "extract", "preview", suffix="raw") != reduced.astype("<u2").tobytes():
        raise AssertionError("preview gain changed the stored samples")
    for flags in options:
        args = ("--tone", "linear", "--bits", 16, *flags)
        main = output(cli, src, "develop", *args)[::2, ::2]
        preview = output(cli, src, "develop", "--image", 0, *args)
        if not np.array_equal(main, preview):
            raise AssertionError(("preview gain", flags, main[0, 0], preview[0, 0]))
        if gray:
            compare(preview, (raw[::2, ::2]/65535)**(1 if flags[-1] == "off" else 2))
    np.testing.assert_array_equal(output(cli, src, "extract", "preview"),
                                  output(cli, src, "develop")[::2, ::2])


def verify_file(cli, src, images):
    meta = json.loads(subprocess.check_output([*cli, "info", src]))
    report = json.loads(subprocess.check_output([*cli, "check", src]))
    if report.pop("image_digest") != {"status": "absent", "checks": []}:
        raise AssertionError("unexpected image digest on a file with no digest tags")
    if report != meta["compatibility"] or report["issues"] or report["minimum_reader"] != "1.4.0.0":
        raise AssertionError("auxiliary-only features changed the transparency reader floor")
    layers = meta["auxiliary"]
    roles = ["preview", "enhanced", "preview", "reduced_transparency", "reduced_depth",
             "transparency", "depth", "semantic", "semantic"]
    if [layer["role"] for layer in layers] != roles or not meta["depth"]["far_infinite"]:
        raise AssertionError("wrong image inventory or depth calibration")
    if [layer["semantic_instance_id"] for layer in layers[-2:]] != ["person_a_instance", "person_b_instance"]:
        raise AssertionError("two instances of the same semantic class were conflated")
    names = [key for key in images if key != "raw"]
    for index, name in enumerate(names):
        raw = output(cli, src, "extract", index, suffix="raw")
        expected = images[name]
        if raw != expected.astype("<f4" if expected.dtype.kind == "f" else "<u2").tobytes():
            raise AssertionError(f"stored samples differ in {name}")
    expected = expected_auxiliary(images)
    for index, name in [(5, "alpha"), (6, "depth"), (7, "person_a"), (8, "person_b")]:
        compare(output(cli, src, "extract", index, "--align", "--bits", 16), expected[name])
    compare(output(cli, src, "extract", "preview"), orient(images["preview"]/255, 6), 8)
    sensor = ("--stage", "sensor", "--tone", "linear", "--bits", 16)
    compare(output(cli, src, "develop", *sensor), expected["raw"])
    compare(output(cli, src, "develop", "--image", 1, *sensor), expected["enhanced"])
    compare(output(cli, src, "develop", "--mask", 5, *sensor), expected["rgba"])
    small = images["small_alpha"]
    a = small / 255 if small.dtype.kind == "u" else small
    reduced = np.dstack((images["reduced"]/65535, a))
    compare(output(cli, src, "develop", "--image", 2, "--mask", 3, *sensor), orient(reduced, 6))
    for index, name in [(7, "person_a"), (8, "person_b")]:
        compare(output(cli, src, "develop", "--mask", index, *sensor),
                np.dstack((expected["raw"], expected[name])))


def verify_standalone(cli, src, big):
    images = write_auxiliary(src, big=big, params=False)
    # A same-size rendered preview cannot supply the reduced RAW geometry.
    with tifffile.TiffFile(src, mode="r+") as tif:
        auxiliary_pages(tif, images)["reduced"].tags[262].overwrite(2)
    if big:
        relocate_big_blocks(src)
    if output(cli, src, "extract", 1, suffix="raw") != images["enhanced"].astype("<u2").tobytes():
        raise AssertionError("missing enhancement description changed the pixels")
    compare(output(cli, src, "develop", "--image", 1, "--stage", "sensor", "--tone", "linear",
                   "--bits", 16), expected_auxiliary(images)["enhanced"])
    alpha = images["small_alpha"]
    if output(cli, src, "extract", 3, suffix="raw") != alpha.astype("<u2").tobytes():
        raise AssertionError("missing reduced RAW changed the transparency samples")
    compare(output(cli, src, "extract", 3), orient(alpha/255, 6), 8)
    output(cli, src, "extract", 3, "--align", reject=True)
    output(cli, src, "develop", "--mask", 3, reject=True)
    run = subprocess.run([*cli, "check", src], capture_output=True)
    issues = json.loads(run.stdout)["issues"]
    if run.returncode != 1 or [i["field"] for i in issues] != ["EnhanceParams", "NewSubfileType"]:
        raise AssertionError(issues)


def verify_composite(cli, src):
    images = write_auxiliary(src)
    for direction, bits, tone in product(range(1, 9), (8, 16), ("linear", "clip")):
        opts = ("--stage", "sensor", "--tone", tone, "--orientation", direction, "--bits", bits)
        expected = expected_auxiliary(images, direction, clip=tone == "clip")
        for bg in ["transparent", "black", "white"]:
            result = output(cli, src, "develop", *opts, "--mask", 5, "--background", bg)
            compare(result, expected["rgba" if bg == "transparent" else bg], bits)

    # Downsample via DefaultScale. A fully transparent neighbor must not bleed.
    images = write_auxiliary(src, extra=[(50718, "2I", 2, (1, 2, 1, 2), False)])
    rgba = expected_auxiliary(images, 1)["rgba"]
    def box(a):
        return a.reshape(5, 2, 7, 2, -1).mean(axis=(1, 3))
    a = box(rgba[..., 3:])
    rgb = box(rgba[..., :3] * rgba[..., 3:]) / a
    opts = ("--bits", 16, "--orientation", 1)
    compare(output(cli, src, "develop", *opts, "--stage", "sensor", "--tone", "linear", "--mask", 5),
            np.dstack((rgb, a)))
    compare(output(cli, src, "extract", 5, "--align", *opts), a[..., 0])

    # A one-pixel trim precedes a shape change. Coordinates are relative to
    # the remaining 18 columns, and the resulting field begins at sensor x=4.
    warp = Warp(1, ((.8, 0, 0, 0, 0, 0),), (.5, .5), optional=True)
    ops = pack(">I", 2) + trim(0, 1, 16, 19) + warp.encode()
    write_auxiliary(src, extra=[(51022, 7, len(ops), ops, False)], ramp=True)
    x = np.broadcast_to(np.arange(2, 16), (10, 14))
    ramp = (4 + 8.5 + .8 * (x - 8.5)) * (10 / 255)
    for index in (5, 6, 7):
        compare(output(cli, src, "extract", index, "--align", *opts), ramp)
    for index in (5, 7):
        result = output(cli, src, "develop", *opts, "--stage", "demosaic", "--tone", "linear",
                        "--mask", index)
        compare(result, np.repeat(ramp[..., None], 4, axis=2))
        result = output(cli, src, "develop", *opts, "--stage", "demosaic", "--tone", "linear",
                        "--mask", index, "--lens", "off")
        compare(result, np.repeat(((4 + x) * (10/255))[..., None], 4, axis=2))


def write_edge(src, fill, tag=None, cfa=False, soft=False):
    # Only change what DNG p. 16 declares undefined. No visible pixel
    # may depend on the values in this area, before or after interpolation.
    y, x = np.indices((16, 16))
    defined = (x < 7) & (y < 11)
    alpha = np.where(defined, 255, 0).astype("u1")
    if soft:
        alpha[(x == 6) & defined] = 128
    matrix = (32405, -15371, -4985, -9693, 18760, 415, 556, -2040, 10572)
    tags = [(274, "H", 1, 1, False), (50706, "B", 4, (1, 7, 1, 0), False),
            (50707, "B", 4, (1, 4, 0, 0), False), (50708, "s", 0, "Transparent edge", False),
            (50778, "H", 1, 21, False), (50728, "2I", 3, (1, 1)*3, False),
            (50721, "2i", 9, tuple(n for v in matrix for n in (v, 10000)), False)]
    if tag:
        ops = pack(">I", 1) + Warp(1, ((.8, 0, 0, 0, 0, 0),), (.5, .5), optional=True).encode()
        tags.append((tag, 7, len(ops), ops, False))
    codes = np.where(defined, 32768, fill).astype("u2")
    if cfa:
        # The nearest same-phase sites to the right and below the defect
        # are undefined. The repair must only use the visible neighbors.
        if tag is None:
            codes[10, 6] = 777
            repair = pack(">I", 1) + opcode(4, pack(">II", 777, 0))
            tags.append((51008, 7, len(repair), repair, False))
        tags.extend([(33421, "H", 2, (2, 2), False), (33422, "B", 4, (0, 1, 1, 2), False)])
    else:
        codes = np.repeat(codes[..., None], 3, axis=-1)
    with tifffile.TiffWriter(src) as tif:
        tif.write(codes, photometric="minisblack" if cfa else "rgb", metadata=None,
                  subifds=1, extratags=tags)
        tif.write(alpha, photometric="minisblack", metadata=None, extratags=[(254, "I", 1, 4, False)])
    with tifffile.TiffFile(src, mode="r+") as tif:
        root = tif.pages[0]
        root.tags[262].overwrite(32803 if cfa else 34892)
        root.pages[0].tags[262].overwrite(4)
    return alpha/255


def verify_edges(cli, src, folder):
    for tag, algorithm in [(t, None) for t in (51008, 51009, 51022)] + [
            (None, a) for a in ("bilinear", "malvar", "ahd")] + [(51022, "malvar")]:
        args = ["--stage", "demosaic", "--bits", 16, "--tone", "linear", "--mask", 0]
        if algorithm:
            args += ["--algorithm", algorithm]
        for fill in (0, 65535):
            alpha = write_edge(src, fill, tag, bool(algorithm), soft=bool(tag))
            if tag:
                # WarpRectilinear is an affine shrink about the center in this fixture.
                src_at = 7.5 + .8*(np.arange(16)-7.5)
                for axis in (0, 1):
                    alpha = np.apply_along_axis(lambda row: np.interp(src_at, np.arange(16), row),
                                                axis, alpha)
            rgba = output(cli, src, "develop", *args)
            compare(rgba[..., 3:], alpha[..., None])
            visible = rgba[alpha > 0, :3]
            np.testing.assert_array_equal(visible, np.full_like(visible, 32768))
            black = output(cli, src, "develop", *args, "--background", "black")
            compare(black, alpha*32768/65535)
        if folder and tag == 51022:
            shutil.copyfile(src, folder / ("edge-cfa.dng" if algorithm else "edge-linear.dng"))
    print("Transparent edges independent of hidden samples for all three lists and Bayer algorithms")


def verify_errors(cli, src):
    write_auxiliary(src)
    for opts in [("extract", 9), ("extract", 0, "--align"), ("develop", "--image", 0),
                 ("develop", "--mask", 6), ("develop", "--mask", 3), ("develop", "--background", "white"),
                 ("develop", "--image", 2, "--mask", 5)]:
        output(cli, src, *opts, reject=True)
    for suffix in ("pfm", "ppm"):
        output(cli, src, "develop", "--mask", 5, suffix=suffix, reject=True)
    for value in (-0.01, 1.01, float("nan"), float("inf")):
        images = write_auxiliary(src, float_alpha=True)
        with tifffile.TiffFile(src) as tif:
            start = auxiliary_pages(tif, images)["alpha"].dataoffsets[0]
        with src.open("r+b") as handle:
            handle.seek(start)
            handle.write(pack("<f", value))
        output(cli, src, "extract", 5, suffix="raw", reject=True)
    for index, key, tag, value in [(1, "enhanced", 51182, ""), (5, "alpha", 256, 24),
                                    (6, "depth", 277, 3), (7, "person_a", 273, 8),
                                    (8, "person_b", 262, 4)]:
        images = write_auxiliary(src)
        with tifffile.TiffFile(src, mode="r+") as tif:
            pages = auxiliary_pages(tif, images)
            pages[key].tags[tag].overwrite(value)
        if tag in (51182, 262):
            field = "EnhanceParams" if tag == 51182 else "PhotometricInterpretation"
            run = subprocess.run([*cli, "check", src], capture_output=True)
            issues = json.loads(run.stdout)["issues"]
            if (run.returncode != 1 or [i["field"] for i in issues] != [field]
                    or f"image {index}" not in issues[0]["message"]):
                raise AssertionError(f"missing or misplaced {field} diagnostic: {issues}")
            if output(cli, src, "raw", suffix="raw") != images["raw"].astype("<u2").tobytes():
                raise AssertionError("a broken optional image changed the sensor samples")
        output(cli, src, "extract", index, suffix="raw", reject=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, nargs="+", help="binary or moonrun and a Wasm path")
    parser.add_argument("--sparse", action="store_true")
    parser.add_argument("--output", type=Path, help="save small fixtures for verify_backends.mjs")
    args = parser.parse_args()
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as folder:
        src = Path(folder)/"layer.dng"
        for order, big in product("<>", (False, True)):
            name = ("big" if big else "classic") + ("-be" if order == ">" else "-le")
            images = write_auxiliary(src, order=order, big=big, float_alpha=(order == ">"))
            verify_file(args.cli, src, images)
            if args.output:
                shutil.copyfile(src, args.output / f"aux-{name}.dng")
            if big and args.sparse:
                relocate_big_blocks(src)
                verify_file(args.cli, src, images)
            print(name, "matched including sparse blocks" if big and args.sparse else "matched")
        verify_standalone(args.cli, src, False)
        if args.sparse:
            verify_standalone(args.cli, src, True)
        verify_composite(args.cli, src)
        if args.output:
            shutil.copyfile(src, args.output / "aux-warp.dng")
        for gray in (False, True):
            verify_preview_gain(args.cli, src, gray)
            if args.output:
                shutil.copyfile(src, args.output / ("gain-icc.dng" if gray else "gain-hue.dng"))
        print("RawToPreviewGain restored before HueSatMap and both ICC profiles")
        verify_edges(args.cli, src, args.output)
        verify_errors(args.cli, src)
        print("96 mask composites, resize, trim, warp and invalid inputs passed")


if __name__ == "__main__":
    main()
