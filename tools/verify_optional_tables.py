#!/usr/bin/env python3
"""Exercise optional camera profile tables through the CLI on synthetic CFA data."""
import argparse
from itertools import product
import json
from pathlib import Path
from struct import pack, unpack
import subprocess
import tempfile

import numpy as np
import tifffile

from verify_sensor import rational


def gain(version, kind=3, gamma=1., low=.5, high=2., rows=2, dy=1., weight=1., value=1.4):
    header = pack("<II4dI5f", rows, 2, dy, 1., 0., 0., 2, 0., 0., 0., 0., weight)
    if version == 2:
        header += pack("<I3f", kind, gamma, low, high)
    data = pack("<8f", *((value*.65, value)*4)) if kind == 3 else bytes([180])*8
    return header + data


def rgb(n=1, comp=0, size=2, kind=0, gamma=0, prim=0, ext=0, name=b"", c=.25):
    field = pack("<H", len(name)) + name + bytes([size, kind, gamma, prim, ext])
    values = [v for x, y, z in product((0., 1.), repeat=3) for v in (c+.4*x, .9*y, .7*z)]
    field += pack("<24f", *values) if kind == 2 else bytes(round(255*v) for v in values)
    return pack("<II", n, comp) + field*n


def cases():
    # Each case names a reference image (if equivalent) and the one expected issue.
    yield "none", {}, None, None
    grid = [15, .8, 1, 15, .8, .7]
    for prefix, dim, data, encoding, field in [
        ("h-", 50937, 50938, 51107, "ProfileHueSatMap"),
        ("l-", 50981, 50982, 51108, "ProfileLookTable"),
    ]:
        dims = field + "Dims"
        table = field + ("Data1" if data == 50938 else "Data")
        valid = prefix + "valid"
        for label, shape, values, control, warning in [
            ("valid", [1, 2, 1], grid, None, None),
            ("two-dims", [1, 2], grid, valid, dims),
            ("short-dims", [1, 2, 1], grid, valid, dims),
            ("skip-s0", [1, 2, 1], grid[3:], valid, table),
            ("wrong-count", [1, 2, 1], grid[:-1], "none", table),
            ("wrong-type", [1, 2, 1], [1]*6, "none", table),
            ("sat-one", [1, 1, 1], grid[:3], "none", dims),
            ("sat-zero", [1, 0, 1], grid, "none", dims),
            ("val-zero", [1, 2, 0], grid, "none", dims),
            ("nan", [1, 2, 1], grid[:3] + [np.nan, .8, .7], "none", table),
            ("sat0", [1, 2, 1], grid[:3] + [15, 0, .7], None, None),
            ("val0", [1, 2, 1], grid[:3] + [15, .8, 0], None, None),
            ("negative", [1, 2, 1], grid[:3] + [15, -.1, .7], "none", table),
            ("lowvalue", [1, 2, 1], grid[:3] + [15, .8, -.1], "none", table),
            ("reset-s0", [1, 2, 1], [15, .8, .4] + grid[3:], valid, table),
            ("layers", [1, 2, 2], grid*2, None, None),
            ("encoding", [1, 2, 2], grid*2, prefix + "layers", field + "Encoding"),
            ("nodim", None, grid, "none", dims),
        ]:
            tags = {data: (4 if label == "wrong-type" else 11, values)}
            if shape:
                tags[dim] = (3 if label == "short-dims" else 4, shape)
            if label == "encoding":
                tags[encoding] = (4, [9])
            yield prefix + label, tags, control, warning
    yield "h-third", {50937: (4, [1, 2, 1]), 50938: (11, grid), 52537: (11, grid)}, \
        "h-valid", "ProfileHueSatMapData3"
    for version, tag in [(1, 52525), (2, 52544)]:
        field = "ProfileGainTableMap" + ("2" if version == 2 else "")
        prefix = f"g{version}-"
        good = gain(version)
        tests = dict(valid=good, small=good[:5], truncated=good[:-1], tail=good+b"q",
                     rows0=gain(version, rows=0), dy0=gain(version, dy=0.),
                     negative=gain(version, value=-.1), nan=gain(version, value=np.nan),
                     weight=gain(version, weight=np.nan), badtype=good)
        if version == 2:
            tests.update(gamma=gain(2, gamma=.2), kind=gain(2, kind=5),
                         range=gain(2, kind=0, low=1.5, high=.2), integer=gain(2, kind=0))
            # DNG p. 87 ignores GainMin/Max for floating-point storage.
            tests["zero-min"] = gain(2, low=0.)
        for name, payload in tests.items():
            valid = name in ("valid", "integer", "zero-min")
            ref = prefix+"valid" if name in ("tail", "zero-min") else None if valid else "none"
            yield prefix+name, {tag: (1 if name == "badtype" else 7, payload)}, ref, None if valid else field
    values = unpack("<24f", rgb(kind=2, c=-.02)[15:])
    for name, payload in dict(
        valid=rgb(), type=rgb(), count=rgb(n=0), comp=rgb(comp=2), header=rgb()[:4],
        short=rgb()[:-1], tail=rgb()+b"X", dim=rgb(size=1), kind=rgb(kind=3),
        gamma=rgb(gamma=5), prim=rgb(prim=5), ext=rgb(ext=2), dup=rgb(n=2),
        utf8=rgb(name="云".encode()), float=rgb(kind=2), negative=rgb(kind=2, c=-.02),
        nan=rgb(kind=2, c=np.nan), clamped=rgb(kind=2)[:15]+pack("<24f", *(max(0, v) for v in values)),
    ).items():
        valid = name in ("valid", "float", "clamped")
        ref = "rgb-valid" if name == "tail" else None if valid else "none"
        yield "rgb-"+name, {52543: (1 if name == "type" else 7, payload)}, ref, None if valid else "RGBTables"


def write(path, pixels, tags):
    extra = [
        (50706, 1, 4, (1, 7, 1, 0), False), (50707, 1, 4, (1, 7, 1, 0), False),
        (274, 3, 1, 1, False),
        (50708, "s", 0, "check", False), (50778, 3, 1, 21, False),
        (50721, 10, 9, rational(np.eye(3), 1), False), (50728, 5, 3, (1, 1)*3, False),
        (33421, 3, 2, (2, 2), False), (33422, 1, 4, (1, 2, 0, 1), False),
        (51110, 4, 1, 1, False),
    ] + [(tag, kind, len(data), data, False) for tag, (kind, data) in tags.items()]
    tifffile.imwrite(path, pixels, photometric=32803, byteorder="<", metadata=None, extratags=extra)


def embedded_profile(fields):
    # A CR directory uses Classic TIFF offsets relative to the CR header.
    tags = {50721: (10, rational(np.eye(3), 1)), 50778: (3, [21]), **fields}
    directory = pack("<2sHIH", b"II", 0x4352, 8, len(tags))
    payload = bytearray()
    start = 14 + 12*len(tags)
    for tag, (kind, data) in sorted(tags.items()):
        fmt = {2: "B", 3: "H", 4: "I", 7: "B", 10: "i", 11: "f"}[kind]
        value = pack(f"<{len(data)}{fmt}", *data)
        count = len(data)//2 if kind == 10 else len(data)
        directory += pack("<HHI", tag, kind, count)
        if len(value) > 4:
            directory += pack("<I", start + len(payload))
            payload.extend(value)
            if len(payload) % 2:
                payload.append(0)
        else:
            directory += value.ljust(4, b"\0")
    return directory + bytes(4) + payload


def verify(cli, work):
    y, x = np.indices((24, 32))
    pixels = (((x*3271+y*157+333) % 35728) + np.array([[17000, 7700], [1132, 17000]])[y%2, x%2]).astype("<u2")
    raw, ppm = work/"out.raw", work/"out.ppm"
    images = {}

    def run(command, *args, code=0):
        result = subprocess.run([cli, command, src, *args], capture_output=True)
        if result.returncode != code:
            raise ValueError(f"{src.name} {command} exited {result.returncode}: {result.stderr.decode()}")
        return result.stdout

    examples = list(cases())
    assert len(examples) == 81
    # Different layers distinguish linear encoding from sRGB.
    layers = [5, .6, 1, 5, .6, .45, 65, 1.25, 1, 65, 1.25, 1.35]
    for dim, tag, enc, field in [(50937, 50938, 51107, "ProfileHueSatMap"),
                                 (50981, 50982, 51108, "ProfileLookTable")]:
        for code in (0, 1, 9):
            tags = {dim: (4, [1, 2, 2]), tag: (11, layers), enc: (4, [code])}
            examples.append((f"{enc}-{code}", tags, f"{enc}-0" if code == 9 else None,
                             field+"Encoding" if code == 9 else None))
    # Keep allocation bounded for a well-formed but oversized tone curve.
    points = np.repeat(np.linspace(0., 1., 65537, dtype="<f4"), 2)
    examples.append(("long-curve", {50940: (11, points)}, "none", "ProfileToneCurve"))
    for name, tags, reference, warning in examples:
        src = work/(name+".dng")
        write(src, pixels, tags)
        issues = json.loads(run("info"))["compatibility"]["issues"]
        assert [i["field"] for i in issues] == ([warning] if warning else []), (name, issues)
        assert all(i["message"] for i in issues), name
        assert json.loads(run("check", code=int(bool(warning))))["issues"] == issues, name
        run("raw", raw)
        assert raw.read_bytes() == pixels.tobytes(), name
        raw.unlink()
        run("develop", ppm, "--bits", "16", "--look", "on")
        images[name] = ppm.read_bytes()
        ppm.unlink()
        if reference:
            assert images[name] == images[reference], (name, reference)
        elif name != "none":
            assert images[name] != images["none"], f"{name} did not change a pixel"
    for enc in (51107, 51108):
        assert images[f"{enc}-0"] != images[f"{enc}-1"], enc

    # One table must not hide the other tables, the profile carrying it,
    # or the gain and RGB tables inherited from the primary profile.
    base = {50936: (2, b"Base\0"), 52544: (7, gain(2)), 52543: (7, rgb())}
    extra = {50936: (2, b"Extra\0"), 50940: (11, [0, 0, .4, .65, 1, 1]),
             50981: (4, [1, 2, 1]), 50982: (11, [30, .7, 1, 30, .7, .6])}
    bad = {50937: (4, [1, 2, 1]), 50938: (11, [1, 2]), 52544: (7, gain(2)[:-1]),
           52543: (7, rgb()[:-1])}
    expected = {"ProfileHueSatMapData1", "ProfileGainTableMap2", "RGBTables"}
    for label, fields in [("good", extra), ("bad", {**extra, **bad})]:
        src = work/f"embedded-{label}.dng"
        write(src, pixels, {**base, 50933: (4, [0])})
        with tifffile.TiffFile(src, mode="r+") as tif:
            tif.pages[0].tags[50933].overwrite(src.stat().st_size)
        with src.open("ab") as out:
            out.write(embedded_profile(fields))
        meta = json.loads(run("info"))
        assert [p["name"] for p in meta["camera_profiles"]] == ["Base", "Extra"]
        profile = meta["camera_profiles"][1]
        assert profile["tone_points"] == 3 and profile["look_dims"] == [1, 2, 1]
        assert profile["rgb_tables"] == [""] and profile["profile_gain_version"] == 2
        issues = meta["compatibility"]["issues"]
        fields = ["profile-1."+field for field in expected] if label == "bad" else []
        assert sorted(i["field"] for i in issues) == sorted(fields), issues
        assert json.loads(run("check", code=int(bool(fields))))["issues"] == issues
        run("raw", raw)
        assert raw.read_bytes() == pixels.tobytes()
        raw.unlink()
        for selection in ("Base", "Extra"):
            run("develop", ppm, "--bits", "16", "--look", "on", "--camera-profile", selection)
            key = label + ("-base" if selection == "Base" else "-extra")
            images[key] = ppm.read_bytes()
            ppm.unlink()
    assert images["good-extra"] != images["good-base"]
    assert images["bad-extra"] == images["good-extra"]
    assert images["bad-base"] == images["good-base"]
    # An internally short table can be ignored. A tag pointing outside
    # the file must still fail before any pixels are written.
    for name, tag in [("h-valid", 50938), ("l-valid", 50982), ("g1-valid", 52525),
                      ("g2-valid", 52544), ("rgb-valid", 52543), ("long-curve", 50940)]:
        src = work/(name+".dng")
        with tifffile.TiffFile(src) as tif:
            offset = tif.pages[0].tags[tag].offset
        with src.open("r+b") as f:
            f.seek(offset+8)
            f.write(pack("<I", src.stat().st_size-1))
        run("info", code=1)
        run("raw", raw, code=1)
        run("develop", ppm, code=1)
        assert not raw.exists() and not ppm.exists(), name
    print("81 profile cases, 6 encodings, large curve, embedded profiles and 6 out-of-file tags passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, required=True)
    with tempfile.TemporaryDirectory() as tmp:
        verify(parser.parse_args().cli.resolve(), Path(tmp))
