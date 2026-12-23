#!/usr/bin/env python3
"""Compare tags, tag and info with tifffile on cached CC0 photographs.

Run: python3 tools/verify_metadata.py --cache /tmp/dngs --cli ./moondng
Use the verify_raw.py cache, or --all with the full verify_auxiliary_photos.py cache.
"""
import argparse
import json
import logging
import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

import tifffile

from verify_digests import check_photo
from verify_jxl import SAMPLES as JXL_SAMPLES
from verify_raw import read_samples, sample_file
from verify_storage import SAMPLES as STORAGE_SAMPLES


# Interrupted GPS fixes, unknown coordinates, lens 0/0, TIFF/EP, active GPS,
# big-endian Apple metadata, localized model and a rejected main image.
DEFAULT = ["1087", "5140", "3496", "7273", "4169", "7823", "4264", "1797", "7317", "2649", "1033"]
REJECT = {"1110": "invalid Orientation", "7317": "expected lossless Huffman JPEG (SOF3)"}
PACKETS = {700: "xmp", 33723: "iptc", 37500: "maker-note", 50740: "private", 50828: "original"}
EXTRACT = {33434, 33437, 34855, 36867, 36881, 37380, 37386, 42034, 50708, 50709, 50736, 50741}


def directories(tif):
    root = tif.pages[0]
    dirs = {"ifd0": dict(root.tags.items())}
    aux = int(root.subfiletype != 0)
    for page in root.pages or ():
        name = "raw" if not page.subfiletype else f"aux-{aux}"
        dirs[name] = dict(page.tags.items())
        aux += int(page.subfiletype != 0)

    # tifffile exposes these pointers as decoded dictionaries. Keep TiffTag
    # objects instead, to retain the original type, count and file position.
    fmt = tif.tiff
    for parent, code, name in (("ifd0", 34665, "exif"), ("ifd0", 34853, "gps"),
                               ("exif", 40965, "interop")):
        pointer = dirs.get(parent, {}).get(code)
        if pointer:
            tif.filehandle.seek(pointer.valueoffset)
            count, = struct.unpack(fmt.tagnoformat, tif.filehandle.read(fmt.tagnosize))
            start = tif.filehandle.tell()
            tags = [tifffile.TiffTag.fromfile(tif, offset=start + i * fmt.tagsize)
                    for i in range(count)]
            dirs[name] = {tag.code: tag for tag in tags}
    return dirs


def payload(tag):
    fh = tag.parent.filehandle
    fh.seek(tag.valueoffset)
    return fh.read(tag.valuebytecount)


def label(tags, code):
    # tifffile strips trailing spaces, including lens-model padding.
    if code in tags:
        return payload(tags[code]).split(b"\0", 1)[0].decode() or None


def check_tags(cli, source, dirs, output):
    index = json.loads(subprocess.check_output([cli, "tags", source]))
    actual = sorted((t["directory"], t["tag"], t["field_type"], t["count"]) for t in index)
    expected = sorted((name, k, int(t.dtype), str(t.count))
                      for name, tags in dirs.items() for k, t in tags.items())
    if actual != expected:
        raise ValueError("tags: directory, tag, field type or count mismatch")

    extracted = size = 0
    for name, tags in dirs.items():
        for code, tag in tags.items():
            if name not in ("gps", "interop") and code not in PACKETS and code not in EXTRACT:
                continue
            subprocess.run([cli, "tag", source, name, str(code), output], check=True)
            if output.read_bytes() != payload(tag):
                raise ValueError(f"tag {name} {code}: byte mismatch")
            output.unlink()
            extracted += 1
            size += tag.valuebytecount
    return len(index), extracted, size


def ratios(tag):
    if tag is None:
        return []
    values = tag.value
    return [None if (a, b) == (0, 0) else a / b for a, b in zip(values[::2], values[1::2])]


def compare(actual, **fields):
    # Omit metadata values (especially location and identifiers) from diagnostics.
    for key, expected in fields.items():
        value = actual.get(key)
        if isinstance(expected, float):
            ok = type(value) in (float, int) and math.isclose(value, expected, abs_tol=1e-12, rel_tol=1e-12)
        else:
            ok = value == expected and type(value) is type(expected)
        if not ok:
            raise ValueError(f"info: {key} mismatch")


def check_gps(gps, tags):
    status = label(tags, 9)

    def degrees(code, directions):
        ref = label(tags, code - 1)
        parts = ratios(tags.get(code))
        if status != "V" and ref in directions and len(parts) == 3 and None not in parts:
            sign = 1 if ref == directions[0] else -1
            return sign * sum(v / 60**i for i, v in enumerate(parts))

    altitude = None
    if status != "V" and 6 in tags:
        altitude, = ratios(tags[6])
        if altitude is not None and 5 in tags and tags[5].value in (1, b"\x01"):
            altitude = -altitude
    compare(gps, status=status, date=label(tags, 29),
            latitude=degrees(2, ("N", "S")), longitude=degrees(4, ("E", "W")), altitude=altitude)


def check_info(cli, source, dirs):
    result = subprocess.run([cli, "info", source], capture_output=True, text=True)
    if source.stem in REJECT:
        if result.returncode != 1 or REJECT[source.stem] not in result.stderr:
            raise ValueError("info: expected rejection missing or wrong reason")
        return 0
    result.check_returncode()
    cap = json.loads(result.stdout)["capture"]
    root = dirs["ifd0"]
    tags = {**root, **dirs.get("exif", {})}

    def value(code):
        return tags[code].value if code in tags else None

    def number(code):
        return ratios(tags[code])[0] if code in tags else None

    exposure = number(33434) or None
    if exposure is None and number(37377) is not None:
        exposure = 2 ** -number(37377)
    focal = number(37386) or None
    aperture = number(33437) or None
    av = number(37378)
    if aperture is None and av is not None and (av or focal):
        aperture = 2 ** (av / 2)
    compare(cap, exposure_time=exposure, f_number=aperture, focal_length=focal,
            focal_length_35mm=value(41989) or None, iso=value(34855) or None,
            exposure_bias=number(37380), flash=value(37385), metering_mode=value(37383),
            maker_note_safe=value(50741) == 1, lens_model=label(tags, 42036),
            lens_make=label(tags, 42035), unique_camera_model=label(root, 50708),
            localized_camera_model=label(root, 50709),
            date_time_original=label(tags, 36867), offset_time_original=label(tags, 36881))
    lens = ratios(root.get(50736) or tags.get(42034))
    if not isinstance(cap["lens_info"], list) or len(cap["lens_info"]) != len(lens):
        raise ValueError("info: wrong lens_info length")
    for actual, expected in zip(cap["lens_info"], lens):
        compare({"lens_info": actual}, lens_info=expected)
    if ("gps" in cap) != ("gps" in dirs):
        raise ValueError("info: GPS directory mismatch")
    if "gps" in dirs:
        check_gps(cap["gps"], dirs["gps"])
    packets = sorted((name, k, PACKETS[k], str(t.valuebytecount))
                     for name, fields in dirs.items() for k, t in fields.items() if k in PACKETS and t.count)
    if packets != sorted((p["directory"], p["tag"], p["kind"], p["byte_count"]) for p in cap["packets"]):
        raise ValueError("info: packet inventory mismatch")
    return 1


def main():
    corpus = read_samples() + JXL_SAMPLES + STORAGE_SAMPLES + read_samples("extra_samples.tsv")
    samples = {s["id"]: s for s in corpus}
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--cache", type=Path, required=True)
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--all", action="store_true")
    selection.add_argument("--sample", action="append", choices=samples)
    args = parser.parse_args()
    cli = args.cli.resolve()
    keys = list(samples) if args.all else args.sample or DEFAULT
    logging.getLogger("tifffile").setLevel(logging.ERROR)
    tags = extracts = size = accepted = digests = 0
    with tempfile.TemporaryDirectory() as folder:
        for key in keys:
            print(f"#{key}", flush=True)
            source = sample_file(samples[key], args.cache, False)
            with tifffile.TiffFile(source) as tif:
                dirs = directories(tif)
                n, count, length = check_tags(cli, source, dirs, Path(folder) / "tag.bin")
                tags += n
                extracts += count
                size += length
                accepted += check_info(cli, source, dirs)
                digests += check_photo(cli, source, tif, Path(folder))
    print(f"{len(keys)} files, {tags} tags, {extracts} extracts ({size} bytes), "
          f"{accepted} captures, {len(keys) - accepted} expected rejections, "
          f"{digests} digests with corresponding mismatches detected")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
