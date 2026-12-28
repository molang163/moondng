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


def directory(tags, magic=0x4352):
    # A CR directory uses Classic TIFF offsets relative to the CR header.
    directory = pack("<2sHIH", b"II", magic, 8, len(tags))
    payload = bytearray()
    start = 14 + 12*len(tags)
    for tag, (kind, data) in sorted(tags.items()):
        fmt = {1: "B", 5: "I", 2: "B", 3: "H", 4: "I", 7: "B", 10: "i", 11: "f"}[kind]
        value = pack(f"<{len(data)}{fmt}", *data)
        count = len(data)//2 if kind in (5, 10) else len(data)
        directory += pack("<HHI", tag, kind, count)
        if len(value) > 4:
            directory += pack("<I", start + len(payload))
            payload.extend(value)
            if len(payload) % 2:
                payload.append(0)
        else:
            directory += value.ljust(4, b"\0")
    return directory + bytes(4) + payload


def matrix(r=10, g=10, b=10):
    return 10, [r, 10, 0, 1, 0, 1, 0, 1, g, 10, 0, 1, 0, 1, 0, 1, b, 10]


def calibration_file(pixels, fields, embedded, common):
    root = {254: (4, [0]), 256: (3, [8]), 257: (3, [8]), 258: (3, [16]), 259: (3, [1]),
            262: (3, [32803]), 273: (4, [0]), 274: (3, [1]), 277: (3, [1]), 278: (3, [8]),
            279: (4, [len(pixels)]), 284: (3, [1]), 33421: (3, [2, 2]), 33422: (1, [0, 1, 1, 2]),
            50706: (1, [1, 7, 1, 0]), 50707: (1, [1, 7, 1, 0]), 50708: (2, b"camera\0"),
            50936: (2, b"Base\0"), **common}
    extra = b""
    if embedded:
        root.update({50778: (3, [21]), 50721: matrix(8, 11, 12), 50933: (4, [0]), 50934: (2, b"Alt\0")})
        extra = directory({50936: (2, b"Alt\0"), **fields})
    else:
        root.update(fields)
    n = len(directory(root, 42))
    root[273] = 4, [n]
    if embedded:
        root[50933] = 4, [n + len(pixels)]
    return directory(root, 42) + pixels + extra


def calibrations(embedded):
    # A named reference compares the full RGB16 render. An "error" affects
    # only this profile, a "shared-error" the settings in IFD 0 for all profiles.
    first = {50778: (3, [17]), 50721: matrix()}
    pair = {**first, 50779: (3, [21]), 50722: matrix(9, 10, 12)}
    triple = {**pair, 52529: (3, [23]), 52531: matrix(12, 10, 9)}
    look = {**first, 50981: (4, [1, 2, 1]), 50982: (11, [45, .8, 1, 45, .8, .4])}
    dims = {50937: (4, [1, 2, 1])}
    table = 11, [55, 1, 1, 55, 1, .3]
    h3 = {**dims, 52537: table}
    forward = {50964: matrix(9), 50965: matrix(12)}
    zero_denominator = 10, [1, 0, *matrix()[1][2:]]
    short = 3, [1]
    yield "base", {50778: (3, [21]), 50721: matrix(8, 11, 12)}, None
    yield "plain", first, None
    yield "look", look, None
    yield "black-long", {**look, 51110: (4, [1])}, None
    yield "offset-rational", {**look, 51109: (10, [1, 1])}, None
    yield "policy", {**look, 50941: short}, "look"
    yield "black", {**look, 51110: short}, "black-long"
    yield "offset", {**look, 51109: short}, "offset-rational"
    yield "signature", {**look, 50932: short}, "look"
    yield "name", {**look, 50936: short}, "look"
    yield "range", {**look, 52551: (7, pack("<HHf", 2, 0, 1))}, "error"
    yield "HSVlimit", {**look, 50937: (4, [1, 1000001, 1]), 50938: look[50982]}, "look"
    yield "curve", {**look, 50940: (11, [0., 0., 1.])}, "look"
    yield "gain", {**look, 52544: (7, gain(2)[:-1])}, "look"
    yield "rgb", {**look, 52543: (7, rgb()[:-1])}, "look"
    yield "neutral", look, "look", {50728: (5, [1, 1, 1, 1])}
    yield "white", look, "shared-error", {50729: (5, [1, 1, 2, 1])}
    yield "white-conflict", look, "shared-error", {50729: (5, [1, 3, 1, 3]), 50728: (5, [1, 1]*3)}
    yield "baseline", look, "offset-rational", {50730: short}
    yield "camera-sig", look, "look", {50931: short}
    if not embedded:
        yield "profile-hint", look, "look", {50934: short}
    yield "pair", pair, None
    yield "triple", triple, None
    yield "pair-F", {**pair, **forward}, None
    yield "triple-F", {**triple, **forward, 52532: matrix()}, None
    yield "CI3-no-CM3", {**pair, 52529: (3, [23])}, "pair"
    yield "CI3-no-CM3-H3", {**pair, 52529: (3, [23]), **h3}, "pair"
    yield "CI3-bad-H3", {**triple, **h3, 52529: (7, [23])}, "pair"
    yield "CM3-short-H3", {**triple, 52531: (10, [1, 1]), **h3}, "pair"
    yield "CM3-short", {**triple, 52531: (10, [1, 1])}, "pair"
    yield "CM3-only", {52529: (3, [23]), 52531: matrix()}, "error"
    yield "CM3-zero", {**triple, 52531: matrix(0, 0, 0)}, "error"
    yield "CM3-denominator", {**triple, 52531: zero_denominator}, "error"
    yield "H3", {**triple, **h3}, "triple"
    yield "H1", {**triple, **dims, 50938: table}, "triple"
    yield "H13", {**triple, **h3, 50938: table}, "triple"
    yield "H123-bad", {**triple, **h3, 50938: table, 50939: (11, [1])}, "triple"
    yield "H123", {**triple, **h3, 50938: table, 50939: table}, None
    yield "H2", {**pair, **dims, 50939: table}, None
    yield "CI1-missing", {k: v for k, v in pair.items() if k != 50778}, "plain"
    yield "CI1-type", {**pair, 50778: (7, [17])}, "plain"
    yield "CI2-missing", {**first, 50722: pair[50722]}, "plain"
    yield "CI2-type", {**pair, 50779: (7, [21])}, "plain"
    yield "CI2-dup", {**pair, 50779: first[50778]}, None
    for code in (0, 99):
        yield f"CI2-{code}", {**pair, 50779: (3, [code])}, "plain"
    yield "CI3-dup", {**triple, 52529: (3, [21])}, "error"
    yield "CI3-custom", {**triple, 52529: (3, [255])}, "error"
    yield "CI3-unknown", {**triple, 52529: (3, [99])}, "error"
    yield "Triple-partialF", {**triple, **forward}, "error"
    yield "Triple-shortF3", {**triple, **forward, 52532: (10, [1, 1])}, "error"
    yield "pair-F2zero", {**pair, 50965: matrix(0, 0, 0)}, "error"
    yield "pair-F2denominator", {**pair, 50965: zero_denominator}, "error"
    yield "pair-F1", {**pair, 50964: matrix(9)}, None
    yield "pair-F1F2zero", {**pair, 50964: matrix(9), 50965: matrix(0, 0, 0)}, "error"
    yield "pair-singularF2", {**pair, 50965: matrix(0)}, "error"
    yield "triple-CM3singular", {**triple, 52531: matrix(0)}, "error"
    yield "CCzero", first, "shared-error", {50723: matrix(0, 0, 0)}
    yield "CCdenominator", first, "shared-error", {50723: zero_denominator}
    yield "ABzero", first, "shared-error", {50727: (5, [1, 1, 0, 1, 1, 1])}
    yield "ABdenominator", first, "shared-error", {50727: (5, [1, 1, 1, 0, 1, 1])}
    yield "XYshort", first, "shared-error", {50729: (5, [1, 1])}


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
            out.write(directory({50721: matrix(), 50778: (3, [21]), **fields}))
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
    sensor = pack("<64H", *((i*1731) % 35947 + 133 for i in range(64)))
    count = 0
    for embedded in (False, True):
        results = {}
        prefix = "profile-1." if embedded else ""
        for name, fields, reference, *common in calibrations(embedded):
            count += 1
            src = work/(("extra-" if embedded else "main-") + name + ".dng")
            src.write_bytes(calibration_file(sensor, fields, embedded, common[0] if common else {}))
            meta = json.loads(run("info"))
            issues = meta["compatibility"]["issues"]
            assert bool(issues) == bool(reference), (src.name, issues)
            assert json.loads(run("check", code=int(bool(issues))))["issues"] == issues, src.name
            run("raw", raw)
            assert raw.read_bytes() == sensor, src.name
            raw.unlink()
            warnings = [i["field"] for i in issues]
            if name in ("CI3-no-CM3-H3", "CM3-short-H3", "CI3-bad-H3"):
                light = "CalibrationIlluminant3" if name == "CI3-bad-H3" else "ColorMatrix3"
                assert warnings == [prefix + light, prefix + "ProfileHueSatMapData3"], src.name
            if name in ("H1", "H3", "H13"):
                assert warnings == [prefix + "ProfileHueSatMap"], src.name
            if name == "neutral":
                assert warnings == ["AsShotNeutral"], src.name
            dropped = embedded and (reference == "error" or name in ("CCzero", "CCdenominator"))
            selected = int(embedded and not dropped and name != "name")
            profiles = meta["camera_profiles"]
            assert meta["selected_profile"] == selected, (src.name, meta["selected_profile"])
            assert len(profiles) == 1 + int(embedded and not dropped), src.name
            if dropped:
                assert "ExtraCameraProfiles" in warnings, src.name
                run("develop", ppm, "--camera-profile", "Alt", code=2)
                assert not ppm.exists(), src.name
            if name in ("policy", "black", "offset"):
                key = {"policy": "embed_policy", "black": "default_black_render", "offset": "baseline_ev"}[name]
                assert profiles[selected][key] == 1, src.name
            if embedded and name == "name":
                assert warnings == [prefix + "ProfileName"], src.name
                run("develop", ppm, "--bits", "16", "--camera-profile", "Embedded")
                assert ppm.read_bytes() == results["look"], src.name
                ppm.unlink()
            if embedded and (reference == "error" or name == "name"):
                reference = "base"
            if reference in ("error", "shared-error"):
                run("develop", ppm, code=1)
                assert not ppm.exists(), src.name
                run("develop", ppm, "--stage", "sensor", "--tone", "linear")
                assert ppm.read_bytes() == linear, src.name
                ppm.unlink()
                continue
            if name == "plain":
                run("develop", ppm, "--stage", "sensor", "--tone", "linear")
                linear = ppm.read_bytes()
                ppm.unlink()
            assert meta["hue_sat_maps"] == {"H2": 1, "H123": 3}.get(name, 0), src.name
            run("develop", ppm, "--bits", "16")
            results[name] = ppm.read_bytes()
            ppm.unlink()
            if reference:
                assert results[name] == results[reference], (src.name, reference)
        assert results["H123"] != results["triple"] != results["pair"] != results["plain"]
        assert results["H2"] != results["pair"]
        assert results["CI2-dup"] == results["plain"]
    # A broken CR payload discards only that profile. The main image is complete.
    src = work/"extra-truncated.dng"
    src.write_bytes(calibration_file(sensor, {50721: matrix()}, True, {})[:-1])
    meta = json.loads(run("info"))
    assert len(meta["camera_profiles"]) == 1 and meta["compatibility"]["issues"]
    run("raw", raw)
    assert raw.read_bytes() == sensor
    raw.unlink()
    run("develop", ppm, "--bits", "16")
    assert ppm.read_bytes() == results["base"]
    ppm.unlink()
    print(f"{count} main/extra profile cases and CR truncation passed")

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
