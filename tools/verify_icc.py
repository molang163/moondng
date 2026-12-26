#!/usr/bin/env python3
"""Check the embedded ICC path against LittleCMS 2 using synthetic LinearRaw DNGs.

Run: python3 tools/verify_icc.py --cli ./moondng
Uses the verify_render.py environment and the system liblcms2 shared library.
"""
import argparse
from contextlib import ExitStack
import ctypes as ct
from ctypes.util import find_library
import json
from pathlib import Path
import shutil
from struct import pack
import subprocess
import sys
import tempfile

import numpy as np
import tifffile

from verify_multicolor import srgb
from verify_render import read_ppm16

D50 = [.9642, 1., .8249]


def lcms_xyz(profile, inputs):
    """Let LittleCMS decode the original ICC bytes and perform device -> PCS."""
    dll = find_library("lcms2")
    if not dll:
        raise OSError("liblcms2 not found")
    lcms = ct.CDLL(dll)
    ptr, uint = ct.c_void_p, ct.c_uint32

    def api(name, result, *args):
        f = getattr(lcms, name)
        f.argtypes, f.restype = args, result
        return f

    close = api("cmsCloseProfile", ct.c_int, ptr)
    with ExitStack() as stack:
        source = api("cmsOpenProfileFromMem", ptr, ct.c_char_p, uint)(profile, len(profile))
        if not source:
            raise ValueError("LittleCMS rejected the source profile")
        stack.callback(close, source)
        target = api("cmsCreateXYZProfile", ptr)()
        if not target:
            raise ValueError("LittleCMS could not create the XYZ profile")
        stack.callback(close, target)
        fmt = api("cmsFormatterForColorspaceOfProfile", uint, ptr, uint, ct.c_int)
        # Relative colorimetric, no cache or optimizations. Each LUT fixture
        # has only A2B0, so no other intent-specific table can override it.
        create = api("cmsCreateTransform", ptr, ptr, uint, ptr, uint, uint, uint)
        transform = create(source, fmt(source, 2, 0), target, fmt(target, 0, 1), 1, 0x140)
        if not transform:
            raise ValueError("LittleCMS rejected the device-to-XYZ transform")
        stack.callback(api("cmsDeleteTransform", None, ptr), transform)
        codes = np.ascontiguousarray(np.rint(inputs.clip(0, 1) * 65535), dtype=np.uint16)
        xyz = np.empty((*codes.shape[:2], 3), dtype=np.float64)
        api("cmsDoTransform", None, ptr, ptr, ptr, uint)(
            transform, codes.ctypes.data, xyz.ctypes.data, xyz.size // 3)
        return xyz


def fixed(values):
    return np.rint(np.asarray(values) * 65536).astype(">i4").tobytes()


def aligned(data):
    return data + bytes(-len(data) % 4)


def profile(version, space, pcs, tags):
    """Pack an input profile according to ICC.1 §§7–10, including tag alignment."""
    header = bytearray(128)
    header[8:10] = bytes([version, 0x40])
    header[12:24] = b"scnr" + space + pcs
    header[24:36] = pack(">6H", 2026, 1, 1, 0, 0, 0)
    header[36:40] = b"acsp"
    header[68:80] = fixed(D50)
    if version == 4:
        label = b"mluc" + pack(">III4sII", 0, 1, 12, b"enUS", 6, 28) + "ICC".encode("utf-16be")
        desc = copy = label
    else:
        desc = b"desc" + pack(">II", 0, 4) + b"ICC\0" + bytes(78)
        copy = b"text" + bytes(4) + b"CC0\0"
    fields = {b"desc": desc, b"cprt": copy, b"wtpt": b"XYZ " + bytes(4) + fixed(D50), **tags}
    directory = pack(">I", len(fields))
    start = 132 + 12 * len(fields)
    data = b""
    for key, payload in fields.items():
        directory += key + pack(">II", start + len(data), len(payload))
        data += aligned(payload)
    header[:4] = pack(">I", start + len(data))
    return bytes(header) + directory + data


def curve(*samples):
    return b"curv" + pack(">II", 0, len(samples)) + np.asarray(samples, ">u2").tobytes()


def param(kind, *values):
    return b"para" + pack(">IHH", 0, kind, 0) + fixed(values)


def matrix(version):
    primaries = [[.43, .22, .014], [.385, .714, .095], [.1492, .066, .7159]]
    curves = ([curve(448), curve(0, 3000, 19000, 39000, 65535), curve()] if version == 2 else
              [param(1, 1.8, 1.25, -.25), param(2, 1.5, .875, .05, .02),
               param(3, 2.4, 1 / 1.055, .055 / 1.055, 1 / 12.92, .04045)])
    fields = {}
    for channel, xyz, trc in zip((b"r", b"g", b"b"), primaries, curves):
        fields[channel + b"XYZ"] = b"XYZ " + bytes(4) + fixed(xyz)
        fields[channel + b"TRC"] = trc
    return profile(version, b"RGB ", b"XYZ ", fields)


def table(values, width):
    return np.rint(np.asarray(values) * (256**width - 1)).astype(f">u{width}").tobytes()


def clut(dims, lab):
    grid = np.moveaxis(np.indices(dims), 0, -1) / (np.asarray(dims) - 1)
    r, g, b = (grid[..., i] for i in range(3))
    k = grid[..., 3] if len(dims) == 4 else 0.
    # Include cross terms to distinguish tetrahedral from trilinear results.
    if lab:
        return np.stack([.2 + .21*r + .23*g + .13*b + .06*k, .5 + .08*(r-g) + .04*k*b,
                         .5 + .05*(g-b) + .06*r*b], axis=-1)
    return np.stack([.18*r + .17*g + .07*b + .04*g*b, .1*r + .3*g + .05*b,
                     .02*r + .08*g + .28*b + .03*r*b], axis=-1)


def legacy(width, lab, channels=3):
    ni, no = (256, 256) if width == 1 else (17, 19)
    lut = (b"mft1" if width == 1 else b"mft2") + bytes(4) + bytes([channels, 3, 4, 0])
    lut += fixed(np.eye(3))
    if width == 2:
        lut += pack(">HH", ni, no)
    lut += table(np.linspace(0, 1, ni) ** 1.35, width) * channels
    lut += table(clut([4] * channels, lab), width)
    lut += table(np.linspace(0, 1, no) ** 1.1, width) * 3
    return lut


def mab(width, lab):
    # Reverse physical order, unequal grid sizes, padded embedded curves,
    # and all five processing elements, including nonzero affine offsets.
    dims = [3, 5, 4]
    grid = bytes(dims) + bytes(13) + bytes([width, 0, 0, 0]) + table(clut(dims, lab), width)
    a = aligned(curve(288)) + curve() + param(0, 1.5)
    m = aligned(curve(0, 18000, 65535)) + curve() * 2
    affine = fixed([.91, .07, .01, .02, .93, .01, .02, .03, .92, .01, .02, .03])
    b = param(4, 2., .9, .01, .2, .2, .02, .01) + curve() * 2
    offsets, payload = [], b""
    for part in [a, grid, m, affine, b]:
        offsets.append(32 + len(payload))
        payload += aligned(part)
    return b"mAB " + bytes(4) + pack(">BB2x5I", 3, 3, *reversed(offsets)) + payload


def wide_lut(planes, width):
    # DeviceN profiles: a cross term between a slice coordinate and one
    # of the tetrahedron axes distinguishes the two interpolation steps.
    grid = np.moveaxis(np.indices([2] * planes), 0, -1)
    gray = .1 + .7 * grid[..., 1] * grid[..., -3]
    block = bytes([2] * planes) + bytes(16 - planes) + bytes([width, 0, 0, 0])
    block += table(.5 * gray[..., None] * np.array(D50), width)
    curves = curve() * 3
    offsets = [32, 0, 0, 32 + len(curves), 32 + len(curves) + len(block)]
    lut = b"mAB " + bytes(4) + pack(">BB2x5I", planes, 3, *offsets) + curves + block + curve() * planes
    return profile(4, f"{planes}CLR".encode(), b"XYZ ", {b"A2B0": lut})


def write(path, samples, profiles, byteorder="<"):
    def rational(code, values, kind="2i"):
        pairs = [(round(x * 10000), 10000) for x in np.asarray(values).ravel()]
        return (code, kind, len(pairs), sum(pairs, ()), False)

    n = samples.shape[-1]
    # Nontrivial metadata catches accidental double application of white
    # balance, camera matrices or BaselineExposure on the ICC path.
    tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50708, "s", 0, "ICC fixture", False),
            rational(50730, [-.75])]
    if n > 1:
        tags += [rational(50721, np.eye(n, 3)), rational(50728, [.8, 1., .6] + [.9]*(n-3), "2I"),
                 (50778, "H", 1, 21, False)]
    for i, (icc, pre) in enumerate(profiles):
        tag = 50831 + 2*i
        tags.append((tag, 7, len(icc), icc, False))
        if pre is not None:
            tags.append(rational(tag + 1, pre))
    photo = {1: "minisblack", 3: "rgb"}.get(n, "separated")
    tifffile.imwrite(path, samples.squeeze(), photometric=photo, byteorder=byteorder,
                     rowsperstrip=7, metadata=None, extratags=tags)
    with tifffile.TiffFile(path, mode="r+") as tif:
        tif.pages[0].tags[262].overwrite(34892)


def cases():
    reduce = np.array([[.9, .1, 0, 0], [0, .75, 0, .25], [.1, -.1, .75, .25]])
    square = np.array([[.8, 0, 0, .2], [0, .9, .1, 0], [0, .25, .75, 0], [.2, 0, 0, .8]])
    yield "rgb", 3, (matrix(2), None), (matrix(4), reduce[:, :3])
    yield "gray", 1, (profile(2, b"GRAY", b"XYZ ", {b"kTRC": curve(384)}), [[.75]]), (
        profile(4, b"GRAY", b"Lab ", {b"kTRC": param(0, 1.3)}), None)
    yield "wide", 4, (matrix(4), reduce), (
        profile(4, b"4CLR", b"Lab ", {b"A2B0": legacy(2, True, 4)}), square)
    for planes in (5, 8):
        yield f"mab-{planes}CLR", planes, (wide_lut(planes, 1), None), (wide_lut(planes, 2), None)
    for lab in [False, True]:
        pcs = b"Lab " if lab else b"XYZ "
        for name, make in [("legacy", legacy), ("mab", mab)]:
            yield f"{name}-{pcs.decode().strip()}", 3, *[
                (profile(2 if make is legacy else 4, b"RGB ", pcs, {b"A2B0": make(w, lab)}), None)
                for w in [1, 2]]


def check(cli, folder, name, planes, first, second):
    path = folder / f"{name}.dng"
    samples = np.random.default_rng(50831).integers(0, 65536, (17, 23, planes), dtype=np.uint16)
    samples[0, 0], samples[0, 1], samples[0, 2] = 0, 65535, 32768
    write(path, samples, (first, second), ">" if planes == 4 else "<")
    info = json.loads(subprocess.check_output([cli, "info", path]))
    for i, (choice, (icc, pre)) in enumerate([("as-shot", first), ("current", second)]):
        meta = info[choice.replace("-", "_") + "_icc"]
        inputs = samples / 65535
        if pre is not None:
            inputs = inputs @ np.transpose(pre)
        transform = {
            "rgb": ("matrix/TRC", "matrix/TRC"), "gray": ("grayTRC", "grayTRC"),
            "wide": ("matrix/TRC", "mft2"), "mab": ("mAB", "mAB"), "legacy": ("mft1", "mft2"),
        }[name.split("-")[0]][i]
        if (meta["transform"] != transform or meta["version"] != f"{icc[8]}.4.0"
                or meta["channels"] != inputs.shape[-1]
                or meta["input_space"] != icc[16:20].decode().strip()
                or meta["pcs"] != icc[20:24].decode().strip()
                or meta["pre_matrix"] != ([] if pre is None else np.ravel(pre).tolist())):
            raise ValueError(f"unexpected ICC metadata for {name} {choice}: {meta}")
        pcs = lcms_xyz(icc, inputs)
        expected = srgb(pcs, np.eye(3), None, white=D50)
        out = folder / f"{name}-{choice}.ppm"
        subprocess.run([cli, "develop", path, out, "--icc", choice,
                        "--tone", "linear", "--bits", "16"], check=True)
        compare(out, expected, transform)


def compare(out, expected, transform):
    h, w = expected.shape[:2]
    actual = read_ppm16(out, w, h).astype(int)
    delta = np.abs(actual - expected)
    print(f"{out.stem} {transform}: max_abs RGB16={delta.max()}")
    # LittleCMS quantizes intermediate LUT and TRC values to 16 bits.
    if delta.max() > (16 if transform in ("mft1", "mft2", "mAB") else 4):
        y, x, c = np.unravel_index(delta.argmax(), delta.shape)
        raise ValueError(f"{out.name} ({x},{y}) channel {c}: "
                         f"got {actual[y,x,c]}, expected {expected[y,x,c]}")


def check_errors(cli, folder):
    samples = np.random.default_rng(50833).integers(0, 65536, (11, 13, 3), dtype=np.uint16)
    path, out = folder / "bad.dng", folder / "bad.ppm"
    good = matrix(4)

    def render(*args):
        subprocess.run([cli, "develop", path, out, *args], check=True)
        pixels = out.read_bytes()
        out.unlink()
        return pixels

    write(path, samples, [(good, None), (good, None)])
    normal, selected = render(), render("--icc", "current")
    if normal == selected:
        raise ValueError("fixture does not distinguish ICC and standard rendering")
    aliased = bytearray(mab(2, False))
    aliased[16:20] = aliased[24:28]  # matrix points into the CLUT
    for bad in (good[:-1], good[:136] + b"\xff" * 4 + good[140:],
                profile(4, b"RGB ", b"XYZ ", {b"A2B0": bytes(aliased)}),
                profile(4, b"RGB ", b"XYZ ", {b"A2B0": mab(2, False)[:-16]})):
        for slot, bad_name, valid_name in [(0, "as-shot", "current"), (1, "current", "as-shot")]:
            profiles = [(good, None), (good, None)]
            profiles[slot] = (bad, None)
            write(path, samples, profiles)
            info = json.loads(subprocess.check_output([cli, "info", path]))
            tag = f"tag {50831 + 2*slot}:"
            field = ("AsShotICCProfile", "CurrentICCProfile")[slot]
            if (info.get(bad_name.replace("-", "_") + "_icc") is not None
                    or len(info["icc_warnings"]) != 1 or not info["icc_warnings"][0].startswith(tag)
                    or not any(i["field"] == field for i in info["compatibility"]["issues"])):
                raise ValueError(f"missing or misplaced warning for {bad_name} ICC")
            if render() != normal or render("--icc", valid_name) != selected:
                raise ValueError(f"broken {bad_name} ICC changed a different color path")
            result = subprocess.run([cli, "develop", path, out, "--icc", bad_name], capture_output=True)
            if result.returncode != 1 or tag.encode() not in result.stderr or out.exists():
                raise ValueError(f"expected rejection of broken ICC data: {result}")
    write(path, samples, [(good[:8] + bytes([5]) + good[9:], None)])
    subprocess.run([cli, "develop", path, out], check=True)
    out.unlink()
    result = subprocess.run([cli, "develop", path, out, "--icc", "as-shot"], capture_output=True)
    if result.returncode != 1 or b"unsupported" not in result.stderr or out.exists():
        raise ValueError(f"expected refusal of unsupported ICC version: {result}")
    print("invalid ICC refused on request, default and alternate ICC unchanged, unsupported version optional")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--output", type=Path, help="keep valid DNGs for verify_backends.mjs")
    args = parser.parse_args()
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        for case in cases():
            check(args.cli.resolve(), Path(tmp), *case)
            if args.output:
                shutil.copyfile(Path(tmp) / f"{case[0]}.dng", args.output / f"icc-{case[0]}.dng")
        check_errors(args.cli.resolve(), Path(tmp))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"FAIL: {exc}")
