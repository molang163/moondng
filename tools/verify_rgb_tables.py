#!/usr/bin/env python3
"""Compare RGBTables renders with an independent NumPy reference.

Run: python3 tools/verify_rgb_tables.py --cli ./moondng [--cache /tmp/dngs]
Uses the verify_render.py environment. With --cache, also inject a synthetic
RGBTables tag into a temporary copy of #4264 to visualize its real sky mask.
"""
import argparse
from itertools import product
from pathlib import Path
import shutil
from struct import pack
import subprocess
import sys
import tempfile

import numpy as np
import tifffile

from render_reference import adapt, camera, rgb_to_xyz, srgb_encode, xyz
from verify_opcodes import trim
from verify_raw import read_samples, sample_file
from verify_render import compare_strip, read_ppm16
from verify_sensor import rational
from verify_warp import Warp


D65, D50 = xyz(.3127, .329), xyz(.34567, .35850)
SPACES = [
    rgb_to_xyz(D65, (.64, .33), (.30, .60), (.15, .06)),
    rgb_to_xyz(D65, (.64, .33), (.21, .71), (.15, .06)),
    rgb_to_xyz(D65, (.68, .32), (.265, .69), (.15, .06)),
    rgb_to_xyz(D65, (.708, .292), (.170, .797), (.131, .046)),
    adapt(D50, D65) @ rgb_to_xyz(D50, (.7347, .2653), (.1596, .8404), (.0366, .0001)),
]


def transfer(x, gamma, inverse=False):
    if gamma == 0:
        return x
    if gamma == 1:
        if inverse:
            return np.where(x < .04045, x / 12.92, ((x + .055) / 1.055) ** 2.4)
        return srgb_encode(x)
    if gamma == 4:
        a, b = 1.09929682680944, .018053968510807
        if inverse:
            return np.where(x < 4.5*b, x / 4.5, ((x+a-1) / a)**(1/.45))
        return np.where(x < b, 4.5*x, a*x**.45 - a + 1)
    exponent = {2: 1.8, 3: 2.2}[gamma]
    return x ** (exponent if inverse else 1/exponent)


def transform(rgb, grid, gamma, primaries, extend, hdr):
    """DNG 1.7.1 p. 79. Sum the eight corner contributions explicitly."""
    matrix = np.linalg.solve(SPACES[primaries], SPACES[0])
    value = rgb @ matrix.T
    if hdr:
        value = value * (256 + abs(value)) / (256 * (1 + abs(value)))
    clipped = value.clip(0, 1)
    coords = transfer(clipped, gamma) * (len(grid) - 1)
    lower = np.minimum(np.floor(coords).astype(int), len(grid) - 2)
    frac = coords - lower
    encoded = np.zeros_like(rgb)
    for corner in product((0, 1), repeat=3):
        weight = np.prod(np.where(corner, frac, 1-frac), axis=-1, keepdims=True)
        encoded += weight * grid[tuple(np.moveaxis(lower + corner, -1, 0))]
    result = transfer(encoded, gamma, inverse=True)
    if extend:
        result += value - clipped
    if hdr:
        x = abs(result)
        result = np.sign(result) * 16 * (8*x - 8 + np.sqrt(64*x**2 - 127*x + 64))
    return result @ np.linalg.inv(matrix).T


def composite(rgb, tables, masks, sequential, hdr):
    weights = [masks.get(name, 0.) for name, *_ in tables]
    coverage = sum(weights)
    background = np.maximum(0., 1 - coverage)
    if sequential:
        result = rgb
        for (name, *table), weight in zip(tables, weights):
            alpha = weight if name else background
            result = (1-alpha)*result + alpha*transform(result, *table, hdr)
        return result
    base = rgb
    result = np.zeros_like(rgb)
    for (name, *table), weight in zip(tables, weights):
        if name:
            result += weight * transform(rgb, *table, hdr)
        else:
            base = transform(rgb, *table, hdr)
    return (result + background*base) / (coverage + background)


def make_tables(spec, order, sequential):
    """Return both the binary tag and its quantized, typed source grids."""
    rng = np.random.default_rng(52543)
    payload = bytearray(pack(order+"II", len(spec), sequential))
    tables = []
    for name, n, kind, gamma, primaries, extend in spec:
        payload += pack(order+"H", len(name)) + name.encode("ascii")
        payload += bytes([n, kind, gamma, primaries, extend])
        grid = rng.random((n, n, n, 3))
        if kind == 2:
            stored = grid.astype(order+"f4")
            values = stored.astype(float)
        else:
            maximum = (255, 65535)[kind]
            stored = np.rint(grid * maximum).astype(order + ("u1", "u2")[kind])
            values = stored / maximum
        payload += stored.tobytes()
        tables.append((name, values, gamma, primaries, extend))
    return bytes(payload), tables


def write(path, order, payload, masks, hdr, extra=()):
    # Use wide camera primaries in SDR to force both negative and overrange
    # sRGB values. For HDR use positive sRGB inputs at +2 EV.
    cm = np.linalg.inv(SPACES[0 if hdr else 3])
    pixels = np.random.default_rng(52551).integers(100, 65536, (13, 17, 3), dtype="u2")
    tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50708, "s", 0, "RGBTables test", False),
            (50778, "H", 1, 21, False), (50721, "2i", 9, rational(cm, 10**7), False),
            (50728, "2I", 3, (1, 1)*3, False), (52543, 7, len(payload), payload, False)]
    if hdr:
        tags += [(52551, 7, 8, pack(order+"HHf", 1, 1, 4.), False),
                 (50730, "2i", 1, (2, 1), False)]
    with tifffile.TiffWriter(path, byteorder=order) as tif:
        tif.write(pixels, photometric="rgb", subifds=len(masks), metadata=None, extratags=tags + list(extra))
        for name, mask, area in masks:
            tags = [(254, "I", 1, 65540, False), (52526, "s", 0, name, False)]
            if area:
                tags.append((52536, "I", 4, area, False))
            tif.write(mask, metadata=None, extratags=tags, rowsperstrip=3,
                      compression=8 if area else 1, predictor=bool(area))
    with tifffile.TiffFile(path, mode="r+") as tif:
        root = tif.pages[0]
        root.tags[262].overwrite(34892)  # LinearRaw, with no TIFF ExtraSamples
        for page in root.pages or ():
            page.tags[262].overwrite(52527)
        gains, to_srgb = camera(root.tags)
        return to_srgb((pixels / 65535) * gains)


def resample(mask, shape, start, stop):
    """Bilinear interpolation of a full mask canvas at pixel centers."""
    h, w = shape
    mh, mw = mask.shape
    y = ((np.arange(start, stop) + .5) * mh/h - .5).clip(0, mh-1)[:, None]
    x = ((np.arange(w) + .5) * mw/w - .5).clip(0, mw-1)
    a, b = y.astype(int), x.astype(int)
    c, d = np.minimum(a+1, mh-1), np.minimum(b+1, mw-1)
    fy, fx = y-a, x-b
    top = (1-fx)*mask[a, b] + fx*mask[a, d]
    bottom = (1-fx)*mask[c, b] + fx*mask[c, d]
    return ((1-fy)*top + fy*bottom)[..., None]


def mask_weights(masks, shape):
    result = {}
    for name, mask, area in masks:
        canvas = mask.astype(float)
        if mask.dtype.kind == "u":
            canvas /= np.iinfo(mask.dtype).max
        if area:
            y, x, w, h = area
            rows, cols = mask.shape
            canvas = np.pad(canvas, ((y, h-y-rows), (x, w-x-cols)))
        weight = resample(canvas, shape, 0, shape[0])
        result[name] = np.maximum(result.get(name, 0), weight)
    return result


def cases():
    # Vary gamma and color primaries independently, up to maximum resolution.
    for i in range(5):
        spec = [("", (2, 3, 5, 9, 32)[i], i % 3, i, (i+2) % 5, i % 2)]
        yield f"gamma-{i}", "<>"[i % 2], spec, [], False, False
    yield "hdr", ">", [("", 5, 2, 4, 4, 1)], [], False, True

    y, x = np.indices((13, 17))
    masks = [("sky", (x*255//16).astype("u1"), None), ("face", (y*65535//12).astype("u2"), None)]
    foreground = [("face", 3, 0, 1, 2, 1), ("Sky", 4, 2, 0, 1, 0), ("sky", 5, 1, 3, 4, 1)]
    first = [("", 3, 2, 2, 3, 0)] + foreground
    yield "overlap", "<", first, masks, False, False
    yield "sequential", ">", first, masks, True, False
    yield "no-background", ">", foreground, masks, False, False
    yield "case-mismatch", "<", foreground[1:2], masks, False, False
    rng = np.random.default_rng(52536)
    cropped = [("face", rng.random((5, 5), dtype="f4"), (1, 2, 9, 7)),
               ("sky", rng.integers(0, 256, (7, 8), dtype="u1"), (0, 1, 9, 7)),
               ("face", rng.integers(0, 65536, (4, 5), dtype="u2"), (2, 0, 8, 6))]
    yield "cropped-zip", ">", first, cropped, False, False
    yield "cropped-zip-sequential", "<", first, cropped, True, False


def mask_tables(name, order):
    """Solid white subject, black background. Renders the mask weight itself."""
    payload = pack(order+"II", 2, 0)
    for label, value in [(name, 255), (b"", 0)]:
        payload += pack(order+"H", len(label)) + label + bytes([2, 0, 0, 0, 0]) + bytes([value])*24
    return payload


def sky_fixture(cache, destination):
    sample = next(s for s in read_samples() if s["id"] == "4264")
    source = sample_file(sample, cache, False)
    data = bytearray(source.read_bytes())
    with tifffile.TiffFile(source) as tif:
        root = tif.pages[0]
        raw, sky = root.pages
        mask = sky.asarray()  # Independent JPEG decode via imagecodecs.
        name = sky.tags.valueof(52526).encode("ascii")
        order, count, start = tif.byteorder, len(root.tags), root.offset
        if tif.is_bigtiff or max(root.tags.keys()) >= 52543 or root.tags.valueof(274) != 6:
            raise ValueError("unexpected #4264 directory")
        h, w = raw.shape[:2]
    # Solid white sky, black background. Relocate IFD0 to append the new
    # entry without modifying any original image, SubIFD or metadata offsets.
    payload = mask_tables(name, order)
    if len(data) % 2:
        data.append(0)
    end = start + 2 + count * 12
    data[4:8] = pack(order+"I", len(data))
    data += pack(order+"H", count + 1) + data[start+2:end]
    data += pack(order+"HHII", 52543, 7, len(payload), len(data)+16) + data[end:end+4] + payload
    destination.write_bytes(data)
    return mask / 255, h, w


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--cache", type=Path, help="also check the original #4264 JPEG sky mask")
    parser.add_argument("--output", type=Path, help="keep synthetic DNGs for verify_backends.mjs")
    args = parser.parse_args()
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as folder:
        source, ppm = Path(folder)/"tables.dng", Path(folder)/"render.ppm"
        command = [args.cli.resolve(), "develop", source, ppm, "--bits", "16", "--tone", "linear"]
        worst = {"on": 0., "off": 0.}
        for label, order, spec, masks, sequential, hdr in cases():
            payload, tables = make_tables(spec, order, sequential)
            rgb = write(source, order, payload, masks, hdr)
            weights = mask_weights(masks, rgb.shape[:2])
            target = composite(rgb, tables, weights, sequential, hdr)
            for mode, ideal in [("on", target), ("off", rgb)]:
                subprocess.run([*command, "--look", mode], check=True)
                actual = read_ppm16(ppm, 17, 13)
                compare_strip({mode: actual}, {mode: ideal}, worst, 0, 0, 0)
                del actual
                ppm.unlink()
            print(f"{label} matched")
            if args.output:
                shutil.copyfile(source, args.output / f"tables-{label}.dng")
        # Apply two consecutive trims, then rotate. The weight still refers
        # to the same pixel in the original ActiveArea, not to the new origin.
        masks = [("sky", np.arange(13*17, dtype="u1").reshape(13, 17), None)]
        payload, tables = make_tables([("sky", 3, 0, 0, 0, 0)], "<", False)
        op2 = pack(">I", 1) + trim(1, 2, 12, 16)
        op3 = pack(">I", 1) + trim(1, 1, 8, 11)
        tags = [(51009, 7, len(op2), op2, False), (51022, 7, len(op3), op3, False),
                (50720, "I", 2, (10, 7), False), (274, "H", 1, 6, False)]
        rgb = write(source, "<", payload, masks, False, tags)
        target = composite(rgb, tables, mask_weights(masks, rgb.shape[:2]), False, False)
        subprocess.run([*command, "--look", "on"], check=True)
        actual = read_ppm16(ppm, 7, 10)
        compare_strip({"on": actual}, {"on": np.rot90(target[2:9, 3:13], -1)}, worst, 0, 0, 0)
        del actual
        ppm.unlink()
        print("Two trims and orientation 6 matched")
        if args.output:
            shutil.copyfile(source, args.output / "tables-trim.dng")
        # A uniform 0.8x inverse warp about (8, 6) also moves the subject.
        warp = Warp(1, ((.8, 0, 0, 0, 0, 0),), (.5, .5))
        ops = pack(">I", 1) + warp.encode()
        write(source, "<", mask_tables(b"sky", "<"), masks, False, [(51022, 7, len(ops), ops, False)])
        y, x = np.indices((13, 17))
        weight = ((6 + .8*(y-6))*17 + (8 + .8*(x-8))) / 255
        subprocess.run([*command, "--look", "on"], check=True)
        actual = read_ppm16(ppm, 17, 13)
        compare_strip({"on": actual}, {"on": weight[..., None]}, worst, 0, 0, 0)
        del actual
        ppm.unlink()
        print("Warped RGBTables mask matched")
        if args.output:
            shutil.copyfile(source, args.output / "tables-warp.dng")
        write(source, order, payload[:-1], masks, hdr)
        subprocess.run([*command, "--look", "on"], check=True)
        recovered = ppm.read_bytes()
        ppm.unlink()
        subprocess.run([*command, "--look", "off"], check=True)
        if recovered != ppm.read_bytes():
            raise ValueError("an incomplete RGB table changed the image")
        ppm.unlink()
        print("Incomplete RGB table ignored")
        if args.cache:
            mask, h, w = sky_fixture(args.cache, source)
            subprocess.run([*command, "--look", "on"], check=True)
            actual = np.rot90(read_ppm16(ppm, h, w))  # Undo Orientation 6.
            for start in range(0, h, 64):
                ideal = resample(mask, (h, w), start, min(h, start+64))
                compare_strip({"on": actual}, {"on": ideal}, worst, start, 0, 0)
            del actual
            print("#4264 JPEG sky mask matched")
        print(f"Max |code-ideal| {max(worst.values()):.6f}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
