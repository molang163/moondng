#!/usr/bin/env python3
"""Compare tags, tag, info and check with tifffile on cached CC0 photographs.

Run: python3 tools/verify_metadata.py --cache /tmp/dngs --cli ./moondng
Use the verify_raw.py cache, or --all with the full verify_auxiliary_photos.py cache.
Use --sample to select additional cameras or the four extra image-digest photos.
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

import numpy as np
import tifffile

from verify_digests import check_photo
from verify_jxl import SAMPLES as JXL_SAMPLES
from verify_profiles import embedded_profiles
from verify_raw import SOF3_TQ, read_samples, sample_file
from verify_storage import SAMPLES as STORAGE_SAMPLES


# Interrupted GPS fixes, unknown coordinates, lens 0/0, TIFF/EP, active GPS,
# big-endian Apple metadata, localized model, rejected main images, missing
# required tags and required opcodes with a zero or understated version.
DEFAULT = ["1087", "5140", "3496", "7273", "4169", "7823", "4264", "1797", "7317", "2649", "1033",
           "882", "2989", "2599", "1372", "1955", "7751", "1110"]
PACKETS = {700: "xmp", 33723: "iptc", 37500: "maker-note", 50740: "private", 50828: "original"}
EXTRACT = {33434, 33437, 34855, 36867, 36881, 37380, 37386, 42034, 50708, 50709, 50736, 50741}


def directories(tif):
    root = tif.pages[0]
    dirs, issues = {}, []

    def collect(name, tags):
        fields = dirs[name] = {}
        for tag in tags:
            if tag.code in fields:
                issues.append(f"{name}.{tag.code}")
            fields[tag.code] = tag

    collect("ifd0", root.tags.values())
    aux = int(root.subfiletype != 0)
    # Inspect the physical link before asking tifffile to follow it. On
    # the Redmi Note it reads part of ForwardMatrix2 as a directory count.
    fmt, fh = tif.tiff, tif.filehandle
    fh.seek(root.offset)
    entries, = struct.unpack(fmt.tagnoformat, fh.read(fmt.tagnosize))
    fh.seek(entries * fmt.tagsize, 1)
    link, = struct.unpack(fmt.offsetformat, fh.read(fmt.offsetsize))
    inside_value = any(tag.dtype in (3, 4, 5, 8, 9, 10, 11, 12, 16, 17)
                       and tag.valuebytecount > fmt.offsetsize
                       and tag.valueoffset <= link < tag.valueoffset + tag.valuebytecount
                       for tag in root.tags.values())
    if inside_value:
        # Do not reproduce the decoder's decision just from the overlap.
        # The count of a private tag could be corrupt instead of the link.
        fh.seek(link)
        n, = struct.unpack(fmt.tagnoformat, fh.read(fmt.tagnosize))
        end = fh.tell() + n * fmt.tagsize + fmt.offsetsize
        if n:
            if end <= fh.size and not any(link < start < end for start in root.dataoffsets):
                raise ValueError("NextIFD overlaps a tag but could contain an image")
        else:
            tail, = struct.unpack(fmt.offsetformat, fh.read(fmt.offsetsize))
            if 0 < tail < fh.size:
                raise ValueError("empty NextIFD overlaps a tag but could lead to an image")
        issues.append("ifd0.next")
    following = [] if inside_value else tif.pages[1:]
    # Full-size and preview images can occur in either list. Some files also
    # link Exif through NextIFD. Read that directory via its typed pointer below.
    pointers = {root.tags[k].valueoffset for k in (34665, 34853) if k in root.tags}
    for page in [*following, *(root.pages or ())]:
        if page.offset in pointers:
            continue
        name = "raw" if not page.subfiletype else f"aux-{aux}"
        collect(name, page.tags.values())
        aux += int(page.subfiletype != 0)

    # tifffile exposes these pointers as decoded dictionaries. Keep TiffTag
    # objects instead, to retain the original type, count and file position.
    for parent, code, name in (("ifd0", 34665, "exif"), ("ifd0", 34853, "gps"),
                               ("exif", 40965, "interop")):
        pointer = dirs.get(parent, {}).get(code)
        if pointer:
            tif.filehandle.seek(pointer.valueoffset)
            count, = struct.unpack(fmt.tagnoformat, tif.filehandle.read(fmt.tagnosize))
            start = tif.filehandle.tell()
            tags = [tifffile.TiffTag.fromfile(tif, offset=start + i * fmt.tagsize)
                    for i in range(count)]
            collect(name, tags)
            tif.filehandle.seek(start + count * fmt.tagsize)
            if struct.unpack(fmt.offsetformat, tif.filehandle.read(fmt.offsetsize))[0]:
                issues.append(f"{name}.next")
    return dirs, issues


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
            if (name not in ("gps", "interop") and code not in PACKETS and code not in EXTRACT
                    and tag.count and not (code in (50706, 50707) and tag.count > 4)):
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


def gps_degrees(tags, code, directions, limit):
    status = label(tags, 9)
    ref = label(tags, code - 1)
    parts = ratios(tags.get(code))
    if status == "V" or ref not in directions or len(parts) != 3 or None in parts:
        return None, False
    value = sum(v / 60**i for i, v in enumerate(parts))
    if min(parts) < 0 or value > limit or max(parts[1:]) >= 60:
        return None, True
    return (value if ref == directions[0] else -value), False


def check_gps(gps, tags):
    status = label(tags, 9)
    altitude = None
    if status != "V" and 6 in tags:
        altitude, = ratios(tags[6])
        if altitude is not None and 5 in tags and tags[5].value in (1, b"\x01"):
            altitude = -altitude
    compare(gps, status=status, date=label(tags, 29),
            latitude=gps_degrees(tags, 2, ("N", "S"), 90)[0],
            longitude=gps_degrees(tags, 4, ("E", "W"), 180)[0], altitude=altitude)


def table_issues(tags, prefix=""):
    for dims, field, entries in (
            (50937, "ProfileHueSatMapDims", ((50938, "ProfileHueSatMapData1"),
                                             (50939, "ProfileHueSatMapData2"),
                                             (52537, "ProfileHueSatMapData3"))),
            (50981, "ProfileLookTableDims", ((50982, "ProfileLookTableData"),))):
        for code, name in entries:
            if code not in tags or not tags[code].count:
                continue
            if dims not in tags:
                yield prefix + field
                break
            h, s, v = tags[dims].value
            grid = np.asarray(tags[code].value).reshape(v, h, s, 3)
            if np.any(grid[:, :, 0, 2] != 1):
                yield prefix + name


def valid_masked_areas(raw, full):
    tag = raw[50830]
    if 50829 not in raw or tag.dtype not in (3, 4) or tag.count % 4:
        return False
    # All rectangles, including the active area, must be disjoint.
    seen = [raw[50829].value]
    for top, left, bottom, right in np.asarray(tag.value).reshape(-1, 4):
        if not (0 <= top < bottom <= full[2] and 0 <= left < right <= full[3]):
            return False
        if any(max(top, t) < min(bottom, b) and max(left, l) < min(right, r)
               for t, l, b, r in seen):
            return False
        seen.append((top, left, bottom, right))
    return True


def check_compatibility(report, dirs, directory_issues):
    """Reconstruct the reader floor for the CC0 corpus from original TIFF values."""
    issues = list(directory_issues)
    issues.extend(f"{name}.{code}" for name, tags in dirs.items()
                  for code, tag in tags.items() if not tag.count)
    dirs = {name: {code: tag for code, tag in tags.items() if tag.count}
            for name, tags in dirs.items()}
    root = dirs["ifd0"]
    raw = dirs.get("raw", root)
    if 50730 in root and payload(root[50730]) == bytes(8):
        issues.append("BaselineExposure")
    hints = {**root, **raw}
    if 50738 in hints and hints[50738].value[1] == 0:
        issues.append("AntiAliasStrength")
    if 51041 in hints and hints[51041].dtype != 12:
        issues.append("NoiseProfile")
    for code, name in [(50706, "DNGVersion"), (50707, "DNGBackwardVersion")]:
        if code in root and root[code].count > 4:
            issues.append(name)
    version = payload(root[50706])[:4]
    backward = payload(root[50707])[:4] if 50707 in root else version[:2] + b"\0\0"
    if version[0] > 1:
        issues.append("DNGVersion")
    issues.extend(table_issues(root))
    if 50933 in root:
        if not label(root, 50936):
            issues.append("ProfileName")
        profiles = embedded_profiles(root[50933].parent.filehandle.path, root[50933].value)
        for index, tags in enumerate(profiles, 1):
            if not label(tags, 50936):
                issues.append(f"profile-{index}.ProfileName")
            issues.extend(table_issues(tags, f"profile-{index}."))
    minima = [(1, 0, 0, 0)]

    def value(tags, code, default=None):
        return tags[code].value if code in tags else default

    def dotted(v):
        return ".".join(map(str, v))

    def valid_ascii(tags, code):
        if code not in tags or tags[code].dtype != 2:
            return False
        data = payload(tags[code])
        return (data.isascii() and data.endswith(b"\0")
                and bool(data.partition(b"\0")[0].strip()))

    full = (0, 0, value(raw, 257), value(raw, 256))
    if tuple(value(raw, 50829, full)) != full:
        minima.append((1, 1, 0, 0))
    if value(raw, 50975, 1) != 1 or tuple(value(raw, 50974, (1, 1))) != (1, 1):
        minima.append((1, 2, 0, 0))
    if value(raw, 52547, 1) != 1:
        minima.append((1, 7, 1, 0))
        if version < bytes((1, 7, 1, 0)):
            issues.append("DNGVersion")
    if value(raw, 50711, 1) >= 6:
        minima.append((1, 3, 0, 0))
        if version < bytes((1, 3, 0, 0)):
            issues.append("DNGVersion")
    for code in (51008, 51009, 51022):
        if code not in raw:
            continue
        data = payload(raw[code])
        count, = struct.unpack_from(">I", data)
        at = 4
        for _ in range(count):
            op, v, flags, length = struct.unpack_from(">I4sII", data, at)
            if not flags & 1:
                minima.extend([tuple(v), (1, 6 if op == 14 else 3, 0, 0)])
            at += 16 + length
    compression = value(raw, 259)
    if (compression == 8 and np.all(np.asarray(value(raw, 339, 1)) == 1)
            and np.atleast_1d(value(raw, 258))[0] in (8, 16)):
        issues.append("Compression")
    # A floating-point Deflate image has two independent requirements.
    for used, since in ((3 in np.atleast_1d(value(raw, 339, 1)), (1, 4, 0, 0)),
                        (compression in (8, 34892), (1, 4, 0, 0)),
                        (compression == 52546, (1, 7, 0, 0))):
        if used:
            minima.append(since)
            if version < bytes(since):
                issues.append("DNGVersion")
    if 255 in (value(root, 50778), value(root, 50779)):
        minima.append((1, 6, 0, 0))
    gps = dirs.get("gps", {})
    invalid_axes = 0
    for code, refs, limit, name in [(2, ("N", "S"), 90, "GPSLatitude"),
                                     (4, ("E", "W"), 180, "GPSLongitude")]:
        degrees, invalid = gps_degrees(gps, code, refs, limit)
        invalid_axes += invalid
        if invalid or (degrees is not None and gps[code].dtype == 10):
            issues.append(name)
    if invalid_axes < 2 and label(gps, 9) != "V" and 6 in gps and gps[6].dtype == 10:
        issues.append("GPSAltitude")
    exif = {**root, **dirs.get("exif", {})}
    for code, name in [(33434, "ExposureTime"), (33437, "FNumber"), (37386, "FocalLength")]:
        if code in exif and exif[code].dtype != 5:
            issues.append(name)
    lens = root.get(50736) or exif.get(42034)
    if lens is not None and lens.dtype == 10:
        issues.append("LensInfo")
    if (37378 in exif and exif[37378].dtype == 10 and
            (33437 not in exif or not ratios(exif[33437])[0])):
        issues.append("ApertureValue")
    for code, name in [(50972, "RawImageDigest"), (50973, "OriginalRawFileDigest"),
                       (51111, "NewRawImageDigest")]:
        if code in root and root[code].dtype != 1:
            issues.append(name)
    for name, tags in dirs.items():
        if name != "ifd0" and not name.startswith("aux-"):
            continue
        role = value(tags, 254, 0)
        if role == 4:
            minima.append((1, 4, 0, 0))
        if role in (1, 65537) and 50970 in tags:
            default = {0: 1, 1: 1, 2: 2, 6: 2}.get(value(tags, 262), 0)
            if value(tags, 50970) != default:
                minima.append((1, 2, 0, 0))
        since = {65537: 2, 4: 4, 5: 4, 8: 5, 9: 5, 16: 5, 65540: 6}.get(role)
        if since and version < bytes((1, since, 0, 0)):
            issues.append("DNGVersion")
        photo = {4: 4, 5: 4, 8: 51177, 9: 51177, 16: 34892, 65540: 52527}.get(role)
        if photo and value(tags, 262) != photo:
            issues.append("PhotometricInterpretation")
        if role == 16 and not valid_ascii(tags, 51182):
            issues.append("EnhanceParams")
        if role == 65540 and not valid_ascii(tags, 52526):
            issues.append("SemanticName")
        if role:
            codec = value(tags, 259, 1)
            floating = 3 in np.atleast_1d(value(tags, 339, 1))
            if codec == 52546 and version < bytes((1, 7, 0, 0)):
                issues.append("DNGVersion")
            elif (floating or codec in (8, 34892)) and version < bytes((1, 4, 0, 0)):
                issues.append("DNGVersion")
    if (52525 in raw or 52525 in root) and version < bytes((1, 6, 0, 0)):
        issues.append("DNGVersion")
    if 50830 in raw:
        if not valid_masked_areas(raw, full):
            issues.append("MaskedAreas")
        if not {50714, 50715, 50716}.intersection(raw):
            issues.append("BlackLevel")
    if 50713 not in raw and 50714 in raw and raw[50714].count > value(raw, 277, 1):
        issues.append("BlackLevel")
    orientation = root.get(274, raw.get(274))
    if orientation is None or orientation.dtype != 3 or orientation.value in (0, 9):
        issues.append("Orientation")
    if not valid_ascii(root, 50708):
        issues.append("UniqueCameraModel")
    if 50721 not in root and (value(raw, 262) == 32803 or value(raw, 277, 1) > 1):
        issues.append("ColorMatrix1")
    if backward > version or tuple(backward) < max(minima):
        issues.append("DNGBackwardVersion")
    compare(report, file_version=dotted(version), backward_version=dotted(backward),
            backward_version_explicit=50707 in root, minimum_reader=dotted(max(minima)))
    if sorted(i["field"] for i in report["issues"]) != sorted(issues):
        raise ValueError(f"check: expected {issues}, got {report['issues']}")
    return len(issues)


def check_info(cli, source, dirs, directory_issues):
    result = subprocess.run([cli, "info", source], capture_output=True, text=True)
    check = subprocess.run([cli, "check", source], capture_output=True, text=True)
    result.check_returncode()
    info = json.loads(result.stdout)
    if source.stem == "7317":
        # Paired rows in a 12-bit SOF1 frame are a readable camera extension.
        directory_issues = [*directory_issues, "Compression"]
    elif source.stem in SOF3_TQ:
        directory_issues = [*directory_issues, "SOF3"]
    expected = info["compatibility"]
    issues = check_compatibility(expected, dirs, directory_issues)
    if source.stem == "3214":
        # Only check inspects the DJI strip layout. The 480x360 preview
        # declares 2x2 subsampling but holds two padded 480x368 planes.
        nv16 = dict(field="image 2", message="DJI preview reports 4:2:0, using padded NV16")
        expected = {**expected, "issues": [*expected["issues"], nv16]}
        issues += 1
    root = dirs["ifd0"]
    report = json.loads(check.stdout)
    rows = []
    for tag in (50972, 51111):
        if tag in root:
            stored = payload(root[tag]).hex()
            rows.append(dict(tag=tag, expected=stored, actual=stored, matches=True))
    if report.pop("image_digest") != dict(status="match" if rows else "absent", checks=rows):
        raise ValueError("check: incorrect image digest report")
    if (check.returncode != int(issues > 0) or bool(check.stderr) != bool(issues)
            or report != expected):
        raise ValueError("check: wrong exit status or inconsistent report")
    cap = info["capture"]
    orientation = root.get(274, dirs.get("raw", {}).get(274))
    stored = orientation.value if orientation else 1
    if isinstance(stored, bytes):
        stored, = stored
    if info["orientation"] != (1 if stored in (0, 9) else stored):
        raise ValueError(f"wrong display orientation for {stored}")
    hints = {**root, **dirs.get("raw", {})}
    if 50730 in root and payload(root[50730]) == bytes(8):
        offset = ratios(root.get(51109))
        shot = label(root, 50934)
        if shot and shot != label(root, 50936) and 50933 in root:
            for profile in embedded_profiles(source, root[50933].value):
                if profile.valueof(50936) == shot:
                    offset = ratios(profile.get(51109))
                    break
        compare(info["camera"], baseline_ev=offset[0] if offset else 0.0)
    if 50738 in hints and hints[50738].value[1] == 0:
        compare(info["hints"], anti_alias_strength=1.0)
    if 51041 in hints and hints[51041].dtype in (5, 10):
        coefficients = ratios(hints[51041])
        models = info["hints"]["noise_profile"]
        if 2 * len(models) != len(coefficients):
            raise ValueError("info: wrong number of noise coefficients")
        for model, scale, offset in zip(models, coefficients[::2], coefficients[1::2]):
            compare(model, scale=scale, offset=offset)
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
    gps = dirs.get("gps", {})
    bad_fix = (gps_degrees(gps, 2, ("N", "S"), 90)[1] and
               gps_degrees(gps, 4, ("E", "W"), 180)[1])
    if ("gps" in cap) != ("gps" in dirs and not bad_fix):
        raise ValueError("info: GPS fix mismatch")
    if "gps" in cap:
        check_gps(cap["gps"], gps)
    packets = sorted((name, k, PACKETS[k], str(t.valuebytecount))
                     for name, fields in dirs.items() for k, t in fields.items() if k in PACKETS and t.count)
    if packets != sorted((p["directory"], p["tag"], p["kind"], p["byte_count"]) for p in cap["packets"]):
        raise ValueError("info: packet inventory mismatch")
    return 1, issues


def main():
    corpus = read_samples() + JXL_SAMPLES + STORAGE_SAMPLES + read_samples("extra_samples.tsv")
    # The 257-file set has four more images with digests beyond the original
    # survey and the two scanners. Keep the established --all survey at 91.
    extra = [s for s in read_samples("regression_samples.tsv") if s["id"] in {"1383", "2912", "3023", "3662"}]
    samples = {s["id"]: s for s in corpus + read_samples("compat_samples.tsv") + extra}
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--cache", type=Path, required=True)
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument("--all", action="store_true")
    selection.add_argument("--sample", action="append", choices=samples)
    args = parser.parse_args()
    cli = args.cli.resolve()
    keys = [s["id"] for s in corpus] if args.all else args.sample or DEFAULT
    logging.getLogger("tifffile").setLevel(logging.ERROR)
    tags = extracts = size = accepted = digests = issues = flagged = 0
    with tempfile.TemporaryDirectory() as folder:
        for key in keys:
            print(f"#{key}", flush=True)
            source = sample_file(samples[key], args.cache, False)
            with tifffile.TiffFile(source) as tif:
                dirs, directory_issues = directories(tif)
                n, count, length = check_tags(cli, source, dirs, Path(folder) / "tag.bin")
                tags += n
                extracts += count
                size += length
                n, count = check_info(cli, source, dirs, directory_issues)
                accepted += n
                issues += count
                flagged += count > 0
                digests += check_photo(cli, source, tif, Path(folder))
    print(f"{len(keys)} files, {tags} tags, {extracts} extracts ({size} bytes), "
          f"{accepted} captures, {len(keys) - accepted} expected rejections, "
          f"{issues} compatibility issues across {flagged} files, "
          f"{digests} digests with corresponding mismatches detected")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
