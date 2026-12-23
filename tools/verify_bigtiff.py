#!/usr/bin/env python3
"""Rewrap CC0 LG #3864 in a sparse BigTIFF with pixels beyond 8 GiB.

Use a filesystem with sparse file support. The directory, preview and pixels
occupy about 16 MB. Only files in the temporary directory are modified.
"""
import argparse
import json
from pathlib import Path
import struct
import subprocess
import tempfile

from verify_raw import read_samples, sample_file

RAW_IFD = (1 << 32) + 16
PIXELS = (2 << 32) + 65536
PREVIEW = bytes((0, 1, 37, 127, 128, 201, 254, 255))


def lg_fields(source):
    """Preserve the original entries and strip order, replacing only storage pointers."""
    data = source.read_bytes()
    count, = struct.unpack_from("<H", data, 8)
    fields = {}
    for i in range(count):
        at = 10 + 12 * i
        tag, kind, n, offset = struct.unpack_from("<HHII", data, at)
        length = n * {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 10: 8, 12: 8}[kind]
        start = offset if length > 4 else at + 8
        fields[tag] = (kind, n, data[start:start + length])
    n = fields[273][1]
    offsets = struct.unpack(f"<{n}I", fields[273][2])
    sizes = struct.unpack(f"<{n}I", fields[279][2])
    sensor = b"".join(data[o:o+s] for o, s in zip(offsets, sizes))
    assert n == 2448 and set(sizes) == {6528} and len(sensor) == n * sizes[0]
    fields[273] = (16, n, struct.pack(f"<{n}Q", *(PIXELS + i * sizes[0] for i in range(n))))
    fields[279] = (16, n, struct.pack(f"<{n}Q", *sizes))
    return fields, sensor


def directory(f, base, fields):
    """Write aligned BigTIFF entries. Keep addresses for the negative tests."""
    f.seek(base)
    f.write(struct.pack("<Q", len(fields)))
    pos = base + 16 + 20 * len(fields)
    addresses = {}
    for i, (tag, (kind, count, data)) in enumerate(sorted(fields.items())):
        at = base + 8 + 20 * i
        start = at + 12
        if len(data) > 8:
            start = (pos + 7) & ~7
            f.seek(start)
            f.write(data)
            pos = start + len(data)
            data = struct.pack("<Q", start)
        addresses[tag] = (at + 12, start)
        f.seek(at)
        f.write(struct.pack("<HHQ8s", tag, kind, count, data))
    f.write(bytes(8))
    return addresses


def compare(cli, source, path, sensor):
    def info(p):
        return json.loads(subprocess.check_output([*cli, "info", p]))

    a, b = info(source), info(path)
    assert not a.pop("big_tiff") and b.pop("big_tiff")
    assert a.pop("ifd_offset") == 8 and b.pop("ifd_offset") == RAW_IFD
    # Only the rewrapped file has a preview in IFD0.
    assert a.pop("auxiliary") == [] and "preferred_preview" not in a
    layer, = b.pop("auxiliary")
    assert b.pop("preferred_preview") == layer["index"] == 0
    expected = dict(role="preview", subfile_type=1, ifd_offset=16, width=4, height=2,
                    bits=8, photometric=1, compression=1, sample_format=1,
                    samples_per_pixel=1, orientation=a["orientation"])
    for key, value in expected.items():
        assert layer[key] == value, f"preview {key}: {layer[key]} != {value}"
    assert layer["preview"]["color_space"] == 1
    assert a["capture"]["iso"] == 118 and a["capture"]["exposure_time"] > 0
    assert a == b, "metadata differs after rewrapping"
    preview = path.with_name("preview.raw")
    subprocess.run([*cli, "extract", path, "preview", preview], check=True)
    assert preview.read_bytes() == struct.pack("<8H", *PREVIEW), "preview samples differ"
    for op, suffix in [("raw", ".raw"), ("develop", ".ppm")]:
        old, new = (path.with_name(name + suffix) for name in ("original", "rewrapped"))
        for name, out in ((source, old), (path, new)):
            subprocess.run([*cli, op, name, out], check=True)
        assert old.read_bytes() == new.read_bytes(), op
        if op == "raw":
            assert new.read_bytes() == sensor, "strip bytes differ from original"


def reject(cli, path, reason, status=1, message=b""):
    out = path.with_suffix(".raw")
    result = subprocess.run([*cli, "raw", path, out], capture_output=True, timeout=30)
    if (result.returncode != status or result.stdout or not result.stderr
            or message not in result.stderr or out.exists()):
        raise ValueError(f"{reason}: exit {result.returncode}, {result.stderr!r}, output={out.exists()}")


def relocated_strips(cli, path):
    """The same payload before and after 4 GiB must have the same padding rules."""
    def write(pos, payload, *, jpeg=False, overlap=False):
        fields = {
            256: (4, 1, struct.pack("<I", 2 if jpeg else 6)),
            257: (4, 1, struct.pack("<I", 2)),
            258: (3, 1, struct.pack("<H", 8 if jpeg else 16)),
            259: (3, 1, struct.pack("<H", 7 if jpeg else 1)),
            262: (3, 1, struct.pack("<H", 32803)),
            273: (16, 1, struct.pack("<Q", pos)),
            278: (4, 1, struct.pack("<I", 2)),
            279: (16, 1, struct.pack("<Q", len(payload) if jpeg else 8)),
            33421: (3, 2, struct.pack("<HH", 2, 2)), 33422: (1, 4, bytes((0, 1, 1, 2))),
            50706: (1, 4, bytes((1, 7, 1, 0))),
        }
        if not jpeg:
            fields[50829] = (3, 4, struct.pack("<4H", 0, 0, 2, 2))
        if overlap:
            fields[65000] = (7, 9, bytes(9))
        with path.open("wb") as f:
            f.write(struct.pack("<2sHHHQ", b"II", 43, 8, 0, 16))
            links = directory(f, 16, fields)
            if overlap:
                f.seek(links[65000][0])
                f.write(struct.pack("<Q", pos + 8))
            f.seek(pos)
            f.write(payload)

    def read():
        out = path.with_suffix(".raw")
        subprocess.run([*cli, "raw", path, out], check=True)
        data = out.read_bytes()
        out.unlink()
        return data

    # A 2x2 SOF3 image with zero residuals and one DC code.
    stream = (bytes.fromhex("ffd8 ffc3 000b 08 0002 0002 01 011100 ffc4 0014 0001")
              + bytes(16) + bytes.fromhex("ffda 0008 010100010000 0f ffd9"))
    raw = struct.pack("<12H", *range(12))
    for pos in (4096, (1 << 32) + 4096):
        for count in (len(stream), 512, 4096):
            write(pos, stream.ljust(count, b"\xa5"), jpeg=True)
            assert read() == b"\x80\0" * 4
        write(pos, stream.ljust(240, b"\xa5"), jpeg=True)
        reject(cli, path, "unaligned padding", message=b"missing JPEG SOI or EOI")
        write(pos, raw)
        assert json.loads(subprocess.check_output([*cli, "info", path]))["recovered_strip_size"]
        assert read() == raw
        write(pos, raw + b"\0")
        reject(cli, path, "not at EOF", message=b"invalid byte count")
        write(pos, raw, overlap=True)
        reject(cli, path, "recovered bytes overlap private tag", message=b"overlaps TIFF metadata")
    print("SOF3 padding and active-column recovery match on both sides of 4 GiB")


def exercise(cli, source, path):
    fields, sensor = lg_fields(source)
    # Moving the sensor into a SubIFD must leave the LG TIFF/EP capture
    # fields in IFD0, including the rational exposure and both dates.
    capture = {270, 271, 272, 274, 305, 306, 33432, 33434, 33437, 34855, 36867, 37386, 37398}
    root = {k: v for k, v in fields.items() if k in capture or
            50706 <= k <= 50708 or 50721 <= k <= 50731 or k in (50778, 50779, 50964, 50965)}
    root.update({
        254: (4, 1, struct.pack("<I", 1)),
        273: (16, 1, struct.pack("<Q", 4096)),
        279: (16, 1, struct.pack("<Q", len(PREVIEW))),
        330: (18, 1, struct.pack("<Q", RAW_IFD)),
    })
    with path.open("wb") as f:
        f.write(struct.pack("<2sHHHQ", b"II", 43, 8, 0, 16))
        directory(f, 16, root)
        f.seek(4096)
        f.write(b"preview!")
        main = directory(f, RAW_IFD, fields)
        f.seek(PIXELS)
        f.write(sensor)

    # Keep the original dimensionless placeholder. It must not hide the RAW
    # or become eligible for automatic selection.
    meta = json.loads(subprocess.check_output([*cli, "info", path]))
    layer, = meta["auxiliary"]
    assert layer["role"] == "preview" and layer["width"] == layer["height"] == 0
    assert "preferred_preview" not in meta
    out = path.with_name("placeholder.raw")
    result = subprocess.run([*cli, "extract", path, "0", out], capture_output=True)
    assert result.returncode == 1 and b"empty auxiliary image" in result.stderr and not out.exists()
    subprocess.run([*cli, "raw", path, out], check=True)
    assert out.read_bytes() == sensor

    # Give the same strip a complete BlackIsZero directory and known gray levels.
    root.update({
        256: (4, 1, struct.pack("<I", 4)),
        257: (4, 1, struct.pack("<I", 2)),
        258: (3, 1, struct.pack("<H", 8)),
        259: (3, 1, struct.pack("<H", 1)),
        262: (3, 1, struct.pack("<H", 1)),
        277: (3, 1, struct.pack("<H", 1)),
        278: (4, 1, struct.pack("<I", 2)),
    })
    with path.open("r+b") as f:
        links = directory(f, 16, root)
        f.seek(4096)
        f.write(PREVIEW)
    compare(cli, source, path, sensor)
    length = path.stat().st_size
    ptr, offsets = main[273]
    sizes = main[279][1]
    with path.open("r+b") as f:
        def replace(pos, value):
            f.seek(pos)
            old, = struct.unpack("<Q", f.read(8))
            f.seek(pos)
            f.write(struct.pack("<Q", value))
            f.flush()
            return old

        for pos, value, reason in [
            (links[330][1], 1 << 63, "high SubIFD"),
            (ptr, 1 << 63, "high LONG8 array"),
            (offsets, (1 << 63) + PIXELS, "high strip offset"),
            (sizes, (1 << 63) + 6528, "high strip size"),
            (offsets, RAW_IFD, "IFD overlap"), (offsets, offsets, "array overlap"),
            (offsets, 4096, "preview overlap"), (offsets, PIXELS + 6528, "strip overlap"),
            (links[330][1], 16, "cyclic IFD"), (offsets, length - 6527, "short strip"),
        ]:
            old = replace(pos, value)
            reject(cli, path, reason)
            replace(pos, old)
        f.truncate((3 << 32) + 536870913)
        replace(offsets, 3 << 32)
        replace(sizes, 536870913)
        reject(cli, path, "over budget")
    with path.open("wb") as f:
        f.write(b"II*\x00")
        f.truncate(536870913)
    reject(cli, path, "oversized classic TIFF", 2)
    print(f"LG #3864: {length} bytes, raw IFD at {RAW_IFD}, pixels at {PIXELS}, "
          "placeholder rejected, 4x2 preview verified, RAW and PPM identical, 12 bad inputs rejected")


def main():
    if not __debug__:
        raise RuntimeError("validation requires Python assertions")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--cli", nargs="+", required=True)
    args = parser.parse_args()
    sample = next(s for s in read_samples() if s["id"] == "3864")
    source = sample_file(sample, args.cache, False)
    with tempfile.TemporaryDirectory() as folder:
        relocated_strips(args.cli, Path(folder) / "strips.dng")
        exercise(args.cli, source, Path(folder) / "sparse.dng")


if __name__ == "__main__":
    main()
