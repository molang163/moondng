#!/usr/bin/env python3
"""Check moondng raw against LibRaw using the CC0 files in samples.tsv.

Use --sample for additional camera regressions and Blackmagic #4439 and #4440.

Download once: python3 tools/verify_raw.py --cache /tmp/dngs --fetch-only
Run offline:   python3 tools/verify_raw.py --cache /tmp/dngs --cli ./moondng
Requires Python 3.9+, plus c++, pkg-config and LibRaw headers for the offline run.
Lossy JPEG comparisons also use numpy, tifffile and imagecodecs.
"""
import argparse
import csv
import hashlib
from pathlib import Path
import json
import shlex
import shutil
import subprocess
import sys
import tempfile
from time import sleep
from urllib.error import HTTPError, URLError
from urllib.request import urlopen

TOOLS = Path(__file__).resolve().parent
BLACKMAGIC_DCT = {"4439", "4440", "7317"}
# Lossless SOF3 with unused Tq = 1 in every tile.
SOF3_TQ = {"2061", "2599", "3229"}


def read_samples(filename="samples.tsv"):
    with (TOOLS / filename).open(encoding="utf-8") as f:
        samples = list(csv.DictReader((line for line in f if not line.startswith("#")), delimiter="\t"))
    if not samples:
        raise ValueError(f"empty {filename}")
    return samples


def verify_hash(path, expected):
    actual = hashlib.sha256(path.read_bytes()).hexdigest()
    if actual != expected:
        raise ValueError(f"{path}: SHA-256 mismatch, expected {expected}, got {actual}")


def sample_file(sample, cache, fetch):
    path = cache / (sample["id"] + ".dng")
    if path.exists():
        verify_hash(path, sample["sha256"])
    elif fetch:
        # Keep incomplete downloads out of the cache under their final names.
        with tempfile.TemporaryDirectory(dir=cache) as folder:
            temp = Path(folder) / path.name
            for attempt in range(3):
                try:
                    with urlopen(sample["url"], timeout=60) as response, temp.open("wb") as out:
                        shutil.copyfileobj(response, out)
                    break
                except (URLError, TimeoutError, ConnectionError) as exc:
                    if attempt == 2 or (isinstance(exc, HTTPError) and
                                        exc.code < 500 and exc.code not in (408, 429)):
                        raise
                    delay = 5 * (attempt + 1)
                    print(f"{exc}, retrying in {delay}s", file=sys.stderr)
                    sleep(delay)
            verify_hash(temp, sample["sha256"])
            temp.replace(path)
    else:
        raise FileNotFoundError(f"{path} missing, run with --fetch-only first")
    return path


def build_reference(folder):
    flags = subprocess.check_output(["pkg-config", "--cflags", "--libs", "libraw"], text=True)
    binary = folder / "libraw_compare"
    subprocess.run(["c++", "-std=c++11", "-O2", TOOLS / "libraw_compare.cpp",
                    "-o", binary, *shlex.split(flags)], check=True)
    return binary


def check_dct(source, output, info, reference):
    """Check the 8-bit codes directly, then in LibRaw's 16-bit unpack domain."""
    import imagecodecs
    import numpy as np
    import tifffile
    from render_reference import opcodes, polynomial

    with tifffile.TiffFile(source) as tif:
        page = next(p for p in tif.pages[0].pages if p.photometric == 34892 and not p.subfiletype)
        shape = (info["height"], info["width"], 3)
        if (page.shape != shape or page.bitspersample != 8 or page.compression != 34892
                or info["bits"] != 8 or info["ifd_offset"] != page.offset):
            raise ValueError("expected an 8-bit lossy JPEG LinearRaw main image")
        pixels = page.asarray(maxworkers=1)
        codes = np.fromfile(output, "<u2").reshape(shape)
        delta = np.abs(codes.astype(np.int32) - pixels)
        count, peak = np.count_nonzero(delta), delta.max()
        print(f"{imagecodecs.jpeg8_version()} RGB8: differences={count}/{codes.size}, "
              f"max_abs={peak}", flush=True)
        if count:
            y, x, c = np.unravel_index(delta.argmax(), shape)
            raise ValueError(f"JPEG mismatch at ({x},{y}) channel {c}: "
                             f"moondng={codes[y,x,c]}, reference={pixels[y,x,c]}")
        del delta, pixels

        # These fixtures carry one full-frame polynomial per plane. LibRaw
        # applies them during unpack, truncating to uint16. Prove that every
        # 8-bit code remains distinguishable before comparing all the words.
        curves = list(opcodes(page.tags, 51009))
        if len(curves) != 3 or info["polynomial_count"] != 3:
            raise ValueError("expected three MapPolynomial opcodes")
        lut = np.empty((256, 3), dtype="<u2")
        for c, (op, flags, payload) in enumerate(curves):
            if op != 8 or flags & 1:
                raise ValueError("expected required MapPolynomial")
            area, coeffs = polynomial(payload)
            if area != (0, 0, *shape[:2], c, 1, 1, 1):
                raise ValueError("expected a full-frame per-channel curve")
            mapped = np.polynomial.polynomial.polyval(np.arange(256) / 255, coeffs)
            lut[:, c] = mapped.clip(0, 1) * 65535
        if not np.all(lut[1:] > lut[:-1]):
            raise ValueError("ambiguous LibRaw curve, distinct RGB8 codes required")
        expanded = output.with_suffix(".mapped")
        lut[codes, np.arange(3)].tofile(expanded)
        subprocess.run([reference, source, expanded], check=True)
        expanded.unlink()


def check_cfa_dct(cli, reference, source, info, output):
    """Compare Blackmagic 12-bit tiles before and after LinearizationTable."""
    import imagecodecs
    import numpy as np
    import tifffile

    with tifffile.TiffFile(source) as tif:
        page = tif.pages[0]
        w, h = page.tilewidth, page.tilelength
        shape = (page.imagelength, page.imagewidth)
        if (page.photometric != 32803 or page.bitspersample != 12 or page.compression != 7
                or (info["height"], info["width"]) != shape or info["bits"] != 12
                or info["compression"] != 7 or info["samples_per_pixel"] != 1
                or info["bayer"] == "NoCFA" or info["color_planes"] != 3
                or "Compression" not in [e["field"] for e in info["compatibility"]["issues"]]
                or info.get("first_sof3") or info["linearization_entries"] != 4096
                or info["ifd_offset"] != page.offset or h != shape[0]
                or w * len(page.dataoffsets) != shape[1]):
            raise ValueError("expected full-height 12-bit CFA JPEG tiles")
        codes = np.fromfile(output, "<u2").reshape(shape)
        for i, (offset, count) in enumerate(zip(page.dataoffsets, page.databytecounts)):
            tif.filehandle.seek(offset)
            tile = imagecodecs.jpeg_decode(tif.filehandle.read(count))
            # A JPEG row holds the even CFA row, then the odd one.
            if tile.shape != (h // 2, 2 * w) or not np.array_equal(
                    tile.reshape(h, w), codes[:, i*w:(i+1)*w]):
                raise ValueError(f"12-bit JPEG mismatch in tile {i}")
        table = np.asarray(page.tags[50712].value, dtype="<u2")
    # LibRaw's floating IDCT can differ by a code and retain highlights
    # above 4095 when the normal linearization table is disabled.
    raw = subprocess.check_output([reference, source, "-", "--stored"])
    unpacked = np.frombuffer(raw, "=u2").reshape(shape)
    delta = np.abs(np.subtract(codes, unpacked.clip(max=4095), dtype=np.int32))
    if delta.max() > 1:
        raise ValueError(f"Blackmagic LibRaw difference exceeds one code: {delta.max()}")
    linear = output.with_suffix(".linear")
    subprocess.run([cli, "raw", source, linear, "--linearized"], check=True)
    if not np.array_equal(table[codes], np.fromfile(linear, "<u2").reshape(shape)):
        raise ValueError("Blackmagic LinearizationTable mismatch")
    linear.unlink()
    return f"JPEG12 and LUT exact, {codes.size:,} values, LibRaw max_abs={delta.max()}"


def check_raw(cli, reference, source, sample, output):
    expected = sample["expected"]
    info = json.loads(subprocess.check_output([cli, "info", source]))
    has_lut = info["linearization_entries"] > 0
    rgb = info["samples_per_pixel"] == 3
    kind = ("rgb-lut" if has_lut else "rgb") if rgb else ("lut" if has_lut else "ok")
    if has_lut and info["compression"] == 7 and not info.get("first_sof3"):
        kind = "cfa-dct"
    if rgb and not has_lut and info["compression"] == 34892:
        kind = "rgb-dct"
    if not has_lut and info["samples_per_pixel"] == 1 and info["bayer"] == "NoCFA":
        kind = "mono"
    if not has_lut and info["samples_per_pixel"] == 1 and info["bayer"] == "XTrans":
        kind = "xtrans"
    if (str(info["compression"]) != sample["compression"] or expected != kind or
            info["samples_per_pixel"] not in (1, 3) or (rgb or kind == "mono") != (info["bayer"] == "NoCFA") or
            info["color_planes"] != (1 if kind == "mono" else 3)):
        raise ValueError(f"unexpected compression, layout or linearization table for {source.name}")
    for expand in ([False, True] if has_lut and kind != "cfa-dct" else [False]):
        options = ["--linearized"] if expand else []
        subprocess.run([cli, "raw", source, output, *options], check=True)
        mode = ["--stored"] if has_lut and not expand else []
        if kind == "cfa-dct":
            print(check_cfa_dct(cli, reference, source, info, output))
        elif kind == "rgb-dct":
            check_dct(source, output, info, reference)
        elif subprocess.run([reference, source, output, *mode]).returncode:
            raise ValueError(f"LibRaw comparison failed for {source.name}")
        output.unlink()
    return info["width"] * info["height"] * info["samples_per_pixel"]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cache", required=True, type=Path, help="directory containing <id>.dng")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--fetch-only", action="store_true", help="download missing files and verify SHA-256")
    mode.add_argument("--cli", type=Path, help="moondng executable (offline verification)")
    samples = read_samples()
    available = samples + read_samples("compat_samples.tsv")
    available += [dict(s, compression="7", expected="cfa-dct")
                  for s in read_samples("regression_samples.tsv") if s["id"] in BLACKMAGIC_DCT]
    parser.add_argument("--sample", choices=[s["id"] for s in available], action="append",
                        help="select a camera sample by ID, repeat for several")
    args = parser.parse_args()
    if args.sample:
        samples = [s for s in available if s["id"] in args.sample]
    if args.fetch_only:
        args.cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as folder:
        work = Path(folder)
        reference = build_reference(work) if args.cli else None
        total = positives = 0
        for sample in samples:
            print(f"#{sample['id']}", end=" ", flush=True)
            source = sample_file(sample, args.cache, args.fetch_only)
            if args.fetch_only:
                print("SHA-256 OK")
            else:
                n = check_raw(args.cli.resolve(), reference, source, sample, work / "out.raw")
                positives += n > 0
                total += n
        if args.cli:
            rgb = sum(s["expected"].startswith("rgb") for s in samples)
            mono = sum(s["expected"] == "mono" for s in samples)
            xtrans = sum(s["expected"] == "xtrans" for s in samples)
            print(f"{positives - rgb - mono - xtrans} Bayer + {xtrans} X-Trans + {rgb} RGB + "
                  f"{mono} monochrome DNGs, "
                  f"{total:,} decoded values, "
                  f"{len(samples) - positives} expected rejections")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
