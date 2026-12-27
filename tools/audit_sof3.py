"""Tiny deterministic SOF3 streams for DNG 1.7.1 pp. 20–21 and 123."""

from pathlib import Path
from struct import pack

import numpy as np
import tifffile


def _segment(marker, payload):
    return pack(">BBH", 255, marker, len(payload) + 2) + payload


# Each DC table assigns the 17 categories to five-bit codes in a different order.
_TABLES = [list(range(i, 17)) + list(range(i)) for i in range(4)]
_CODES = [[f"{table.index(n):05b}" for n in range(17)] for table in _TABLES]
_DHT = _segment(0xc4, b"".join(bytes([i, 0, 0, 0, 0, 17] + [0]*11 + symbols)
                               for i, symbols in enumerate(_TABLES)))


# One code per length 1..16. Category 15 uses 0xfffe, leaving only 0xffff unused.
_LONG_DHT = _segment(0xc4, b"\x00" + b"\x01"*16 + bytes(range(16)))
_LONG_CODES = [["1"*n + "0" for n in range(16)]]


def _interval(rows, channels, predictor, bits, legacy, huffman):
    """Encode one restart interval, with the T.81 H.1.2.1 boundary predictors."""
    codes = []
    for y, row in enumerate(rows):
        for x, pixel in enumerate(row):
            for i in channels:
                if y == 0:
                    p = row[x-1][i] if x else 1 << (bits-1)
                elif x == 0:
                    p = rows[y-1][x][i]
                else:
                    a, b, c = row[x-1][i], rows[y-1][x][i], rows[y-1][x-1][i]
                    p = (a, b, c, a+b-c, a+((b-c) >> 1),
                         b+((a-c) >> 1), (a+b) >> 1)[predictor-1]
                d = (pixel[i] - p + 32768) % 65536 - 32768
                n = abs(d).bit_length()
                codes.append(huffman[i % 4][n])
                if n and (n != 16 or legacy):
                    magnitude = d if d > 0 else (1 << n) - 1 + d
                    codes.append(f"{magnitude:0{n}b}")
    stream = "".join(codes)
    stream += "1" * (-len(stream) % 8)
    data = int(stream, 2).to_bytes(len(stream)//8, "big")
    return data.replace(b"\xff", b"\xff\x00")


def _jpeg(frame, bits, predictor, point, restart, legacy, shared, markers, scans, long_codes):
    h, w, n = frame.shape
    ids = [(7 + 37*i) % 256 for i in range(n)]
    result = b"\xff\xd8"
    if markers:
        result += b"\xff\xff" + _segment(0xef, b"audit\x00") + _segment(0xfe, b"SOF3")
    components = b"".join(bytes([c, 0x11, 0]) for c in ids)
    result += _segment(0xc3, pack(">BHHB", bits, h, w, n) + components)
    if not shared:
        result += _LONG_DHT if long_codes else _DHT
    if restart:
        result += _segment(0xdd, pack(">H", restart*w))
    huffman = _LONG_CODES if long_codes else _CODES
    rows = (frame >> point).tolist()
    interval = restart or h
    for scan in scans or [range(i, min(i+4, n)) for i in range(0, n, 4)]:
        selectors = b"".join(bytes([ids[i], (i % 4) << 4]) for i in scan)
        result += _segment(0xda, bytes([len(scan)]) + selectors + bytes([predictor, 0, point]))
        for k, y in enumerate(range(0, h, interval)):
            if k:
                result += bytes([255, 0xd0 + (k-1) % 8])
            result += _interval(rows[y:y+interval], scan, predictor, bits-point, legacy, huffman)
    return result + b"\xff\xd9"


def cases(folder: Path, full: bool):
    def write(name, *, bits=16, predictor=1, point=0, restart=0, channels=1, shape=(19, 20),
              version=7, markers=False, pad=0, shared=False, scans=None, tiled=False, strips=None,
              jpeg_width=None, cfa=False, long_codes=False):
        path = folder / f"sof3-{name}.dng"
        rng = np.random.default_rng(303)
        data = rng.integers(1 << bits, size=shape, dtype="u2")
        # Repeated category 16 at 16 bits, including the first difference.
        data.flat[:4] = [0, 1 << (bits-1), (1 << bits)-1, 0][:data.size]
        if long_codes:  # Force each category 0..15 on the first row.
            data[0, :17] = [0, 0] + [1 << i for i in range(15)]
        # T.81 H.2.2 rescales by 2**Pt. Use inputs with no discarded low bits.
        data = (data >> point) << point
        h, w = shape
        bh, bw = (16, 16) if tiled else (strips or h, w)
        blocks = []
        for y in range(0, h, bh):
            for x in range(0, w, bw):
                block = data[y:y+bh, x:x+bw]
                if tiled:
                    block = np.pad(block, ((0, bh-len(block)), (0, bw-block.shape[1])), "edge")
                frame = block.reshape(-1, jpeg_width or bw//channels, channels)
                jpeg = _jpeg(frame, bits, predictor, point, restart, version == 0,
                             shared, markers, scans, long_codes)
                blocks.append(jpeg + bytes(pad))
        ver = (1, version, 1 if version == 7 else 0, 0)
        tags = [(50706, "B", 4, ver, False), (50707, "B", 4, ver, False),
                (50708, "s", 0, "SOF3 audit", False), (274, "H", 1, 1, False)]
        if cfa:
            matrix = tuple(n for v in (1, 0, 0, 0, 1, 0, 0, 0, 1) for n in (v, 1))
            tags.extend([(33421, "H", 2, (2, 2), False), (33422, "B", 4, (0, 1, 1, 2), False),
                         (50721, "2i", 9, matrix, False), (50728, "2I", 3, (1, 1)*3, False),
                         (50778, "H", 1, 21, False)])
        tables = b"\xff\xd8" + _DHT + b"\xff\xd9" if shared else None
        layout = dict(tile=(bh, bw)) if tiled else dict(rowsperstrip=bh)
        tifffile.imwrite(path, iter(blocks), shape=shape, dtype="u1" if bits == 8 else "u2",
                         photometric=32803 if cfa else 34892, compression=7, bitspersample=bits,
                         jpegtables=tables, metadata=None, subfiletype=0, extratags=tags, **layout)
        return path, data.astype("<u2").tobytes()

    for p in range(1, 8):
        yield write(f"predictor-{p}", predictor=p, channels=(1, 2, 4)[(p-1) % 3],
                    bits=16 if p == 1 else 12, restart=2, markers=p == 4, point=2 if p == 5 else 0)
    for v in (0, 1):
        yield write(f"category16-v1{v}", version=v)
    yield write("long-codes", bits=15, restart=2, long_codes=True)
    yield write("tiles", tiled=True, channels=4, pad=3, cfa=True)
    yield write("shared", shared=True, strips=16, shape=(17, 20), channels=2)
    yield write("multiscan", channels=4, scans=[[1], [0, 2, 3]], restart=3, predictor=6)
    yield write("reshape", channels=2, jpeg_width=10, shape=(10, 38), cfa=True)
    if full:
        for p in range(1, 8):
            for n in (1, 2, 3, 4):
                yield write(f"p{p}-c{n}", predictor=p, channels=n, shape=(11, 24), restart=3)
        yield write("every-row", channels=2, restart=1, predictor=7, bits=14)
        for bits in range(8, 17):
            yield write(f"pt-{bits}", bits=bits, point=bits-1, predictor=4, channels=2)
        for n in (5, 255):
            yield write(f"components-{n}", channels=n, shape=(3, n), restart=2)
        for h in range(1, 4):
            for w in range(1, 4):
                yield write(f"tiny-{w}x{h}", shape=(h, w), restart=1)
