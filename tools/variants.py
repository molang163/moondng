"""Controlled experiments for the specific, checksum-pinned little-endian TIFFs.
Write scratch files only. None of these overrides are product behavior.
"""
from pathlib import Path
import struct
import sys


def tags(data, at=8):
    assert data[:8] == b"II*\0\x08\0\0\0"
    count, = struct.unpack_from("<H", data, at)
    return {struct.unpack_from("<H", data, p)[0]: bytes(data[p:p+12])
            for p in range(at+2, at+2+12*count, 12)}


def num(entry):
    return struct.unpack_from("<I", entry, 8)[0]


def field(tag, value, typ=4, count=1):
    return struct.pack("<HHII", tag, typ, count, value)


def append(data, payload):
    if len(data) % 2:
        data.append(0)
    index = len(data)
    data.extend(payload)
    return index


def patch(data, fields, at=8, move=False):
    count, = struct.unpack_from("<H", data, at)
    end = at + 2 + 12*count
    record = struct.pack("<H", len(fields)) + b"".join(fields[k] for k in sorted(fields)) + data[end:end+4]
    if len(fields) > count or move:
        assert at == 8
        struct.pack_into("<I", data, 4, append(data, record))
    else:
        data[at:at+len(record)] = record


def sigma(folder):
    original = (folder / "7280_source.dng").read_bytes()
    auto = (folder / "7280_auto.dng").read_bytes()
    orig, enc = tags(original), tags(auto)
    assert num(orig[273]) == 79872 and num(orig[279]) == 2110248
    assert num(orig[34665]) == 17200 and num(enc[34665]) == 746
    for side, base in (("src", original), ("copy", auto)):
        for name, tag in (("no_maker", 37500), ("no_private", 50740),
                          ("no_exif", 34665), ("no_opcode3", 51022)):
            data = bytearray(base)
            at = num(tags(data)[34665]) if tag == 37500 else 8
            fields = tags(data, at)
            del fields[tag]
            patch(data, fields, at)
            yield side + "_" + name, data
        data = bytearray(base)
        patch(data, tags(data), move=True)
        yield side + "_dir_end", data
        data = bytearray(base)
        fields = tags(data)
        for code in (258, 259, 262):
            fields[code] = fields[code][:10] + (b"\0\0" if side == "src" else orig[code][10:])
        patch(data, fields)
        yield side + "_padding", data
        if side == "src":
            for code in (258, 259, 262):
                data = bytearray(base)
                patch(data, {**orig, code: orig[code][:10] + b"\0\0"})
                yield side + "_padding_" + str(code), data

    data = bytearray(auto)
    fields = enc.copy()
    del fields[51111]
    patch(data, fields)
    yield "copy_no_digest", data

    data = bytearray(original)
    p = num(enc[51111])
    digest = field(51111, append(data, auto[p:p+16]), 1, 16)
    patch(data, {**orig, 51111: digest})
    yield "src_add_digest", data

    data = bytearray(auto)
    assert not any(data[17200:18208])
    data[17200:18208] = original[17200:18208]
    patch(data, {**enc, 34665: orig[34665]})
    yield "copy_exif_original", data

    # Move the very same directory to the old location, retaining new value offsets.
    data = bytearray(auto)
    data[17200:17770] = auto[746:1316]
    patch(data, {**enc, 34665: orig[34665]})
    yield "copy_exif_position", data

    data = bytearray(auto)
    assert num(orig[50740]) == num(enc[51022]) == 72546
    opcode = field(51022, append(data, auto[72546:85110]), 7, 12564)
    patch(data, {**enc, 51022: opcode})
    yield "copy_opcode_moved", bytes(data)
    data[72546:79280] = original[72546:79280]
    patch(data, {**enc, 51022: opcode, 50740: orig[50740]})
    yield "copy_private_original", data

    data = bytearray(original)
    patch(data, {**orig, 279: field(279, 1936*1090)})
    yield "src_exact_length", data

    # Cross the original sensor bytes with the exported directory, then vice versa.
    pixels = original[79872:79872+2110248]
    for layout in ("strip", "strip_no_digest", "tile"):
        data = bytearray(auto)
        fields = enc.copy()
        for tag in range(322, 326):
            del fields[tag]
        fields[259] = field(259, 1, 3)
        if layout == "tile":
            fields.update({322: field(322, 1936), 323: field(323, 1090),
                           324: field(324, append(data, pixels[:-8])), 325: field(325, len(pixels)-8)})
        else:
            fields.update({273: field(273, append(data, pixels)), 278: orig[278], 279: orig[279]})
            if layout == "strip_no_digest":
                del fields[51111]
        patch(data, fields)
        yield "copy_original_" + layout, data

    data = bytearray(original)
    fields = orig.copy()
    for tag in (273, 278, 279):
        del fields[tag]
    fields.update({k: enc[k] for k in (259, 322, 323)})
    starts = struct.unpack_from("<18I", auto, num(enc[324]))
    lengths = struct.unpack_from("<18I", auto, num(enc[325]))
    moved = [append(data, auto[p:p+n]) for p, n in zip(starts, lengths)]
    for tag, offsets in ((324, moved), (325, lengths)):
        fields[tag] = field(tag, append(data, struct.pack("<18I", *offsets)), 4, 18)
    patch(data, fields)
    yield "src_copy_tiles", data


def pixel(folder):
    data = bytearray((folder / "5961_lossy.dng").read_bytes())
    at = num(tags(data)[330])
    fields = tags(data, at)
    opcodes = fields.pop(51009)
    p = num(opcodes)
    assert struct.unpack_from(">II", data, p) == (5, 8)
    assert struct.unpack_from(">I", data, p+16) == (68,)
    patch(data, fields, at)
    yield "no_opcode2", bytes(data)
    # Reopen from the unmodified version to keep the full directory allocation.
    data = bytearray((folder / "5961_lossy.dng").read_bytes())
    struct.pack_into(">I", data, p, 1)
    fields[51009] = field(51009, p, 7, 88)
    patch(data, fields, at)
    yield "curve_only", data

    # Diagnostic only: these files do NOT reconstruct the correct CFA. Removing
    # interleave flags tests whether the reader starts returning nonblack pixels.
    for flags in ((50975,), (52547,), (50975, 52547)):
        data = bytearray((folder / "5961_lossy.dng").read_bytes())
        fields = tags(data, at)
        for flag in flags:
            del fields[flag]
        patch(data, fields, at)
        yield "diagnostic_omit_" + "_".join(map(str, flags)), data


def floating(folder):
    d = (folder / "bracket_plain.dng").read_bytes()
    fields = tags(d)
    assert fields[258] == field(258, 32, 3) and fields[339] == field(339, 3, 3)
    offsets = struct.unpack_from("<13I", d, num(fields[273]))
    counts = struct.unpack_from("<13I", d, num(fields[279]))
    assert all(i+n == j for i, n, j in zip(offsets, counts, (*offsets[1:], len(d))))
    assert sum(counts) == 4208*3120*4 and sys.byteorder == "little"
    values = memoryview(d)[offsets[0]:].cast("f")
    del fields[51111]
    for name, bps, scale, black in (("float32", 32, 1, 0), ("float16", 16, 1, 0),
                                    ("float32_scale", 32, 8192, 0), ("float32_offset", 32, 8192, 1024)):
        data = bytearray(d[:offsets[0]])
        fields[258] = field(258, bps, 3)
        fields[273] = field(273, len(data))
        fields[278] = field(278, 3120)
        fields[279] = field(279, len(values)*(bps//8))
        fields[50717] = field(50717, scale+black)
        if black:
            struct.pack_into("<II", data, num(fields[50714]), black, 1)
        patch(data, fields)
        if bps == 32 and scale == 1:
            data.extend(d[offsets[0]:])
        else:
            for start in range(0, len(values), 8192):
                part = values[start:start+8192]
                if scale != 1:
                    part = [v*scale+black for v in part]
                data.extend(struct.pack("<%d%s" % (len(part), "e" if bps == 16 else "f"), *part))
        yield name, data


def generate(folder, scratch, prefix, variants):
    for name, content in variants(folder):
        path = scratch / (prefix + "_" + name + ".dng")
        with path.open("xb") as dst:
            dst.write(content)
        yield path


if __name__ == "__main__":
    folder, scratch = map(Path, sys.argv[1:])
    scratch.mkdir(parents=True, exist_ok=True)
    for label, group in (("7280", sigma), ("5961", pixel), ("bracket", floating)):
        for path in generate(folder, scratch, label, group):
            print(path.stem, path.stat().st_size)
