#!/usr/bin/env python3
"""Independent DNG digest and original-file checks using tifffile, hashlib and zlib.

verify_metadata.py calls check_photo on each photographic input with a checksum.
This program also generates layered Classic TIFF and BigTIFF fixtures locally.
"""
import argparse
from hashlib import md5
import json
from pathlib import Path
from struct import pack
import subprocess
import tempfile
import zlib

import numpy as np
import tifffile

from test_cli import fixture
from verify_auxiliary import write_auxiliary


def digest(data):
    return md5(data, usedforsecurity=False).digest()


def tiles(a):
    a = a.reshape(*a.shape[:2], -1)
    return digest(b"".join(digest(a[y:y+256, x:x+256].transpose(2, 0, 1).tobytes())
                           for y in range(0, a.shape[0], 256) for x in range(0, a.shape[1], 256)))


def check(cli, path, expected, *, wrong=()):
    result = subprocess.run([cli, "verify", path], capture_output=True, text=True)
    failure = bool(wrong or not expected)
    if result.returncode != int(failure):
        raise ValueError(f"{path.name}: verify status {result.returncode}, expected {int(failure)}")
    rows = json.loads(result.stdout)
    if sorted(row["tag"] for row in rows) != sorted(expected):
        raise ValueError(f"{path.name}: missing, repeated or unexpected digest")
    for row in rows:
        tag = row["tag"]
        same = tag not in wrong
        if row["matches"] is not same or row["actual"] != expected[tag].hex() or (
                row["expected"] == row["actual"]) != same:
            raise ValueError(f"{path.name}: incorrect digest result for tag {tag}")


def damage(path, dest, tag):
    # Mutate a new copy, never the CC0 input or a file with the same name.
    data = bytearray(path.read_bytes())
    with tifffile.TiffFile(path) as tif:
        data[tif.pages[0].tags[tag].valueoffset] ^= 1
    with dest.open("xb") as f:
        f.write(data)


def check_photo(cli, path, tif, folder):
    """Reconstruct checksums from the layouts present in the CC0 corpus."""
    root = tif.pages[0]
    tags = [k for k in (50972, 51111) if k in root.tags]
    if not tags:
        return 0
    raw, = [p for p in [root, *(root.pages or ())] if p.subfiletype == 0 and p.photometric in (32803, 34892)]
    expected = {}
    if raw.compression in (34892, 52546):
        blocks = []
        with path.open("rb") as f:
            for offset, length in zip(raw.dataoffsets, raw.databytecounts, strict=True):
                f.seek(offset)
                blocks.append(digest(f.read(length)))
        if raw.compression == 34892 and raw.jpegtables:
            blocks.append(digest(raw.jpegtables))
        for tag in tags:
            expected[tag] = digest(b"".join(blocks))
    else:
        if raw.planarconfig != 1 or raw.sampleformat != 1 or not 8 < raw.bitspersample <= 16:
            raise ValueError("new sample requires a different independent pixel layout")
        a = raw.asarray(maxworkers=2).astype("<u2", copy=False)
        for tag in tags:
            expected[tag] = digest(a.tobytes()) if tag == 50972 else tiles(a)
    for tag in tags:
        if expected[tag] != bytes(root.tags[tag].value):
            raise ValueError(f"{path.name}: reference disagrees with tag {tag}")
        broken = folder / "wrong.dng"
        damage(path, broken, tag)
        check(cli, broken, expected, wrong=[tag])
        broken.unlink()
    check(cli, path, expected)
    return len(expected)


PARTS = {"raw": bytes(range(256)) * 520 + b"end", "resource": b"resource",
         "thm": b"sidecar", "thm-resource": b"sidecar resource"}


def fork(data):
    pieces = [zlib.compress(data[i:i+65536]) for i in range(0, len(data), 65536)]
    offsets = [4 * (len(pieces) + 2)]
    for piece in pieces:
        offsets.append(offsets[-1] + len(piece))
    return pack(f">{len(offsets)+1}I", len(data), *offsets) + b"".join(pieces)


def write_packet_file(path, *, big=False, order="<"):
    packet = (fork(PARTS["raw"]) + fork(PARTS["resource"]) + b"RAW TEST"
              + fork(PARTS["thm"]) + fork(PARTS["thm-resource"]) + b"THM TEST")
    iim = b"\x1c\x01\x5a\x00\x03\x1b%G\x1c\x02\x19\x00\x03" + "雨".encode() + b"\x1c\x02\x19\x00\x02AB"
    seq = b"sequence\0Burst\0frame\0" + pack(">IIB", 2, 3, 0)
    stats = pack(">IIIf", 1, 1, 4, 0.375)
    extra = [(51125, "2I", 4, (0, 1, 2, 14, 1, 1, 12, 14), False),
             (50718, "2I", 2, (1, 2, 1, 1), False), (52550, 7, len(stats), stats, False)]
    root = [(52548, 7, len(seq), seq, False), (33723, 7, len(iim), iim, False),
            (34855, "H", 1, 65535, False), (34864, "H", 1, 3, False), (34867, "I", 1, 102400, False),
            (50827, "s", 0, "../unsafe-name.dng", False), (50828, 7, len(packet), packet, False),
            (50973, 1, 16, digest(packet), False), (50972, 1, 16, bytes(16), False),
            (51111, 1, 16, bytes(16), False)]
    images = write_auxiliary(path, order=order, big=big, extra=extra, root_extra=root)
    image = digest(tiles(images["raw"].astype("<u2")) + tiles(images["alpha"]))
    with tifffile.TiffFile(path, mode="r+") as tif:
        for code in (50972, 51111):
            tif.pages[0].tags[code].overwrite(image)
    return {50972: image, 51111: image, 50973: digest(packet)}


def exercise(cli, path, expected):
    folder = path.parent
    info = json.loads(subprocess.check_output([cli, "info", path]))
    cap = info["capture"]
    if cap["iso"] != 102400 or [r["text"] for r in cap["iptc"] if r["dataset"] == 25] != ["雨", "AB"]:
        raise ValueError("high ISO or ordered UTF-8 IPTC mismatch")
    if info["sequence"] != dict(id="sequence", sequence_type="Burst", frame_info="frame", index=2,
                                 count=3, is_final=False) or info["image_stats"]["weighted_average"] != .375:
        raise ValueError("incorrect sequence or image statistics")
    dest, broken = folder / "part.bin", folder / "wrong.dng"
    for tag in (50972, 51111, 50973, 50828):
        damage(path, broken, tag)
        # check verifies both image tags, leaving archive bytes to verify.
        result = subprocess.run([cli, "check", broken], capture_output=True)
        report = json.loads(result.stdout)
        image = report["image_digest"]
        wrong = [row["tag"] for row in image["checks"] if not row["matches"]]
        failed = tag in (50972, 51111)
        if (wrong != ([tag] if failed else []) or [row["tag"] for row in image["checks"]] != [50972, 51111]
                or image["status"] != ("mismatch" if failed else "match")
                or result.returncode != int(failed or bool(report["issues"]))):
            raise ValueError(f"{path.name}: wrong image digest verdict after changing {tag}")
        if tag != 50828:
            check(cli, broken, expected, wrong=[tag])
        if tag in (50828, 50973):
            p = subprocess.run([cli, "original", broken, dest], capture_output=True)
            if p.returncode != 1 or b"OriginalRawFileDigest mismatch" not in p.stderr or dest.exists():
                raise ValueError("damaged archive was not rejected before writing output")
        broken.unlink()
    check(cli, path, expected)
    for name, data in PARTS.items():
        subprocess.run([cli, "original", path, dest, "--part", name], check=True)
        if dest.read_bytes() != data:
            raise ValueError(f"wrong {name} data")
        if subprocess.run([cli, "original", path, dest], capture_output=True).returncode != 1 or dest.read_bytes() != data:
            raise ValueError("existing output not protected")
        dest.unlink()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--output", type=Path, help="keep generated DNGs in a new folder for backend tests")
    args = parser.parse_args()
    cli = args.cli.resolve()
    with tempfile.TemporaryDirectory() as temp:
        folder = args.output or Path(temp)
        if args.output:
            folder.mkdir()
        plain = folder / "plain.dng"
        plain.write_bytes(fixture())
        check(cli, plain, {})
        for order in ("<", ">"):
            for big in (False, True):
                path = folder / (("big" if big else "classic") + ("-le" if order == "<" else "-be") + ".dng")
                exercise(cli, path, write_packet_file(path, big=big, order=order))
                print(path.name, "four forks, IPTC, high ISO, sequence, statistics, mask and 3 digests passed")


if __name__ == "__main__":
    main()
