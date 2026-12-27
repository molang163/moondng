"""Independent DNG 1.7.1 pp. 16, 20–22, 27–29 and 99 fixtures."""
from itertools import product
import subprocess
import zlib

import imagecodecs as ic
import numpy as np
import tifffile


def tags(rgb):
    items = [(274, "H", 1, 1, False), (50706, "B", 4, (1, 7, 1, 0), False),
             (50707, "B", 4, (1, 7, 1, 0), False), (50708, "s", 0, "Numeric test", False)]
    if rgb:
        identity = tuple(v for i in range(9) for v in (int(i % 4 == 0), 1))
        items += [(50721, "2i", 9, identity, False), (50778, "H", 1, 21, False),
                  (50728, "2I", 3, (1, 1) * 3, False)]
    return items


def samples(shape, kind, rng):
    """Generate words directly, including both signs of the finite float limits."""
    bits = int(kind[1:])
    words = rng.integers(1 << bits, size=shape, dtype="u4")
    if kind == "u32":
        words.flat[:8] = (0, 1, 0xffffffff, 0x80000000, 0x7fffffff, 0, 0xffffffff, 1)
        return words, words.astype("<u4").tobytes()

    sign = 1 << (bits - 1)
    normal = 1 << {16: 10, 24: 16, 32: 23}[bits]
    maximum = sign - normal - 1
    words[(words & (sign - 1)) > maximum] -= normal
    limits = [0, 1, normal - 1, normal, maximum]
    words.flat[:10] = limits + [sign + v for v in limits]
    if bits == 24:
        raw = words.astype(">u4").view("u1").reshape(-1, 4)[:, 1:].tobytes()
        floats = ic.float24_decode(raw, byteorder=">")
    else:
        floats = words.astype(f"u{bits // 8}").view(f"f{bits // 8}")
    return words, floats.astype("<f4").tobytes()


def encode(block, kind, predictor, order):
    # TIFF Technical Note 3 differences the *entire* shuffled row. Express
    # the byte shuffle explicitly so widths need not be multiples of 2 or 4.
    h, w, channels = block.shape
    stride = {1: 0, 2: 1, 34892: 2, 34893: 4, 3: 1, 34894: 2, 34895: 4}[predictor]
    if kind == "u32":
        delta = block.copy()
        if stride:
            delta[:, stride:] -= block[:, :-stride]
        return delta.astype(order + "u4").tobytes()
    size = int(kind[1:]) // 8
    octets = block.astype(">u4").view("u1").reshape(h, w * channels, 4)[:, :, -size:]
    if not stride:
        return (octets if order == ">" else octets[:, :, ::-1]).tobytes()
    rows = octets.transpose(0, 2, 1).reshape(h, -1).copy()
    step = stride * channels
    rows[:, step:] -= rows[:, :-step].copy()
    return rows.tobytes()


def cases(folder, full):
    # The final strip is one row. Tiles extend past both dimensions.
    # Vary zlib block types independently of the TIFF predictor.
    layouts = [(1, "mono", "<", False), (4, "mono", ">", False),
               (7, "rgb", ">", False), (19, "planar", "<", True)]
    if full:
        layouts = list(product((1, 3, 4, 7, 16, 19), ("mono", "rgb", "planar"), "<>", (False, True)))
    for kind, dtype in (("u32", "u4"), ("f16", "f2"), ("f24", "f4"), ("f32", "f4")):
        predictors = (1, 2, 34892, 34893) if kind == "u32" else (1, 3, 34894, 34895)
        for p, (width, mode, order, tiled) in product((0, *predictors), layouts):
            name = f"{kind}-p{p}-{width}-{mode}-{'le' if order == '<' else 'be'}-{'tile' if tiled else 'strip'}"
            path = folder / f"numeric-{name}.dng"
            height = 17
            rgb, planar = mode != "mono", mode == "planar"
            rng = np.random.default_rng([int(kind[1:]), width, p, int(rgb)])
            words, expected = samples((height, width, 3 if rgb else 1), kind, rng)
            extra = tags(rgb)
            if width > 1:
                extra += [(50975, "I", 1, 3, False), (52547, "I", 1, 2, False)]
                words = words[np.argsort(np.arange(height) % 3, kind="stable")]
                words = words[:, np.argsort(np.arange(width) % 2, kind="stable")]
            bh, bw = (16, 16) if tiled else (8, width)
            if tiled:
                words = np.pad(words, ((0, -height % bh), (0, -width % bw), (0, 0)), constant_values=1)
            blocks = []
            for plane in np.split(words, 3, axis=2) if planar else [words]:
                for y in range(0, height, bh):
                    for x in range(0, width, bw):
                        data = encode(plane[y:y+bh, x:x+bw], kind, p or 1, order)
                        if p:
                            level, strategy = [(0, 0), (6, zlib.Z_FIXED), (9, 0)][len(blocks) % 3]
                            encoder = zlib.compressobj(level, strategy=strategy)
                            data = encoder.compress(data) + encoder.flush()
                            if len(blocks) == 1:
                                data += bytes(3)  # alignment after the complete zlib trailer
                        blocks.append(data)
            layout = dict(tile=(bh, bw)) if tiled else dict(rowsperstrip=bh)
            shape = (3, height, width) if planar else (height, width, 3) if rgb else (height, width)
            # tifffile takes exact byte counts from the compressed writer.
            # FP24 has no NumPy dtype, so declare its actual depth afterwards.
            tifffile.imwrite(path, iter(blocks), shape=shape, dtype=dtype,
                             compression=8, predictor=p or 1, byteorder=order, metadata=None,
                             photometric="rgb" if rgb else "minisblack", planarconfig=2 if planar else 1,
                             extratags=extra, subfiletype=0, **layout)
            with tifffile.TiffFile(path, mode="r+") as tif:
                fields = tif.pages[0].tags
                fields[262].overwrite(34892)
                if kind == "f24":
                    fields[258].overwrite((24,) * 3 if rgb else 24)
                if not p:
                    fields[259].overwrite(1)
            yield path, expected


def levels(folder, full, cli):
    """Calculate every active site's black independently before taking the maximum."""
    patterns = [(1, 2), (2, 1), (3, 4), (5, 3)] if full else [(1, 2), (3, 4)]
    for (rows, cols), kind in product(patterns, ("u1", "u4", "f4")):
        path = folder / f"levels-{rows}x{cols}-{kind}.dng"
        y, x, c = np.indices((7, 11, 3))
        base = np.arange(rows * cols * 3).reshape(rows, cols, 3) % 11 + 8
        dx, dy = (np.arange(11) % 4 - 2), (np.arange(7) % 3 - 1)
        if kind != "f4":
            base, dx, dy = base * 1025, dx * 1025, dy * 1025
        black = (base[y % rows, x % cols, c] + dx[x] + dy[y]) / 64
        extra = tags(True) + [(50829, "I", 4, (1, 3, 8, 14), False),
                              (50713, "H", 2, (rows, cols), False)]
        for tag, field, nums in [(50714, "2I", base), (50715, "2i", dx), (50716, "2i", dy)]:
            pairs = np.column_stack((nums.ravel(), np.full(nums.size, 64)))
            extra.append((tag, field, nums.size, pairs.ravel().tolist(), False))
        if kind == "f4":
            # Count zero represents an absent table. White defaults to 1.
            extra.append((50712, "H", 0, (), False))
            codes = ((x + 3*y + c - 1) / 16).astype("<f4")
            linear, white = codes, 1
        else:
            # Values at the last index, just beyond it and at UINT_MAX.
            length = 13 if kind == "u1" else 65539
            table = np.linspace(0, 65535, length, dtype="<u2")
            white = np.array([65535, 58001, 53003])
            extra += [(50712, "H", length, table.tobytes(), False),
                      (50717, "I", 3, white.tolist(), False)]
            codes = ((x + y + c) * (length // 13)).astype("<" + kind)
            codes[0, :2] = [[0, 1, length-2], [length-1, length, np.iinfo(kind).max]]
            linear = table[np.minimum(codes, length-1)]
        stored = np.pad(codes, ((1, 1), (3, 1), (0, 0)))
        tifffile.imwrite(path, stored, photometric="rgb", metadata=None, byteorder="<",
                         rowsperstrip=4, subfiletype=0, extratags=extra)
        with tifffile.TiffFile(path, mode="r+") as tif:
            fields = tif.pages[0].tags
            fields[262].overwrite(34892)
            if fields[50712].count != (0 if kind == "f4" else length):
                raise ValueError(f"{path.name}: wrong table length")
        output = path.with_suffix(".linear")
        subprocess.run([cli, "raw", path, output, "--linearized"], check=True)
        if output.read_bytes() != np.pad(linear, ((1, 1), (3, 1), (0, 0))).tobytes():
            raise ValueError(f"{path.name}: incorrect lookup or table tail")
        expected = np.clip((linear - black) / (white - black.max(axis=(0, 1))), 0, 1)
        png = path.with_suffix(".png")
        subprocess.run([cli, "develop", path, png, "--stage", "sensor", "--tone", "linear",
                        "--bits", "16"], check=True)
        actual = ic.png_decode(png.read_bytes())
        np.testing.assert_allclose(actual, expected * 65535, rtol=0, atol=.500001, err_msg=path.name)
        yield path, stored.astype("<u2" if kind == "u1" else "<" + kind).tobytes()
