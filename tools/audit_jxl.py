"""Small JPEG XL DNGs. libjxl decodes each independent block before TIFF padding."""
from pathlib import Path
import struct

import imagecodecs
import numpy as np
import tifffile


def _wrap(data, wrapper):
    # Keep libjxl's signature, file type and optional level box. Only rebox
    # the final jxlc, so level-10 streams keep their original declaration.
    offset = data.index(b"jxlc") - 4
    if int.from_bytes(data[offset:offset+4], "big") != len(data) - offset:
        raise ValueError("expected a final, bounded jxlc from libjxl")
    head, stream = data[:offset], data[offset+8:]
    if wrapper == "bare":
        return stream
    if wrapper == "jxlp":
        mid = len(stream) // 2
        return (head + struct.pack(">I4sI", 12 + mid, b"jxlp", 0) + stream[:mid]
                + struct.pack(">I4sI", 12 + len(stream) - mid, b"jxlp", 0x80000001)
                + stream[mid:])
    if wrapper == "extended":
        return head + struct.pack(">I4sQ", 1, b"jxlc", len(stream) + 16) + stream
    if wrapper == "to-end":
        return head + struct.pack(">I4s", 0, b"jxlc") + stream
    if wrapper == "jxlc":
        return data
    raise ValueError(wrapper)


def _case(folder, name, wrapper, bits=16, *, rgb=False, separate=False, tiled=False,
          half=False, wide=False, interleave=False, pad=0, omit=(), endian="<", lossy=False):
    path = folder / f"jxl-{name}.dng"
    h, w = 17, 19
    shape = (h, w, 3) if rgb else (h, w)
    depth = 16 if wide else bits
    rng = np.random.default_rng(52546)
    if half:
        source = rng.uniform(-1, 2, shape).astype("f2")
        source.flat[:6] = [0, -0., 2**-24, -2**-24, 2**-14, -2**-14]
    else:
        source = rng.integers(1 << bits, size=shape, dtype="u1" if bits == 8 else "u2")
        source.flat[:4] = [0, 1, (1 << bits) - 2, (1 << bits) - 1]

    matrix = tuple(v for i in range(9) for v in (int(i % 4 == 0), 1))
    tags = [(274, "H", 1, 1, False), (50706, "B", 4, (1, 7, 1, 0), False),
            (50707, "B", 4, (1, 7, 1, 0), False), (50708, "s", 0, "JPEG XL audit", False),
            (50778, "H", 1, 21, False), (50721, "2i", 9, matrix, False),
            (50728, "2I", 3, (1, 1) * 3, False)]
    if not rgb:
        tags += [(33421, "H", 2, (2, 2), False), (33422, "B", 4, (0, 1, 1, 2), False),
                 (50719, "I", 2, (4, 4), False), (50720, "I", 2, (w - 8, h - 8), False)]
    for code, kind, value in [(52553, "f", float(lossy)), (52554, "I", 3), (52555, "I", 1)]:
        if code not in omit:
            tags.append((code, kind, 1, value, False))
    stored = source
    if interleave:
        tags += [(50975, "I", 1, 2, False), (52547, "I", 1, 3, False)]
        stored = np.concatenate([source[i::2] for i in range(2)])
        stored = np.concatenate([stored[:, i::3] for i in range(3)], axis=1)
    if separate:
        stored = np.moveaxis(stored, -1, 0)

    blocks = []
    expected = source
    # The 17th row occupies a one-row strip, or padded bottom tiles.
    bh, bw = (16, 16) if tiled else (h if lossy else 16, w)
    for plane in (stored if separate else [stored]):
        for y in range(0, h, bh):
            for x in range(0, w, bw):
                block = plane[y:y+bh, x:x+bw]
                if tiled:
                    padding = [(0, bh - len(block)), (0, bw - block.shape[1])]
                    block = np.pad(block, padding + [(0, 0)] * (block.ndim - 2), mode="edge")
                data = imagecodecs.jpegxl_encode(
                    np.ascontiguousarray(block), bitspersample=depth, distance=float(lossy),
                    lossless=not lossy, effort=3, decodingspeed=1, usecontainer=True, numthreads=1)
                data = _wrap(data, wrapper)
                decoded = imagecodecs.jpegxl_decode(data, numthreads=1)
                if lossy:  # One complete strip, in sensor order.
                    if decoded.shape != source.shape or np.array_equal(decoded, source):
                        raise ValueError(f"{name}: expected a lossy full-image strip")
                    expected = decoded
                elif decoded.tobytes() != block.tobytes():
                    raise ValueError(f"{name}: libjxl changed lossless samples")
                blocks.append(data + bytes(pad))

    layout = dict(tile=(bh, bw)) if tiled else dict(rowsperstrip=bh)
    tifffile.imwrite(path, iter(blocks), mode="x", shape=stored.shape, dtype=stored.dtype,
                     bitspersample=bits, byteorder=endian, subfiletype=0, compression=52546,
                     photometric="rgb" if rgb else "cfa", planarconfig=2 if separate else 1,
                     metadata=None, extratags=tags, **layout)
    if rgb:
        # Write RGB first to avoid tifffile treating G and B as ExtraSamples.
        with tifffile.TiffFile(path, mode="r+") as tif:
            tif.pages[0].tags[262].overwrite(34892)
    return path, expected.astype("<f4" if half else "<u2").tobytes()


def cases(folder: Path, full: bool):
    yield _case(folder, "bare-cfa12", "bare", 12, omit=(52553, 52554, 52555))
    yield _case(folder, "rgb-tiles-pad1", "jxlc", rgb=True, tiled=True, pad=1, omit=(52553,))
    yield _case(folder, "parts-pad2", "jxlp", pad=2, omit=(52554,))
    yield _case(folder, "wide14-pad3", "jxlc", 14, wide=True, pad=3, omit=(52555,))
    yield _case(folder, "half-parts", "jxlp", half=True, endian=">")
    yield _case(folder, "lossy-rgb8", "bare", 8, rgb=True, lossy=True)
    if full:
        # Keep the same strips while varying one hint or the container.
        yield _case(folder, "control", "jxlc")
        for tag in (52553, 52554, 52555):
            yield _case(folder, f"omit-{tag}", "jxlc", omit=(tag,))
        yield _case(folder, "omit-all", "jxlc", omit=(52553, 52554, 52555))
        yield _case(folder, "parts", "jxlp")
        yield _case(folder, "cfa8", "bare", 8)
        yield _case(folder, "strips-interleaved", "jxlc", interleave=True)
        yield _case(folder, "parts-interleaved", "jxlp", tiled=True, interleave=True, pad=16)
        yield _case(folder, "extended-rgb", "extended", rgb=True, endian=">")
        yield _case(folder, "to-end", "to-end", tiled=True)
        yield _case(folder, "planar-tiles", "jxlp", rgb=True, separate=True, tiled=True)
        yield _case(folder, "planar-half", "jxlc", rgb=True, separate=True, half=True)
        yield _case(folder, "rgb-half", "extended", rgb=True, tiled=True, half=True)
        for bits in range(9, 16):
            yield _case(folder, f"native{bits}", "jxlc", bits, rgb=True, tiled=True)
            yield _case(folder, f"wide{bits}", "jxlp", bits, wide=True, endian=">")
