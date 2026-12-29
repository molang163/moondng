#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Check embedded JPEG pixels against a real recipe export and Adobe's reader.

Requires the native CLI, Pillow, tifffile, NumPy, and dng_validate. Only
temporary directories receive output. A full recipe supplies the sampling
bounds. A partial edit object uses the same defaults as a single export.
"""
import argparse
from base64 import b64decode
from hashlib import md5
from io import BytesIO
import json
import shutil
from pathlib import Path
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET

import numpy as np
from PIL import Image
import tifffile

from verify_convert import EXAMPLE, RECIPE, images, rendered_preview, run, small_thumbnail


def storage_geometry(geometry, orientation):
    """Transform an upright crop into the coordinate system of IFD0."""
    g = geometry.copy()
    # Invert TIFF's dihedral transform, including the crop center.
    turns = (0, 0, 2, 2, 1, 3, 3, 1)[orientation - 1]
    for _ in range(turns):
        g.update(quarter_turns=(g["quarter_turns"] + 1) % 4,
                 center_x=1 - g["center_y"], center_y=g["center_x"],
                 width=g["height"], height=g["width"])
    if orientation in (2, 4, 5, 7):
        g.update(quarter_turns=(-g["quarter_turns"]) % 4,
                 mirror=not g["mirror"], angle=-g["angle"], center_x=1 - g["center_x"])
    return g


def read_jpeg(file, page, digest):
    tags = page.tags
    for code, value in ((254, 1), (258, (8, 8, 8)), (259, 7), (262, 6),
                        (277, 3), (284, 1), (530, (2, 2)), (50970, 2),
                        (50966, "moondng")):
        if tags.valueof(code) != value:
            raise ValueError(f"wrong preview tag {code}: {tags.valueof(code)}")
    if (tags.valueof(50968) != "Recipe" or 50969 not in tags or tags[50969].dtype != 1
            or bytes(tags[50969].value) != digest):
        raise ValueError("wrong preview recipe digest or settings name")
    offset, = page.dataoffsets
    count, = page.databytecounts
    file.seek(offset)
    data = file.read(count)
    if len(data) != count or not data.endswith(b"\xff\xd9"):
        raise ValueError("truncated JPEG preview")
    with Image.open(BytesIO(data)) as image:
        if image.format != "JPEG" or image.size != (page.imagewidth, page.imagelength):
            raise ValueError("stored preview dimensions disagree with the JPEG")
        return np.asarray(image.convert("RGB")), count


def matches(given, complete):
    # A partial object may supply just the crop width or first mixer band.
    if isinstance(given, dict):
        return isinstance(complete, dict) and all(
            k in complete and matches(value, complete[k]) for k, value in given.items())
    if isinstance(given, list):
        return isinstance(complete, list) and len(given) <= len(complete) and all(
            matches(value, complete[i]) for i, value in enumerate(given))
    return given == complete


def compare(cli, source, output, recipe, folder):
    control = json.loads(recipe.read_bytes())
    sampling = control.get("sampling", dict(width=2048, height=2048, touch=False))
    before = json.loads(run(cli, "info", source))
    after = json.loads(run(cli, "info", output))
    orientation = before["orientation"]
    if orientation != after["orientation"]:
        raise ValueError("changed original orientation")
    result = json.loads(run(cli, "recipe", output))
    if not isinstance(result, dict):
        raise ValueError("missing embedded recipe")
    edited = result.get("edits", result)
    if not edited or not matches(control.get("edits", control), edited):
        raise ValueError("changed recipe")
    src = folder / "in"
    src.mkdir()
    shutil.copyfile(source, src / "picture.dng")
    with tifffile.TiffFile(source) as t:
        thumb = small_thumbnail(t.pages[0])
    jpeg_sizes = {}
    with tifffile.TiffFile(output) as t, output.open("rb") as file:
        root = t.pages[0]
        xmp = ET.fromstring(bytes(root.tags[700].value).rstrip(b"\0"))
        value, = [node.attrib[RECIPE] for node in xmp.iter() if RECIPE in node.attrib]
        canonical = b64decode(value, validate=True)
        saved = json.loads(canonical)
        if saved.get("version") != 1 or saved != result:
            raise ValueError("XMP and CLI disagree on the recipe")
        if saved.get("sampling") != sampling:
            raise ValueError("changed or missing overview sampling")
        digest = md5(canonical, usedforsecurity=False).digest()
        previews = [p for path, p in images(t.pages) if path[0] == 0 and len(path) <= 2
                    and rendered_preview(p)]
        if len(previews) != 1 + int(thumb):
            raise ValueError(f"expected {1 + int(thumb)} rendered previews, got {len(previews)}")
        for page in previews:
            if page.offset != root.offset and 274 in page.tags:
                raise ValueError("Orientation belongs in IFD0 only")
            edge = 256 if thumb and page.offset == root.offset else 1600
            pixels, size = read_jpeg(file, page, digest)
            settings = dict(version=1, format="jpg", edge=edge, quality=80, bits=8, sampling=sampling,
                            edits={**edited, "geometry": storage_geometry(edited["geometry"], orientation)})
            ref = folder / f"ref-{edge}"
            job = folder / "settings.json"
            job.write_text(json.dumps(settings))
            run(cli, "batch", src, ref, "--recipe", job)
            with Image.open(ref / "picture.jpg") as expected:
                if not np.array_equal(pixels, np.asarray(expected.convert("RGB"))):
                    raise ValueError(f"embedded image differs from JPEG export at edge {edge}")
            jpeg_sizes[edge] = size
    if 1600 not in jpeg_sizes or (thumb and 256 not in jpeg_sizes):
        raise ValueError("missing preview or thumbnail")
    return jpeg_sizes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("--cli", type=Path, default=Path("_build/native/release/build/cmd/moondng/moondng.exe"))
    parser.add_argument("--sdk", default="dng_validate")
    parser.add_argument("--recipe", type=Path, default=EXAMPLE)
    parser.add_argument("--compare", type=Path, help="check an existing converted copy")
    parser.add_argument("--lossy", action="store_true")
    args = parser.parse_args()
    with TemporaryDirectory() as work:
        folder = Path(work)
        out = args.compare or folder / "converted.dng"
        if args.compare is None:
            run(args.cli, "convert", args.source, out, "--recipe", args.recipe, *(["--lossy"] if args.lossy else []))
        sizes = compare(args.cli, args.source, out, args.recipe, folder)
        original, copy = set(), set()
        run(args.sdk, args.source, warnings=original)
        run(args.sdk, out, warnings=copy)
        if copy - original:
            raise ValueError(f"new Adobe diagnostics: {copy-original}")
        print(json.dumps(dict(photo=args.source.name, bytes=out.stat().st_size, jpeg=sizes)))


if __name__ == "__main__":
    main()
