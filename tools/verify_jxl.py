#!/usr/bin/env python3
"""Compare stored LinearRaw samples with djxl, before LUTs or orientation.

Download once: python3 tools/verify_jxl.py --cache /tmp/dngs --fetch-only
Run offline:   python3 tools/verify_jxl.py --cache /tmp/dngs --cli ./moondng
Requires djxl and the Python dependencies of verify_render.py for comparison.
"""
import argparse
import json
import math
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from verify_raw import sample_file

# CC0 1.0, checked 2026-12-23 against https://raw.pixls.us/json/getrepository.php?set=all
# and https://rawdb.dnglab.org/api/sets/{Samsung/S24,Apple/iPhone%2015%20Pro}.
PIXLS = "https://raw.pixls.us/getfile.php/"
RAWDB = "https://rawdb.dnglab.org/api/download/"
SAMPLES = [
    dict(id="sam24-16", limit=0,
         sha256="686cf467c5dda72d157ec470a83509218105e7998f3d9495f7e81206f85706a2",
         url=RAWDB + "Samsung/S24/raw_modes/Samsung_Galaxy_S24_12_MB_T_16bit_jpegxl.dng"),
    dict(id="apple15", limit=1,
         sha256="c9c27aaa6c762750ed0ddfcb816c991447464c73a750901158c7a9ced6e53f9e",
         url=RAWDB + "Apple/iPhone%2015%20Pro/raw_modes/Apple_iPhone15_pro_jpegxl_linear_no_opcodes.dng"),
    dict(id="sam24-14", limit=0,
         sha256="5b21c9586dc4dfe959510595a04b3eda5d30a69abf95021ec19fe37fcade76ea",
         url=RAWDB + "Samsung/S24/raw_modes/Samsung_Galaxy_S24_50_MB_14bit_jpegxl.dng"),
    dict(id="7783", limit=0,
         sha256="8f0ddc0a672503a840995a6901b16d3650f4c41b8c775e66a553b30222a69864",
         url=PIXLS + "7783/nice/Samsung%20-%20SM-S901E%20-%204:3.dng"),
    dict(id="7023", limit=1,
         sha256="090e01f9a7a860b2f2f0ead770b8a9ba3b17ea98dc1997835c6bda2fc0a2ae54",
         url=PIXLS + "7023/nice/Canon%20-%20EOS%207D%20Mark%20II%20-%2016bit%20%283:2%29.dng"),
]


def promote_enhanced(source, work):
    """#7023 has a SOF3 main image. Swap only the two NewSubfileType tags in a copy."""
    import tifffile

    copy = work / "enhanced.dng"
    shutil.copyfile(source, copy)
    with tifffile.TiffFile(copy, mode="r+") as tif:
        main, enhanced = tif.pages[0].pages[:2]
        if (main.subfiletype, main.compression, enhanced.subfiletype, enhanced.compression) != (0, 7, 16, 52546):
            raise ValueError("unexpected main or enhanced IFD in #7023")
        main.tags[254].overwrite(16)
        enhanced.tags[254].overwrite(0)
    return copy


def check_info(info, page):
    # The 14-bit S24 stores its values in a 16-bit JXL stream without scaling.
    expected = dict(compression=52546, bits=page.bitspersample, jxl_bits=16,
                    ifd_offset=page.offset, width=page.imagewidth, height=page.imagelength,
                    samples_per_pixel=3)
    for name, value in expected.items():
        if info.get(name) != value:
            raise ValueError(f"info {name}: expected {value}, got {info.get(name)}")
    for name, tag in (("jxl_distance", 52553), ("jxl_effort", 52554), ("jxl_decode_speed", 52555)):
        value = page.tags.valueof(tag)
        if value is None:
            if name in info:
                raise ValueError(f"info should omit absent {name}")
        elif not math.isclose(info.get(name, -1), value, rel_tol=1e-6):
            raise ValueError(f"info {name}: expected {value}, got {info.get(name)}")


def compare(tif, page, output, work, limit):
    import numpy as np
    from verify_render import read_ppm16

    height, width, _ = page.shape
    w, h = page.tilewidth or width, page.tilelength or page.rowsperstrip
    nx = (width + w - 1) // w
    if output.stat().st_size != width * height * 6:
        raise ValueError("unexpected raw byte count")
    raw = np.memmap(output, dtype="<u2", mode="r", shape=page.shape)
    jxl, ppm = work / "block.jxl", work / "block.ppm"
    count = total = peak = 0
    for i, (offset, size) in enumerate(zip(page.dataoffsets, page.databytecounts)):
        tif.filehandle.seek(offset)
        jxl.write_bytes(tif.filehandle.read(size))
        subprocess.run(["djxl", jxl, ppm, "--quiet", "--num_threads=2"], check=True)
        reference = read_ppm16(ppm, w, h)
        y, x = i // nx * h, i % nx * w
        tile = raw[y:y+h, x:x+w]
        # Skip right/bottom padding and bound scratch space on full-frame strips.
        for row in range(0, tile.shape[0], 64):
            block = tile[row:row+64]
            expected = reference[row:row+len(block), :tile.shape[1]]
            delta = np.abs(np.subtract(block, expected, dtype=np.int32))
            count += delta.size
            total += int(delta.sum())
            peak = max(peak, int(delta.max()))
        del expected, reference
        ppm.unlink()
    if count != raw.size:
        raise ValueError(f"compared {count}/{raw.size} samples")
    print(f"{count:,} values, max_abs={peak}, mean_abs={total / count:.9f}", flush=True)
    if peak > limit:
        raise ValueError(f"raw differs from djxl by {peak}, allowed {limit}")


def verify(cli, source, work, sample):
    import tifffile

    if sample["id"] == "7023":
        source = promote_enhanced(source, work)
    with tifffile.TiffFile(source) as tif:
        root = tif.pages[0]
        page = root if root.subfiletype == 0 else next(p for p in root.pages if p.subfiletype == 0)
        if page.photometric != 34892 or page.compression != 52546:
            raise ValueError("expected a JPEG XL LinearRaw main image")
        check_info(json.loads(subprocess.check_output([cli, "info", source])), page)
        output = work / "out.raw"
        subprocess.run([cli, "raw", source, output], check=True)
        compare(tif, page, output, work, sample["limit"])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cache", required=True, type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--fetch-only", action="store_true", help="download missing files and verify SHA-256")
    mode.add_argument("--cli", type=Path, help="moondng executable (offline verification)")
    parser.add_argument("--sample", action="append", choices=[s["id"] for s in SAMPLES],
                        help="restrict to one file, repeat for several")
    args = parser.parse_args()
    if args.fetch_only:
        args.cache.mkdir(parents=True, exist_ok=True)
    for sample in SAMPLES:
        if args.sample and sample["id"] not in args.sample:
            continue
        print(f"#{sample['id']}", end=" ", flush=True)
        source = sample_file(sample, args.cache, args.fetch_only)
        if args.fetch_only:
            print("SHA-256 OK")
        else:
            with tempfile.TemporaryDirectory() as folder:
                verify(args.cli.resolve(), source, Path(folder), sample)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
