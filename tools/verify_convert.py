#!/usr/bin/env python3
"""Offline DNG round trips. Requires NumPy, tifffile and Adobe dng_validate.
Unless --libraw points at a prebuilt dump helper, build it with pkg-config and C++.

python tools/verify_convert.py --cli ./moondng --sdk ./dng_validate *.dng > run.jsonl
python tools/verify_convert.py --summary run.jsonl
python tools/verify_convert.py --summary run.jsonl --full  # require all 257 IDs
python tools/verify_convert.py --cli ./moondng --compare converted.dng original.dng

Each decoder is compared with itself. If Adobe cannot open a Blackmagic
source or LibRaw cannot open a JPEG XL source, check its output against
moondng's source codes and still report the missing reference as a gap.
Two corrupt CC0 inputs must be rejected, as in regress.py. Auto copies existing
portable compressed blocks. RAW / SDK compares only newly encoded SOF3 byte counts.
"""
import argparse
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
import json
import mmap
import os
from pathlib import Path
import shlex
import struct
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from time import perf_counter

import numpy as np
import tifffile
from regress import REJECT
from verify_raw import BLACKMAGIC_DCT, read_samples


def run(*args, warnings=None):
    p = subprocess.run(args, capture_output=True, timeout=300, text=True, errors="replace")
    if warnings is not None:
        for line in (p.stderr + "\n" + p.stdout).splitlines():
            if line.startswith("***") or "warning:" in line.lower():
                warnings.add(line.strip())
    if p.returncode:
        raise ValueError(f"exit {p.returncode}: {(p.stderr or p.stdout).strip()[-500:]}")
    return p.stdout


def images(pages, parent=()):
    """Keep each frame's SubIFDs attached to that frame, including other RAWs."""
    # Index the chain first. tifffile can then stop at an invalid next
    # pointer inside a tag value (#3974) before trying to parse it as a page.
    for index in range(len(pages)):
        page = pages[index]
        path = (*parent, index)
        yield path, page
        offsets = tuple(o for o in page.subifds or () if o)
        if offsets:
            children = [p for p in page.pages or () if p is not None]
            if tuple(p.offset for p in children) != offsets:
                raise ValueError(f"unresolved SubIFDs on page {path}")
            yield from images(children, path)


def sector_padding(file, page):
    """Find nonzero padding after a JPEG end marker at a supported sector boundary."""
    for offset, count in zip(page.dataoffsets, page.databytecounts, strict=True):
        end = offset + count
        if end % 512:
            continue
        sector = 4096 if offset % 4096 == count % 4096 == 0 else 512
        # At most sector - 1 pad bytes. Padding can itself end in another EOI.
        size = min(count, sector + 1)
        file.seek(end - size)
        tail = file.read(size)
        marker = tail.find(b"\xff\xd9")
        if marker >= 0 and any(tail[marker + 2:]):
            return size - marker - 2
    return 0


def copies_blocks(info):
    # DNG 1.0 SOF3 differences change meaning when written into a 1.4 file.
    if info["compression"] == 7 and info["sof3"] and info.get("version", "").startswith("1.0."):
        return False
    if info["compression"] in (7, 34892) and info.get("sector_padding"):
        return False
    return info["compression"] != 1


def describe(cli, path):
    meta = json.loads(run(cli, "info", path))
    with tifffile.TiffFile(path) as tif:
        offset = int(meta.get("ifd_offset64", meta["ifd_offset"]))
        page, = [p for _, p in images(tif.pages) if p.offset == offset]
        payload = sum(page.databytecounts)
        main_ifd0 = offset == tif.pages[0].offset
        padding = sector_padding(tif.filehandle, page) if meta["compression"] in (7, 34892) else 0
    return dict(bytes=path.stat().st_size, ifd_offset=offset, main_ifd0=main_ifd0,
                payload=payload, sof3=bool(meta.get("first_sof3")),
                version=meta["version"], sector_padding=padding,
                **{k: meta[k] for k in ("make", "model", "width", "height", "samples_per_pixel",
                                       "bits", "sample_format", "compression", "orientation",
                                       "linearization_entries")})


EXAMPLE = Path(__file__).resolve().parent.parent / "examples/edits.json"
CRS = "{http://ns.adobe.com/camera-raw-settings/1.0/}"
RDF = "{http://www.w3.org/1999/02/22-rdf-syntax-ns#}"
RECIPE = "{https://github.com/molang163/moondng/ns/1.0/}Edits"


def example_settings(args, source, output, folder):
    """Use the Adobe SDK as an independent reader for the included recipe."""
    expected = json.loads(EXAMPLE.read_text())
    result = json.loads(run(args.cli, "recipe", output))
    if not isinstance(result, dict) or result.get("sampling") != dict(width=2048, height=2048, touch=False):
        raise ValueError("missing or incorrect overview sampling")
    recipe = result.get("edits", result)
    if not recipe or any(recipe.get(k) != v for k, v in expected.items()):
        raise ValueError("changed or missing moondng settings")
    path = folder / "out.xmp"
    run(args.cli, "tag", output, "ifd0", "700", path)
    settings = json.loads(run(args.example_edits, path))
    required = dict(HasSettings="True", ProcessVersion="11.0", WhiteBalance="Custom",
                    Temperature="5100", Tint="-6", Exposure2012="0.75", Contrast2012="13",
                    Highlights2012="-33", Shadows2012="18", Whites2012="7", Blacks2012="-4",
                    Clarity2012="12", Dehaze="4", Vibrance="14", Saturation="-5",
                    ConvertToGrayscale="False", Sharpness="0", SharpenRadius="1",
                    SharpenEdgeMasking="0", LuminanceSmoothing="0", ColorNoiseReduction="0",
                    PostCropVignetteAmount="0", GrainAmount="0")
    required.update({kind + "Adjustment" + color: "0"
                     for kind in ("Hue", "Saturation", "Luminance")
                     for color in ("Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta")})
    for key, value in required.items():
        if settings.get(key) != value:
            raise ValueError(f"changed or missing Camera Raw property {key}")
    if "AutoTone" in settings:
        raise ValueError("unexpected Camera Raw AutoTone override")

    def unedited(packet, original=False):
        root = ET.fromstring(packet)
        # Ignore only global settings we write. Nested Looks, camera profiles,
        # snapshots, other namespaces and free-form text are part of the test.
        omit = {CRS + k for k in required} | {CRS + "AutoTone", RECIPE}
        for desc in root.iter(RDF + "RDF"):
            # An originally empty RDF container gets one new description.
            if original and not len(desc) and not (desc.text or "").strip():
                ET.SubElement(desc, RDF + "Description", {RDF + "about": ""})
            for obj in desc.findall(RDF + "Description"):
                for key in omit:
                    obj.attrib.pop(key, None)
                for child in list(obj):
                    if child.tag in omit:
                        obj.remove(child)
        return ET.tostring(root)

    with tifffile.TiffFile(source) as tif:
        if 700 in tif.pages[0].tags:
            old = tif.pages[0].tags[700].value
            if unedited(old, original=True) != unedited(path.read_bytes()):
                raise ValueError("unrelated XMP properties changed")
    return {"adobe_properties": len(required), "recipe_fields": len(expected)}


def directory(data, pos, fmt, base=0):
    """Read an IFD without decoding text or discarding unknown tag types."""
    count, = struct.unpack_from(fmt.tagnoformat, data, pos)
    if count > 65535:
        raise ValueError("invalid linked directory size")
    start = pos + fmt.tagnosize
    entries = {}
    end = start + count * fmt.tagsize + fmt.offsetsize
    for i in range(count):
        at = start + i * fmt.tagsize
        tag, dtype, n, inline = struct.unpack_from(fmt.tagheaderformat, data, at)
        length = n * struct.calcsize(fmt.byteorder + tifffile.TIFF.DATA_FORMATS[dtype])
        if length <= fmt.offsetsize:
            value = inline[:length]
        else:
            offset = base + struct.unpack(fmt.offsetformat, inline)[0]
            end = max(end, offset + length)
            value = data[offset:offset+length]
        if tag in entries or len(value) != length:
            raise ValueError(f"invalid linked tag {tag}")
        entries[tag] = (dtype, n, value)
    if end > len(data):
        raise ValueError("linked directory outside file")
    return entries, end


def numbers(tags, code):
    value = tags.valueof(code, ())
    return (value,) if isinstance(value, int) else value


def packed_preview(tags, length):
    """Recognize the two malformed YCbCr strip headers seen on Samsung DNGs."""
    if (tags.valueof(254) != 1 or tags.valueof(259) != 1 or tags.valueof(262) != 6
            or tags.valueof(277) != 3 or tags.valueof(284, 1) != 1
            or numbers(tags, 530) not in ((), (2, 2))
            or numbers(tags, 258) not in ((4, 2, 0), (12,)) or tags[258].dtype != 3
            or any(k not in tags or tags[k].dtype != 4 or tags[k].count != 1 for k in (273, 279))):
        return None
    w, h = tags.valueof(256, 0), tags.valueof(257, 0)
    pos, = numbers(tags, 273)
    size, = numbers(tags, 279)
    if (pos >= 8 and w > 0 and h > 0 and w % 2 == h % 2 == 0
            and tags.valueof(278) == h and (length - pos) * 2 == size == w * h * 3):
        return length - pos
    return None


def linked_metadata(page, data, fmt):
    """Compare the targets of offsets that legitimately move during conversion."""
    tags = page.tags
    result = {}
    exif = tags.valueof(34665, {})
    interop = exif.get("InteroperabilityTag", exif.get("InteroperabilityIFD"))
    if interop:
        result["Exif interoperability"] = directory(data, interop, fmt)[0]

    for i, base in enumerate(numbers(tags, 50933)):
        # Each CR profile is a separate classic TIFF with relative offsets.
        order = {b"II": tifffile.TIFF.CLASSIC_LE, b"MM": tifffile.TIFF.CLASSIC_BE}[data[base:base+2]]
        magic, pos = struct.unpack_from(order.byteorder + "HI", data, base+2)
        if magic != 0x4352 or pos < 8:
            raise ValueError("invalid additional camera profile")
        _, end = directory(data, base+pos, order, base)
        result[f"camera profile {i}"] = data[base:end]
    for i, (offset, n) in enumerate(zip(numbers(tags, 52541), numbers(tags, 52542), strict=True)):
        if offset + n > len(data):
            raise ValueError("big table outside file")
        result[f"big table {i}"] = data[offset:offset+n]
    return result


def rendered_preview(page):
    return (page.tags.valueof(254) == 1
            and page.tags.valueof(262) not in (32803, 34892))


def small_thumbnail(root):
    return (rendered_preview(root) and min(root.imagewidth, root.imagelength) > 0
            and max(root.imagewidth, root.imagelength) <= 256)


def metadata(source, output, before, after, edits=False, *, copy_blocks=False):
    # Compare the bytes of non-storage TIFF fields, even for types that
    # tifffile would otherwise render as strings or Python numbers.
    pointers = {273, 324, 330, 513, 34665, 34853, 40965, 50933, 52541}
    storage = {258, 259, 266, 277, 278, 279, 284, 317, 322, 323, 325, 339,
               347, 50974, 50975, 52547, 52553, 52554, 52555}

    def fields(page, skip):
        return {t.code: t for t in page.tags.values()
                if t.code not in skip and t.dtype not in (13, 18)}

    def values(file, tag):
        start = tag.valueoffset
        return memoryview(file)[start:start + tag.valuebytecount]

    def payloads(page, file, packed=None):
        # A following IFD may only contain Exif fields (#4354). tifffile
        # synthesizes a byte count of zero even when there is no image.
        tags = page.tags
        found = False
        for offsets, counts in ((273, 279), (324, 325), (513, 514)):
            if offsets not in tags and counts not in tags:
                continue
            positions, sizes = numbers(tags, offsets), numbers(tags, counts)
            if offsets == 273 and packed is not None:
                sizes = (packed,)
            if not positions or len(positions) != len(sizes):
                raise ValueError(f"incomplete auxiliary storage tags {offsets}/{counts}")
            found = True
            for pos, n in zip(positions, sizes, strict=True):
                if pos <= 0 or n <= 0 or pos + n > len(file):
                    raise ValueError("invalid auxiliary image extent")
                yield memoryview(file)[pos:pos+n]
        if not found and any(code in tags for code in (256, 257, 278, 322, 323)):
            raise ValueError("missing auxiliary image storage tags")

    def comparable(pages, rewritten=None):
        # An applied recipe replaces the first frame's rendered SubIFDs.
        # Compare all other children in order, including reduced RAWs, masks,
        # and the full image graph of every later frame.
        removed = 0
        for path, page in images(pages):
            if edits and path[0] == 0:
                if len(path) <= 2 and rendered_preview(page):
                    if rewritten is not None:
                        tags = page.tags
                        if (tags.valueof(259) != 7 or tags.valueof(262) != 6 or
                                tags.valueof(50966) != "moondng" or tags.valueof(50968) != "Recipe" or
                                50969 not in tags or tags[50969].count != 16):
                            raise ValueError(f"missing recipe preview on page {path}")
                        data, = payloads(page, rewritten)
                        if data[:2] != b"\xff\xd8" or data[-2:] != b"\xff\xd9":
                            del data
                            raise ValueError(f"invalid JPEG preview on page {path}")
                        details["preview_bytes"] = details.get("preview_bytes", 0) + len(data)
                        del data
                    if len(path) == 2:
                        removed += 1
                        continue
                if len(path) > 1:
                    path = (0, path[1] - removed, *path[2:])
            yield path, page
        if edits and rewritten is not None:
            first = a.pages[0]
            want = int(not rendered_preview(first) or small_thumbnail(first))
            if removed != want:
                raise ValueError(f"expected {want} recipe preview SubIFDs, found {removed}")

    count = aux_bytes = 0
    details = {}
    with (tifffile.TiffFile(source) as a, tifffile.TiffFile(output) as b,
          source.open("rb") as f, output.open("rb") as g,
          mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as x,
          mmap.mmap(g.fileno(), 0, access=mmap.ACCESS_READ) as y):
        if a.byteorder != b.byteorder:
            raise ValueError("file byte order changed")
        for (i, p), (j, q) in zip(comparable(a.pages), comparable(b.pages, y), strict=True):
            if i != j:
                raise ValueError(f"image directory moved from {i} to {j}")
            skip = set(pointers)
            left, right = linked_metadata(p, x, a.tiff), linked_metadata(q, y, b.tiff)
            for key in left.keys() | right.keys():
                if left.get(key) != right.get(key):
                    raise ValueError(f"page {i} changed {key}")
            count += len(left)

            def allow_default(code, dtype, value):
                if code not in p.tags and code in q.tags:
                    t = q.tags[code]
                    if t.dtype != dtype or t.count != 1 or t.value != value:
                        raise ValueError(f"invalid default for tag {code}")
                    skip.add(code)

            if i == (0,):
                if edits:
                    skip.add(700)
                allow_default(274, 3, before["orientation"])
                skip.update((50706, 50707, 50972, 51111))
            for code in (34665, 34853):
                if (code in p.tags) != (code in q.tags):
                    raise ValueError(f"page {i} lost or added IFD {code}")
                if code in p.tags:
                    def entries(t):
                        return {k: v for k, v in t.value.items()
                                if k not in ("InteroperabilityTag", "InteroperabilityIFD")}
                    try:
                        np.testing.assert_equal(entries(p.tags[code]), entries(q.tags[code]))
                    except AssertionError as e:
                        raise ValueError(f"page {i} changed IFD {code}") from e
            if p.offset == before["ifd_offset"]:
                allow_default(254, 4, 0)
                if q.offset != after["ifd_offset"]:
                    raise ValueError("different main image selected")
                if copy_blocks:
                    # The writer can change offsets and the TIFF count type,
                    # but must retain JPEG tables, geometry and every stream.
                    skip.update((279, 325))
                    total = 0
                    for index, (u, v) in enumerate(zip(payloads(p, x), payloads(q, y), strict=True)):
                        same, n = u == v, len(u)
                        del u, v
                        if not same:
                            raise ValueError(f"changed stored RAW block {index}")
                        total += n
                    details["preserved_raw_bytes"] = total
                else:
                    skip.update(storage)
                if before["bits"] != after["bits"] and 50717 not in p.tags:
                    skip.add(50717)
            elif edits and i == (0,) and rendered_preview(p):
                if not rendered_preview(q):
                    raise ValueError("lost IFD0 preview")
                skip.update(storage)
                skip.update((254, 256, 257, 262, 301, 318, 319, 320, 338, 514, 529, 530, 531,
                             532, 34675, 50966, 50967, 50968, 50969, 50970, 50971, 51112))
            else:
                packed = packed_preview(p.tags, len(x))
                if packed is not None:
                    if (numbers(q.tags, 279) != (packed,) or q.tags[279].dtype != 4
                            or q.tags[279].count != 1):
                        raise ValueError(f"wrong packed preview length on page {i}")
                    skip.add(279)
                    details["packed_preview_bytes"] = packed
                for u, v in zip(payloads(p, x, packed), payloads(q, y), strict=True):
                    same, n = u == v, len(u)
                    if (i == (0,) and p.tags.valueof(254) == 1 and p.tags.valueof(259) == 7
                            and p.tags.valueof(256) == p.tags.valueof(257) == 0
                            and u[:2] == b"\xff\xd8" and u[-2:] == b"\xff\xd9"):
                        details["zero_size_jpeg_ifd0"] = n
                    del u, v
                    if not same:
                        raise ValueError(f"changed auxiliary payload on page {i}")
                    aux_bytes += n
            old, new = fields(p, skip), fields(q, skip)
            if old.keys() != new.keys():
                raise ValueError(f"page {i} changed tag set {old.keys() ^ new.keys()}")
            for code, t in old.items():
                r = new[code]
                if t.dtype != r.dtype or t.count != r.count or values(x, t) != values(y, r):
                    raise ValueError(f"page {i} changed tag {code}")
                count += 1
    return {"fields": count, "auxiliary_bytes": aux_bytes, **details}


def shape(info):
    return info["height"], info["width"], info["samples_per_pixel"]


def raster(args, tool, source, info, dest, warnings):
    if tool == "adobe":
        tiff = dest.with_suffix(".tif")
        run(args.sdk, "-ignoreEnhanced", "-1", tiff, source, warnings=warnings)
        pixels = tifffile.memmap(tiff, mode="r")
        if pixels.shape[:2] != shape(info)[:2] or pixels.size != np.prod(shape(info)):
            raise ValueError(f"stage 1 dimensions {pixels.shape} vs {shape(info)}")
        if info["sample_format"] == 3:
            if pixels.dtype != np.float32:
                raise ValueError(f"stage 1 loses float precision: {pixels.dtype}")
        elif pixels.dtype.kind != "u" or pixels.itemsize * 8 < info["bits"]:
            raise ValueError(f"stage 1 cannot represent {info['bits']} bits: {pixels.dtype}")
        return pixels.reshape(shape(info))
    if tool == "libraw":
        mode = ["--stored"] if info["linearization_entries"] else []
        header = run(args.libraw, source, dest, *mode, warnings=warnings)
        w, h, channels, size = map(int, header.split()[-4:])
        if size != (4 if info["sample_format"] == 3 else 2):
            raise ValueError("unexpected LibRaw sample type")
        a = np.memmap(dest, mode="r", dtype={2: "=u2", 4: "=f4"}[size]).reshape(h, w, channels)
        # color4_image can contain a fourth padding word for LinearRaw RGB.
        if channels == 4 and info["samples_per_pixel"] == 3:
            a = a[:, :, :3]
        if a.shape != shape(info):
            raise ValueError(f"LibRaw dimensions {a.shape} vs {shape(info)}")
        return a
    if tool == "develop":
        ppm = dest.with_suffix(".ppm")
        run(args.cli, "develop", source, ppm, warnings=warnings)
        return np.memmap(ppm, mode="r", dtype="u1")
    run(args.cli, "raw", source, dest, warnings=warnings)
    dtype = "<f4" if info["sample_format"] == 3 else "<u4" if info["bits"] > 16 else "<u2"
    return np.memmap(dest, mode="r", dtype=dtype).reshape(shape(info))


def compare(a, b):
    if a.shape != b.shape or a.dtype.kind != b.dtype.kind:
        raise ValueError(f"{a.shape} {a.dtype} vs {b.shape} {b.dtype}")
    # Include NaN payloads and signed zero in the FP32 check.
    if a.dtype.kind == "f":
        a, b = a.view("u4"), b.view("u4")
    step = 128 if a.ndim > 1 else 1024 * 1024
    return {"count": int(a.size), "different": sum(
        int(np.count_nonzero(a[i:i+step] != b[i:i+step]))
        for i in range(0, len(a), step))}


def jpeg_expected(info):
    return (info["sample_format"] == 1 and info["bits"] <= 16
            and info["samples_per_pixel"] <= 4)


def blackmagic(row):
    info = row["source"]
    return (row["id"] in BLACKMAGIC_DCT and info["compression"] == 7
            and not info["sof3"] and info["bits"] == 12)


def lossy_reference(source, row, a, b, codes):
    """Keep the direct LibRaw comparison. Explain known lossy source differences separately."""
    result = {"output_vs_raw": compare(b, codes)}
    if result["output_vs_raw"]["different"]:
        raise ValueError("LibRaw output differs from original moondng codes")
    if blackmagic(row):
        # See verify_raw.check_cfa_dct. LibRaw uses a floating IDCT.
        peak = np.abs(np.subtract(a.clip(max=4095), codes, dtype=np.int32)).max()
        if peak > 1:
            raise ValueError("Blackmagic LibRaw IDCT difference exceeds one code")
        return dict(result, reason="LibRaw 12-bit IDCT", clipped_max=int(peak))

    # For lossy LinearRaw, LibRaw unpack already applied three MapPolynomial
    # opcodes. As in verify_raw.check_dct require a one-to-one mapping.
    from render_reference import opcodes, polynomial
    with tifffile.TiffFile(source) as tif:
        page, = [p for p in tif.pages[0].pages if p.offset == row["source"]["ifd_offset"]]
        curves = list(opcodes(page.tags, 51009))
    if len(curves) != 3 or codes.shape[2] != 3 or codes.max() > 255:
        raise ValueError("expected three RGB8 curves")
    different = 0
    for c, (op, flags, payload) in enumerate(curves):
        if op != 8 or flags & 1:
            raise ValueError("expected required MapPolynomial")
        area, coeffs = polynomial(payload)
        if area != (0, 0, *codes.shape[:2], c, 1, 1, 1):
            raise ValueError("expected a full-frame curve")
        mapped = np.polynomial.polynomial.polyval(np.arange(256) / 255, coeffs)
        lut = (mapped.clip(0, 1) * 65535).astype("u2")
        if not np.all(lut[1:] > lut[:-1]):
            raise ValueError("ambiguous LibRaw curve")
        different += int(np.count_nonzero(a[..., c] != lut[codes[..., c]]))
    if different:
        raise ValueError(f"{different} source values disagree after MapPolynomial")
    return dict(result, reason="LibRaw MapPolynomial", mapped_different=different)


def verify(args, source, folder, row):
    errors = row["errors"]

    def attempt(key, fn, *a, **kwargs):
        try:
            return fn(*a, **kwargs)
        except (OSError, ValueError, KeyError, BufferError, struct.error, ET.ParseError, subprocess.TimeoutExpired) as exc:
            errors[key] = str(exc)

    row["source"] = attempt("source_info", describe, args.cli, source)
    out = args.compare or folder / "out.dng"
    if not args.compare:
        start = perf_counter()
        edits = ["--recipe", EXAMPLE] if args.example_edits else []
        attempt("convert", run, args.cli, "convert", source, out, *edits)
        row["convert_s"] = round(perf_counter() - start, 4)
        if "convert" in errors:
            if out.exists():
                errors["partial_output"] = "failed convert left a file"
            attempt("source_raw", run, args.cli, "raw", source, folder / "source.raw")
            # Only these two CC0 files are unreadable by the current CLI.
            # Paired-row Blackmagic files must convert even when Adobe rejects them.
            if (source.stem in REJECT and not (folder / "source.raw").exists()
                    and errors.keys() == {"source_info", "source_raw", "convert"}
                    and all(v.startswith("exit 1:") and REJECT[source.stem] in v
                            for v in errors.values())):
                row["rejected"] = errors["convert"]
                errors.clear()
            return
    if source.stem in REJECT:
        errors["reject"] = "corrupt input must be rejected"
        return
    row["output"] = attempt("output_info", describe, args.cli, out)
    if not row["source"] or not row["output"]:
        return

    before, after = row["source"], row["output"]
    copy_blocks = copies_blocks(before)
    row["copy_blocks"] = copy_blocks
    if args.example_edits:
        row["edits"] = attempt("edits", example_settings, args, source, out, folder)
    row["metadata"] = attempt("metadata", metadata, source, out, before, after,
                              bool(args.example_edits), copy_blocks=copy_blocks)
    warnings = {"source": set(), "output": set()}
    sides = [("source", source, before), ("output", out, after)]
    for side, path, info in sides:
        key = side + "_check"
        check = attempt(key, subprocess.run, [args.cli, "check", path],
                        capture_output=True, text=True, timeout=300, errors="replace")
        if check is None:
            continue
        if check.returncode:
            errors[key] = f"exit {check.returncode}: {check.stderr.strip()[-500:]}"
        if check.stdout:
            report = json.loads(check.stdout)
            info["digest"] = report["image_digest"]
            info["issues"] = report["issues"]
            if check.returncode == 1 and (info["issues"] or info["digest"]["status"] == "mismatch"):
                if side == "source":
                    if info["digest"]["status"] == "mismatch":
                        row["gaps"][key] = "source digest mismatch"
                    del errors[key]
                elif (info["digest"]["status"] == "match"
                      and all(issue in before.get("issues", []) for issue in info["issues"])):
                    # A retained source issue (e.g. a broken preview) isn't a new issue.
                    del errors[key]
        elif not check.returncode:
            errors[key] = "empty report"
    verified = attempt("verify", run, args.cli, "verify", out)
    if verified is not None and not any(
            v["tag"] == 51111 and v["matches"] for v in json.loads(verified)):
        errors["verify"] = "missing NewRawImageDigest"

    lossy = blackmagic(row) or (before["compression"] == 34892 and after["compression"] != 34892)
    codes = None
    for tool in ("raw", "develop", "libraw", "adobe"):
        if tool == "libraw" and before["sample_format"] == 1 and before["bits"] > 16:
            row["gaps"]["libraw"] = "LibRaw does not export uint32 samples"
            continue
        with tempfile.TemporaryDirectory(dir=folder) as work:
            a, b = [attempt(side + "_" + tool, raster, args, tool, path, info,
                            Path(work) / (side + ".raw"), warnings[side])
                    for side, path, info in sides]
            if a is None and b is not None and codes is not None and tool in ("adobe", "libraw"):
                # Keep this separate from a same-decoder before/after comparison.
                key = tool + "_vs_raw"
                row[key] = attempt(key, compare, b, codes)
            elif a is not None and b is not None:
                if tool == "raw" and (lossy or before["compression"] == 52546):
                    codes = a
                row[tool] = attempt(tool, compare, a, b)
                if row[tool] and row[tool]["different"]:
                    if tool == "libraw" and lossy and codes is not None:
                        row["lossy"] = attempt(tool, lossy_reference, source, row, a, b, codes)
                    else:
                        errors[tool] = "different bytes" if tool == "develop" else "different samples"
            del a, b
    # dng_validate can report a bad digest and still exit successfully.
    for side, messages in warnings.items():
        if any(m.startswith("*** Error:") for m in messages):
            errors.setdefault(side + "_adobe", "SDK reported errors")
    row["warnings"] = sorted(warnings["source"])
    row["added"] = sorted(warnings["output"] - warnings["source"])
    row["removed"] = sorted(warnings["source"] - warnings["output"])
    if row["added"]:
        errors["warnings"] = "new warnings"

    sdk = folder / "reference.dng"
    if attempt("sdk_write", run, args.sdk, "-ignoreEnhanced", "-dng", sdk, source) is not None:
        ref = row["sdk"] = attempt("sdk_info", describe, args.cli, sdk)
        if not copy_blocks and ref and ref["sof3"] and after["sof3"]:
            if shape(after) != shape(ref):
                errors["sdk_shape"] = "different SDK main image dimensions"
            elif row.get("raw") and not row["raw"]["different"]:
                row["jpeg_ratio"] = round(after["payload"] / ref["payload"], 6)


def known_gap(row, key, message):
    info = row["source"]
    if key in ("source_adobe", "sdk_write") and blackmagic(row):
        return message.startswith("exit 106: *** Error: File format is invalid ***")
    if key == "sdk_write" and row["id"] == "4264":
        return (message.startswith("exit 100:")
                and "*** Error: Unknown error (Compressed tile count mismatch) ***" in message
                and row.get("adobe") and not row["adobe"]["different"])
    if key == "source_libraw":
        return (info["compression"] == 52546
                and message.startswith("exit 1: LibRaw: Unsupported file format or not RAW file"))
    if key == "libraw":
        return info["sample_format"] == 1 and info["bits"] > 16 and message.startswith("LibRaw does not export")
    return key == "source_check" and message == "source digest mismatch"


def photo(args, source, base):
    row = {"id": source.stem, "errors": {}, "gaps": {}}
    with tempfile.TemporaryDirectory(dir=base) as work:
        try:
            verify(args, source, Path(work), row)
        except (OSError, ValueError, KeyError) as exc:
            row["errors"]["report"] = str(exc)
    return row


def full_set(ids):
    manifests = ("samples.tsv", "extra_samples.tsv", "compat_samples.tsv", "regression_samples.tsv")
    expected = {s["id"] for name in manifests for s in read_samples(name)}
    return len(ids) == len(expected) == 257 and set(ids) == expected


def check_coverage(row, full):
    """A partial report or a missing comparison must not count as a verified row."""
    errors = row["errors"]
    # A malformed preview can produce an SDK diagnostic on the original
    # even when stage 1 was read successfully. Keep the source diagnostic
    # visible. Require a valid new digest, unchanged metadata and no new
    # messages before accepting an inherited preview diagnostic.
    if (row.get("adobe") and not row["adobe"]["different"] and row.get("metadata")
            and row.get("added") == [] and row.get("output", {}).get("digest", {}).get("status") == "match"):
        old = [m for m in row["warnings"] if m.startswith("*** Error:")]
        kept = [m for m in old if m not in row["removed"]]
        if old and errors.get("source_adobe") == "SDK reported errors":
            del errors["source_adobe"]
        preview_bits = "*** Error: Rendered previews and integer masks require 8 or 16 bits per sample (SubIFD 1) ***"
        bad_bits = (row["source"].get("main_ifd0") and row["output"].get("main_ifd0")
                    and (kept == ["*** Error: Missing or invalid BitsPerSample (SubIFD 1) ***"]
                         or (row["metadata"].get("packed_preview_bytes") and kept == [preview_bits])))
        bad_width = (row["metadata"].get("zero_size_jpeg_ifd0")
                     and kept == ["*** Error: Missing or invalid ImageWidth (IFD 0) ***"])
        if (kept and errors.get("output_adobe") == "SDK reported errors"
                and (bad_bits or bad_width)):
            row["inherited_adobe"] = kept
            del errors["output_adobe"]
    if row.get("source"):
        for key, message in list(errors.items()):
            if known_gap(row, key, message):
                row["gaps"][key] = errors.pop(key)
        for key, message in list(row["gaps"].items()):
            if not known_gap(row, key, message):
                errors[key] = row["gaps"].pop(key)
    if errors:
        return
    if "rejected" in row or row["id"] in REJECT:
        if row["id"] not in REJECT or REJECT[row["id"]] not in row.get("rejected", ""):
            errors["reject"] = "unexpected rejection status"
        return
    source, out, sdk = row["source"], row.get("output"), row.get("sdk")
    if not source or not out or not row.get("metadata"):
        errors["report"] = "missing description or metadata comparison"
        return
    if not any(v["tag"] == 51111 and v["matches"] for v in out.get("digest", {}).get("checks", [])):
        errors["verify"] = "missing matching NewRawImageDigest"
    if row.get("added") != []:
        errors["warnings"] = "new or unchecked warnings"
    # Older reports predate Auto copying all compressed formats.
    copied = row.get("copy_blocks", False)
    if "copy_blocks" in row and copied != copies_blocks(source):
        errors["compression"] = "incorrect Auto copy decision"
    if copied:
        if (source["compression"] != out["compression"] or
                row["metadata"].get("preserved_raw_bytes") != source["payload"] or
                source["payload"] != out["payload"]):
            errors["compression"] = "missing or incomplete RAW block comparison"
    elif (full or "convert_s" in row) and jpeg_expected(source) and not out["sof3"] and not (
            source["compression"] == out["compression"] == 34892 and
            row["metadata"].get("preserved_jpeg_bytes") == source["payload"] == out["payload"]):
        errors["compression"] = "auto did not write lossless JPEG"
    if not sdk and "sdk_write" not in row["gaps"]:
        errors["sdk"] = "missing reference"
    if not copied and sdk and sdk["sof3"] and out["sof3"]:
        if "jpeg_ratio" not in row:
            errors["jpeg_ratio"] = "missing JPEG comparison"
        elif not 98 * sdk["payload"] <= 100 * out["payload"] <= 102 * sdk["payload"]:
            errors["jpeg_ratio"] = "lossless JPEG size differs from SDK by more than 2%"
    for key in ("raw", "develop", "libraw", "adobe"):
        result = row.get(key)
        if "source_" + key in row["gaps"]:
            # These source formats are unsupported by one reader. Its output
            # must still match every code in the source decoded by moondng.
            if result or not row.get("raw") or row.get(key + "_vs_raw") != row["raw"]:
                errors[key + "_vs_raw"] = "missing or different output samples"
        elif not result:
            if key not in row["gaps"]:
                errors[key] = "missing comparison"
        elif key != "develop" and result["count"] != np.prod(shape(source)):
            errors[key] = "incomplete sample count"
        elif result["different"]:
            reference = (row.get("lossy") or {}).get("output_vs_raw")
            if key != "libraw" or not reference or reference != row.get("raw"):
                errors[key] = "different samples or bytes"


def summary(path, full=False):
    groups = defaultdict(list)
    with path.open() as f:
        for line in f:
            row = json.loads(line)
            check_coverage(row, full)
            info = row["source"] or {}
            groups[(info.get("model") or info.get("make") or "?").strip()].append(row)
    if not groups:
        raise ValueError("empty report")
    all_rows = [row for group in groups.values() for row in group]
    if full and not full_set([r["id"] for r in all_rows]):
        print("expected all 257 distinct regression IDs", file=sys.stderr)
        return 1
    print("| Camera | All 3 exact | RAW differs | Gaps | Rejected | Failed | Original B | Converted B |"
          " Mean convert s | JPEG pairs | RAW / SDK |")
    print("|---|" + "---:|" * 10)
    for camera, rows in [*sorted(groups.items()), ("Total", all_rows)]:
        pairs = [r for r in rows if r.get("output") and r.get("source")]
        jpeg = [r for r in pairs if "jpeg_ratio" in r]
        times = [r["convert_s"] for r in pairs if "convert_s" in r]
        size = sum(r["source"]["bytes"] for r in pairs)
        out = sum(r["output"]["bytes"] for r in pairs)
        avg = f"{sum(times)/len(times):.3f}" if times else "—"
        ratio = (sum(r["output"]["payload"] for r in jpeg) /
                 sum(r["sdk"]["payload"] for r in jpeg)) if jpeg else None
        failed = sum(bool(r["errors"]) for r in rows)
        rejected = sum("rejected" in r for r in rows)
        gaps = sum(bool(r["gaps"]) for r in rows)
        tools = ("raw", "libraw", "adobe")
        exact = sum(all(r.get(k) and not r[k]["different"] and r[k]["count"] == int(np.prod(shape(r["source"])))
                        for k in tools) for r in rows)
        different = sum(any(r.get(k) and r[k]["different"] for k in tools) for r in rows)
        print(f"| {camera} | {exact} | {different} | {gaps} | {rejected} | {failed} |"
              f" {size} | {out} | {avg} | {len(jpeg)} |",
              f"{ratio:.2%} |" if ratio else "— |")
    print("\nRAW equality, differences, gaps and failures are independent counts.")
    for row in all_rows:
        if row.get("inherited_adobe"):
            print(f"- {row['id']} retained SDK diagnostic:", *row["inherited_adobe"])
        if row["gaps"] or row.get("lossy") or row["errors"]:
            print(f"- {row['id']}:", (row.get("lossy") or {}).get("reason", ""),
                  "gaps", sorted(row["gaps"]), "failed", sorted(row["errors"]))
    return int(any(row["errors"] for row in all_rows) or (full and ratio is None)
               or (ratio is not None and not 0.98 <= ratio <= 1.02))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--cli", default="_build/native/release/build/cmd/moondng/moondng.exe")
    p.add_argument("--sdk", default=os.getenv("DNG_VALIDATE", "dng_validate"))
    p.add_argument("--libraw", help="prebuilt libraw_dump")
    p.add_argument("--example-edits", metavar="READ_CRS", type=Path,
                   help="also save examples/edits.json and verify using the compiled Adobe XMP reader")
    p.add_argument("--jobs", type=int, default=1)
    p.add_argument("--full", action="store_true", help="require all 257 unique regression IDs")
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--compare", type=Path, help="check an existing output instead of calling convert")
    mode.add_argument("--summary", type=Path, help="print a camera table from JSONL")
    p.add_argument("sources", nargs="*", type=Path)
    args = p.parse_args()
    if args.example_edits and (args.summary or args.full):
        p.error("--example-edits checks individual images, not a plain conversion report")
    if args.summary:
        return summary(args.summary, args.full)
    if args.jobs < 1 or not args.sources or args.compare and len(args.sources) != 1:
        p.error("supply inputs, a positive job count, and only one input with --compare")
    if args.full and not full_set([s.stem for s in args.sources]):
        p.error("expected all 257 distinct regression IDs")
    with tempfile.TemporaryDirectory() as temp:
        base = Path(temp)
        if not args.libraw:
            args.libraw = base / "libraw_dump"
            flags = subprocess.check_output(["pkg-config", "--cflags", "--libs", "libraw"], text=True)
            cxx = os.environ.get("CXX", "c++")
            flags = shlex.split(flags)
            if "clang++" in cxx and "-fopenmp" in flags:
                flags.remove("-fopenmp")  # no OpenMP calls in the helper
            subprocess.run([cxx, "-std=c++11", "-O2", Path(__file__).with_name("libraw_dump.cpp"),
                            "-o", args.libraw, *flags], check=True)
        failed = False
        output_bytes = sdk_bytes = 0
        with ThreadPoolExecutor(args.jobs) as pool:
            for row in pool.map(lambda f: photo(args, f, base), args.sources):
                check_coverage(row, args.full)
                print(json.dumps(row, ensure_ascii=False), flush=True)
                failed |= bool(row["errors"])
                if "jpeg_ratio" in row:
                    output_bytes += row["output"]["payload"]
                    sdk_bytes += row["sdk"]["payload"]
        return int(failed or (args.full and (not sdk_bytes or not 0.98 <= output_bytes / sdk_bytes <= 1.02)))


if __name__ == "__main__":
    raise SystemExit(main())
