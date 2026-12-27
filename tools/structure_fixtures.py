"""Small sensor layouts and optional image directories for verify_structure."""
from io import BytesIO
from itertools import product
from struct import pack, pack_into

import numpy as np
import tifffile


def camera_tags():
    return [(274, "H", 1, 1, False), (50706, "B", 4, (1, 7, 1, 0), False),
            (50707, "B", 4, (1, 7, 1, 0), False), (50708, "s", 0, "Layout", False),
            (50778, "H", 1, 21, False), (50728, "2I", 3, (1, 1)*3, False),
            (50721, "2i", 9, tuple(n for i in range(9) for n in (int(i % 4 == 0), 1)), False)]


def fixture(*, order="<", big=False, sub=False, directory="", rows=33, tile=None,
            size=(35, 33), reverse=False, gap=0, active=None, crop=None,
            fields=(1, 1), grouped=False, long8=False):
    w, h = size
    # Every sensor position has a distinct 16-bit value. Reorder whole
    # fields before tile padding. CFA coordinates start at ActiveArea.
    top, left = active[:2] if active else (0, 0)
    y, x = np.indices((h, w))
    color = (y - top) % 2 + (x - left) % 2
    sensor = (257 + 11*(y*w + x) + 24000*color).astype("u2")
    yy, xx = (np.argsort(np.arange(n) % f, kind="stable")
              for n, f in zip((h, w), fields))
    pixels = sensor[np.ix_(yy, xx)]
    root = camera_tags()
    tags = [(254, "I", 1, 0, False), (33421, "H", 2, (2, 2), False),
            (33422, "B", 4, (0, 1, 1, 2), False)]
    for tag, factor in zip((50975, 52547), fields):
        if factor > 1:
            tags.append((tag, "I", 1, factor, False))
    if grouped:
        # Within each padded 16x16 tile, serialize 4x2 rectangles in row-major order.
        tags.append((50974, "I", 2, (4, 2), False))
        padded = np.pad(pixels, ((0, -h % 16), (0, -w % 16)), constant_values=65535)
        tiles = (padded[y:y+16, x:x+16] for y in range(0, h, 16) for x in range(0, w, 16))
        pixels = (t.reshape(4, 4, 8, 2).transpose(0, 2, 1, 3).reshape(16, 16) for t in tiles)
    if active:
        tags.append((50829, "I", 4, active, False))
    if crop:
        tags.extend([(50719, "I", 2, crop, False), (50720, "I", 2, (19, 17), False)])

    stream = BytesIO()
    with tifffile.TiffWriter(stream, byteorder=order, bigtiff=big) as tif:
        if sub:
            tif.write(np.zeros((4, 4, 3), "u1"), photometric="rgb", metadata=None,
                      subifds=1, subfiletype=1, extratags=root)
        else:
            tags.extend(root)
        tif.write(pixels, shape=(h, w), dtype=order + "u2", photometric="cfa", metadata=None,
                  tile=tile, rowsperstrip=None if tile else rows, extratags=tags)
    stream.seek(0)
    with tifffile.TiffFile(stream, mode="r+") as tif:
        page = tif.pages[0].pages[0] if sub else tif.pages[0]
        fmt = tif.tiff
        if rows == 0xffffffff:
            page.tags[278].overwrite(rows)
        if long8:
            page.tags[325 if tile else 279].overwrite(page.databytecounts, dtype=16)
        data = bytearray(stream.getvalue())
        if reverse or gap:
            # Rewrite both the storage order and the offset array, leaving
            # logical block indices and exact byte counts untouched.
            data = data[:page.dataoffsets[0]]
            positions = range(len(page.dataoffsets))
            start = page.tags[324 if tile else 273].valueoffset
            for i in reversed(positions) if reverse else positions:
                if len(data) > page.dataoffsets[0]:
                    data.extend(b"\xa5" * gap)
                pack_into(fmt.offsetformat, data, start + i*fmt.offsetsize, len(data))
                stream.seek(page.dataoffsets[i])
                data.extend(stream.read(page.databytecounts[i]))
        if rows is None or directory == "descending":
            entries = sorted(page.tags.values(), key=lambda t: t.code, reverse=directory == "descending")
            if rows is None:
                entries.remove(page.tags[278])
            pack_into(fmt.tagnoformat, data, page.offset, len(entries))
            p = page.offset + fmt.tagnosize
            for tag in entries:
                stream.seek(tag.offset)
                data[p:p+fmt.tagsize] = stream.read(fmt.tagsize)
                p += fmt.tagsize
            pack_into(fmt.offsetformat, data, p, 0)
        if directory in ("end", "odd"):
            p = page.offset
            end = p + fmt.tagnosize + len(page.tags)*fmt.tagsize + fmt.offsetsize
            data.extend(bytes(-len(data) % fmt.offsetsize + int(directory == "odd")))
            link = tif.pages[0].tags[330].valueoffset if sub else fmt.offsetsize
            pack_into(fmt.offsetformat, data, link, len(data))
            data.extend(data[p:end])
            data[p:end] = bytes(end-p)
        return bytes(data)


def layout_cases():
    # Odd offsets and descending tags probe reader tolerance.
    for order, big in product(("<", ">"), (False, True)):
        key = ("ii" if order == "<" else "mm") + ("-big" if big else "-classic")
        for name, opts in [
            ("ifd0", {}), ("subifd", dict(sub=True)), ("end", dict(directory="end")),
            ("odd", dict(directory="odd")), ("descending", dict(directory="descending")),
            ("rows-absent", dict(rows=None)), ("rows-max", dict(rows=0xffffffff)),
            ("subifd-end", dict(sub=True, directory="end")),
        ]:
            yield "container", key + "-" + name, fixture(order=order, big=big, **opts)
        if big:
            # LONG8 offset and count arrays for two strips, inline for one tile.
            for kind, storage in (("strip", dict(rows=2)), ("tile", dict(tile=(16, 16)))):
                yield "container", f"{key}-{kind}-long8", fixture(
                    order=order, big=True, long8=True, size=(3, 3), **storage)
        for kind, storage in (("strip", dict(rows=8)), ("tile", dict(tile=(16, 16)))):
            for name, opts in [
                ("edges", {}), ("reverse", dict(reverse=True)), ("gaps", dict(gap=40)),
                ("interleaved", dict(fields=(3, 4))),
                ("combined", dict(reverse=True, gap=40, sub=True, fields=(3, 4),
                                  active=(1, 3, 31, 33), crop=(5, 5), grouped=kind == "tile")),
            ]:
                yield "layout", f"{key}-{kind}-{name}", fixture(order=order, big=big, **storage, **opts)
    for w, h in product(range(1, 4), repeat=2):
        yield "layout", f"tiny-{w}x{h}", fixture(size=(w, h), rows=h)
    for name, opts in [
        ("larger-tile", dict(tile=(64, 64))), ("row-fields", dict(fields=(4, 1))),
        ("column-fields", dict(fields=(1, 4))), ("subtiles", dict(tile=(16, 16), grouped=True)),
        ("odd-active", dict(active=(1, 3, 31, 33))), ("odd-crop", dict(crop=(5, 5))),
        ("odd-active-x-crop-y", dict(active=(2, 3, 31, 33), crop=(4, 5))),
        ("odd-active-y-crop-x", dict(active=(1, 2, 31, 33), crop=(5, 4))),
    ]:
        yield "layout", name, fixture(**opts)


def remove(data, page, tag, fmt):
    """Close the entry gap, moving the NextIFD link but no pointed-to bytes."""
    n = len(page.tags)
    end = page.offset + fmt.tagnosize + n * fmt.tagsize + fmt.offsetsize
    out = bytearray(data)
    pack_into(fmt.tagnoformat, out, page.offset, n - 1)
    out[tag.offset:end] = data[tag.offset + fmt.tagsize:end] + bytes(fmt.tagsize)
    return out


def auxiliary_cases():
    file = BytesIO()
    raw = np.arange(32*32, dtype="<u2").reshape(32, 32)*61
    tags = [(254, "I", 1, 0, False), (274, "H", 1, 1, False),
            (50706, "B", 4, (1, 7, 1, 0), False), (50707, "B", 4, (1, 4, 0, 0), False),
            (50708, "s", 0, "Test sensor", False)]
    layers = [("preview", 1, 1), ("depth", 8, 51177),
              ("alpha", 4, 4), ("semantic", 65540, 52527)]
    with tifffile.TiffWriter(file, byteorder="<") as t:
        t.write(raw, metadata=None, extratags=tags, subifds=len(layers))
        for name, role, photo in layers:
            data = raw if name == "alpha" else raw[::2, ::2]
            extra = [(254, "I", 1, role, False), (274, "H", 1, 1, False)]
            if name == "preview":
                extra.extend([(50970, "I", 1, 1, False), (51112, "d", 1, 1., False)])
            if name == "semantic":
                extra.append((52526, "s", 0, "subject", False))
                extra.append((52536, "I", 4, (0, 0, 16, 16), False))
            t.write((data >> 8).astype("u1"), metadata=None, extratags=extra)
    file.seek(0)
    with tifffile.TiffFile(file, mode="r+") as t:
        root = t.pages[0]
        pages = list(root.pages)
        root.tags[262].overwrite(34892)
        for (_, _, photo), p in zip(layers, pages):
            p.tags[262].overwrite(photo)
        original = file.getvalue()
        yield "original", "aux", original
        for i, ((name, _, _), p) in enumerate(zip(layers, pages)):
            def edit(label, pos, data):
                return "auxiliary", f"aux/{name}-{label}", original[:pos] + data + original[pos+len(data):]
            yield edit("strip", p.tags[273].valueoffset, pack("<I", len(original)))
            yield edit("short", p.tags[279].valueoffset, pack("<I", p.databytecounts[0] - 1))
            for tag in (254, 256, 257, 258, 259, 262, 273, 274, 277, 278, 279):
                yield edit(f"type-{tag}", p.tags[tag].offset + 2, pack("<H", 2))
            for tag in (256, 257, 258, 262, 273, 279):
                yield "auxiliary", f"aux/{name}-delete-{tag}", remove(original, p, p.tags[tag], t.tiff)
            yield edit("orientation", p.tags[274].valueoffset, pack("<H", 11))
            yield edit("ifd", root.tags[330].valueoffset+4*i, pack("<I", len(original)))
            if name == "preview":
                for tag in (50970, 51112):
                    yield edit(f"type-{tag}", p.tags[tag].offset + 2, pack("<H", 2))
                yield edit("one-extra", p.offset, pack("<H", len(p.tags) + 1))
                yield edit("ifd-count", p.offset, pack("<H", 256))
            if name == "semantic":
                yield edit("area-type", p.tags[52536].offset + 2, pack("<H", 3))
                yield edit("name", p.tags[52526].valueoffset, b"\0")
                yield edit("name-pointer", p.tags[52526].offset+8, pack("<I", len(original)))


def version_cases():
    """Cross the reader ceiling on a file with no storage version floor."""
    data = fixture()
    yield "original", "levels", data
    for file, minimum in [
        ((1, 0, 0, 0), (1, 1, 0, 0)),
        ((1, 7, 1, 0), (0, 0, 0, 0)),
        ((1, 7, 1, 0), (0, 9, 0, 0)),
        ((1, 7, 1, 0), (1, 7, 1, 1)),
        ((1, 8, 0, 0), (1, 7, 1, 0)),
        ((1, 8, 0, 0), (1, 8, 0, 0)),
        ((2, 0, 0, 0), (1, 7, 1, 0)),
        ((2, 0, 0, 0), (2, 0, 0, 0)),
    ]:
        buf = BytesIO(data)
        with tifffile.TiffFile(buf, mode="r+") as tif:
            for field, value in [(50706, file), (50707, minimum)]:
                tif.pages[0].tags[field].overwrite(bytes(value))
        yield "version", f"levels/{bytes(file).hex()}-{bytes(minimum).hex()}", buf.getvalue()


def field_cases():
    """TIFF 6.0 pp. 15–16 and 36–39. Keep physical and logical order distinct."""
    for order, key in (("<", "ii"), (">", "mm")):
        base = fixture(order=order)
        for value, kind in [(65535, 3), (0x80000000, 4)]:
            buf = BytesIO(base)
            with tifffile.TiffFile(buf, mode="r+") as tif:
                tif.pages[0].tags[278].overwrite(value, dtype=kind)
            yield "container", f"{key}-rows-{value}", buf.getvalue()
        yield "layout", f"{key}-rows-one", fixture(order=order, rows=1)
        # Two SHORT offsets and two SHORT counts fit the four-byte slots.
        buf = BytesIO(fixture(order=order, directory="end", rows=32, reverse=True, gap=6))
        with tifffile.TiffFile(buf, mode="r+") as tif:
            page = tif.pages[0]
            page.tags[273].overwrite(page.dataoffsets, dtype=3)
            page.tags[279].overwrite(page.databytecounts, dtype=3)
        yield "type", f"{key}-inline-strips", buf.getvalue()
        for unit in (1, 2, 3):
            buf = BytesIO(base)
            with tifffile.TiffFile(buf, mode="r+") as tif:
                page = tif.pages[0]
                page.tags[296].overwrite(unit)
                page.tags[282].overwrite((300, 1))
                page.tags[283].overwrite((600, 1))
            yield "container", f"{key}-resolution-{unit}", buf.getvalue()


def enhanced_cases():
    """Main 6x6 CFA, crop (1,1) 5x5. The enhanced pixels are already linear."""
    tags = camera_tags() + [(254, "I", 1, 0, False), (33421, "H", 2, (2, 2), False),
                            (33422, "B", 4, (0, 1, 1, 2), False),
                            (50719, "I", 2, (1, 1), False), (50720, "I", 2, (5, 5), False)]
    raw = np.arange(36, dtype="u2").reshape(6, 6) * 500 + 5000
    for side, origin, size in [(6, None, None), (7, None, None), (8, None, None),
                               (5, None, None), (4, None, None),
                               (8, 2, None), (8, None, 4), (8, 2, 4)]:
        buf = BytesIO()
        y, x = np.indices((side, side))
        rgb = (8000 + np.stack((2*x, 2*y, x+y), axis=-1) * 1100).astype("u2")
        extra = [(254, "I", 1, 16, False), (51182, "s", 0, "Linear test", False)]
        for tag, value in [(50719, origin), (50720, size)]:
            if value is not None:
                extra.append((tag, "I", 2, (value, value), False))
        with tifffile.TiffWriter(buf, byteorder="<") as tif:
            tif.write(raw, photometric="cfa", metadata=None, subifds=1, extratags=tags)
            tif.write(rgb, photometric="rgb", metadata=None, extratags=extra)
        buf.seek(0)
        with tifffile.TiffFile(buf, mode="r+") as tif:
            tif.pages[0].pages[0].tags[262].overwrite(34892)
        yield buf.getvalue(), raw, rgb, (origin or 0) if size else 1, size or 5
