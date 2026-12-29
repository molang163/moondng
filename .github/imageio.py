"""Check the installed CLI on CC0 files, then compare two localized HDR encoders."""
from fractions import Fraction
from io import BytesIO
from pathlib import Path
import hashlib
import os
import struct
import subprocess
import sys
import tempfile
from xml.etree import ElementTree
import zlib
from urllib.error import URLError
from urllib.request import urlopen

from PIL import Image, ImageChops, ImageFilter, ImageOps, ImageStat

ISO = b"urn:iso:std:iso:ts:21496:-1\0"


def segments(jpg):
    assert jpg[:2] == b"\xff\xd8"
    pos = 2
    while True:
        assert jpg[pos] == 255
        end = pos + 2 + int.from_bytes(jpg[pos+2:pos+4], "big")
        assert pos+4 <= end <= len(jpg)
        yield pos, jpg[pos+1], jpg[pos:end]
        if jpg[pos+1] == 218:
            return
        pos = end


def split(jpg):
    # Keep all bytes of the encoder's own base scan and ICC profile.
    header = list(segments(jpg))
    sos, _, start = header[-1]
    end = jpg.index(b"\xff\xd9", sos + len(start)) + 2
    primary = jpg[:2] + b"".join(
        seg for _, tag, seg in header[:-1]
        if not (tag == 226 and seg[4:].startswith((ISO, b"MPF\0"))
                or tag == 225 and seg[4:].startswith(b"http://ns.adobe.com/"))
    ) + jpg[sos:end]
    aux = jpg[jpg.index(b"\xff\xd8", end):] if end < len(jpg) else b""
    return primary, aux


def zero_code(aux):
    # ISO 21496-1 gain map parameters, including common denominator encoding.
    data = next((s[4+len(ISO):] for _, tag, s in segments(aux)
                 if tag == 226 and s[4:].startswith(ISO)), None)
    if data is None:
        # macOS 15 can report an ISO gain map while writing Adobe XMP in APP1.
        xmp = b"http://ns.adobe.com/xap/1.0/\0"
        packet = next((s[4+len(xmp):] for _, tag, s in segments(aux)
                       if tag == 225 and s[4:].startswith(xmp)), None)
        assert packet is not None, "missing gain map metadata"
        prefix = "{http://ns.adobe.com/hdr-gain-map/1.0/}"
        values = {item.tag[len(prefix):]: Fraction(item.text)
                  for item in ElementTree.fromstring(packet).iter() if item.tag.startswith(prefix)}
        print("XMP parameters", values)
        assert values["BaseRenditionIsHDR"] == 0 and values["Gamma"] > 0
        assert values["GainMapMin"] == 0 < values["GainMapMax"]
        assert values["HDRCapacityMax"] > values["HDRCapacityMin"]
        assert values["OffsetSDR"] == values["OffsetHDR"]
        return
    version, writer, flags = struct.unpack_from(">HHB", data)
    assert version == 0 and not flags & 4
    stream = BytesIO(data[5:])

    def number(signed=False):
        return struct.unpack(">i" if signed else ">I", stream.read(4))[0]

    common = number() if flags & 8 else None

    def ratio(signed=False):
        return Fraction(number(signed), number() if common is None else common)

    base, alt = ratio(), ratio()
    print("ISO parameters", version, writer, hex(flags), "headroom", base, alt)
    assert alt > base
    for _ in range(3 if flags & 128 else 1):
        low, high, gamma, offset, alt_offset = ratio(True), ratio(True), ratio(), ratio(True), ratio(True)
        print("gain range", low, high, "gamma", gamma, "offsets", offset, alt_offset)
        assert low == 0 and high > 0 and gamma > 0 and offset == alt_offset


def gain_mask(name):
    data = Path(name + ".jpg").read_bytes()
    primary, aux = split(data)
    assert aux
    zero_code(aux)
    with Image.open(BytesIO(primary)) as im:
        size = im.size
        print(name, "sampling", im.layer)
        assert im.getexif().get(274, 1) == 1
    with Image.open(BytesIO(aux)) as gain:
        assert gain.mode in ("L", "RGB") and gain.getexif().get(274, 1) == 1
        plane = gain.getchannel(0)
        for channel in gain.split()[1:]:
            plane = ImageChops.lighter(plane, channel)
        print(name, "main", size, "gain", gain.mode, gain.size, "range", plane.getextrema())
        assert plane.getextrema()[0] == 0 < plane.getextrema()[1]
        # A pixel is eligible only if its nearest gain sample and two rings
        # of neighbours are all zero. Drop the two incomplete outer rings.
        interior = plane.filter(ImageFilter.MaxFilter(5)).point([255] + [0]*255)
        interior = ImageOps.expand(ImageOps.crop(interior, 2), 2, fill=0)
        return interior.resize(size, Image.Resampling.NEAREST)


def ordinary(name):
    plain, hdr = [Path(name + s + ".jpg").read_bytes() for s in ("-plain", "")]
    assert plain == hdr and not split(hdr)[1], name
    assert not any(seg[4:].startswith((ISO, b"MPF\0")) for _, _, seg in segments(hdr)), name


def edge_record():
    # Nonzero before JPEG encoding, potentially all zero after quantization.
    # Report the result separately from the three required plain JPEGs.
    primary, aux = split(Path("edge.jpg").read_bytes())
    assert primary == Path("edge-plain.jpg").read_bytes()
    if aux:
        with Image.open(BytesIO(aux)) as gain:
            print("edge -0.98 EV diagnostic", gain.mode, gain.size, gain.getextrema(),
                  "nonzero", gain.width*gain.height - gain.getchannel(0).histogram()[0])
    else:
        print("edge -0.98 EV diagnostic: no gain map")


def common_mask():
    first, second = gain_mask("bright"), gain_mask("apple")
    assert first.size == second.size
    # Check alignment of the two base images independently of the gain values.
    def thumbnail(name):
        primary, _ = split(Path(name + ".jpg").read_bytes())
        with Image.open(BytesIO(primary)) as im:
            return im.convert("L").resize((120, 68))
    a, b = thumbnail("bright"), thumbnail("apple")
    direct, flipped = [ImageStat.Stat(ImageChops.difference(a, x)).mean[0]
                       for x in (b, ImageOps.flip(b))]
    print("alignment MAE", direct, "flipped", flipped)
    assert direct < flipped
    mask = ImageChops.darker(first, second)
    print("interior counts", first.histogram()[255], second.histogram()[255],
          "shared", mask.histogram()[255], "of", first.width * first.height)
    assert 0 < mask.histogram()[255] < first.width * first.height
    return mask


def masked(name, mask, data):
    assert len(data) == 8 * len(mask)
    total = changed = over1 = over2 = direct1 = direct2 = error = 0
    peak = maximum = direct = 0
    for keep, (linear, rgb, display, summed) in zip(mask, struct.iter_unpack("<fBBH", data)):
        if not keep:
            continue
        total += 1
        changed += rgb > 0
        over1 += rgb > 1
        over2 += rgb > 2
        direct1 += display > 1
        direct2 += display > 2
        error += summed
        peak = max(peak, linear)
        maximum = max(maximum, rgb)
        direct = max(direct, display)
    assert total
    print(f"{name} zero-HDR/strip-HDR total={total} linearMax={peak:.7f} sRGB8max={maximum} "
          f"changed={changed} gt1={over1} gt2={over2} MAE={error/(3*total):.6f} "
          f"direct8max={direct} gt1={direct1} gt2={direct2}")
    return maximum, direct


def exports(src, cli, cache):
    from verify_raw import read_samples, sample_file

    def sample(name, table):
        item = next(r for r in read_samples(table) if r["id"] == name)
        return sample_file(item, cache, True)
    # raw.pixls.us timed out on both runners. Only a network failure can select
    # the two JPEGs made by the Linux CLI on this exact candidate.
    low = next(r for r in read_samples("regression_samples.tsv") if r["id"] == "6584")
    source = cache / "6584.dng"
    try:
        if not source.exists():
            with urlopen(low["url"], timeout=15) as response:
                source.write_bytes(response.read())
    except (URLError, TimeoutError, ConnectionError) as exc:
        print("#6584 source offline, reading the two Linux 7cc79b4 exports:", exc)
        for name in ("low.jpg", "low-plain.jpg"):
            data = (Path(__file__).parent / "fallback" / name).read_bytes()
            digest = hashlib.sha256(data).hexdigest()
            assert digest == "6f8774c4ae8e3b5092abc099d530db5a344b47849ae32789fbb7ecafc39dbb6a"
            print(digest, name, len(data))
            Path(name).write_bytes(data)
        source = None
    else:
        source = sample_file(low, cache, False)
    base = src / "examples/7280.dng"
    cases = [("bright", base, ["--exposure", "1"]), ("normal", base, []),
             ("near", base, ["--exposure", "-1"]),
             ("edge", base, ["--exposure", "-0.98"]),
             ("low", source, ["--brightness", "0.85", "--quality", "82"]),
             ("phone", sample("4264", "samples.tsv"), [])]
    for name, file, args in cases:
        if file is None:
            continue
        for hdr in (False, True):
            out = Path(name + ("" if hdr else "-plain") + ".jpg")
            cmd = [cli, "develop", file, out, *args, *(["--ultra-hdr"] if hdr else [])]
            print(*cmd)
            subprocess.run(cmd, check=True)
            print(hashlib.sha256(out.read_bytes()).hexdigest(), out, out.stat().st_size)


def main():
    src, cli, evidence = (Path(x).resolve() for x in sys.argv[1:])
    code = Path(__file__).resolve().with_suffix(".m")
    cache = Path(os.environ["RUNNER_TEMP"]) / "fresh"
    subprocess.run(["sw_vers"], check=True)
    with tempfile.TemporaryDirectory() as tmp:
        os.chdir(tmp)
        exports(src, cli, cache)
        subprocess.run(["xcrun", "clang", "-O2", "-mmacosx-version-min=15.0", "-framework",
                        "Foundation", "-framework", "CoreGraphics", "-framework", "ImageIO",
                        "-framework", "CoreImage", code, "-o", "probe"], check=True)
        failures = []
        for name in ("near", "low", "phone", "normal", "edge"):
            rc = subprocess.run(["./probe", name]).returncode
            print(name, "probe exit", rc)
            try:
                if name == "normal":
                    gain_mask(name)
                    assert split(Path("normal.jpg").read_bytes())[0] == Path("normal-plain.jpg").read_bytes()
                elif name == "edge":
                    edge_record()
                else:
                    ordinary(name)
            except AssertionError:
                rc = 1
            if rc:
                failures.append(name)
        subprocess.run(["./probe", "encode"], check=True)
        for name in ("bright", "apple"):
            data = Path(name + ".jpg").read_bytes()
            print(name, hashlib.sha256(data).hexdigest(), len(data))
            (evidence / (name + ".jpg")).write_bytes(data)
            Path(name + "-strip.jpg").write_bytes(split(data)[0])
            if subprocess.run(["./probe", name]).returncode:
                failures.append(name)
            # Save both complete difference planes before applying a shared mask.
            diff = Path(name + ".diff").read_bytes()
            (evidence / (name + ".diff.z")).write_bytes(zlib.compress(diff, 1))
        assert Path("bright-strip.jpg").read_bytes() == Path("bright-plain.jpg").read_bytes()
        assert not failures, failures
        compare_saved(evidence)


def compare_saved(evidence):
    os.chdir(evidence)
    mask = common_mask()
    mask.save("zero.png")
    mine, apple = [masked(name, mask.tobytes(), zlib.decompress(Path(name + ".diff.z").read_bytes()))
                   for name in ("bright", "apple")]
    assert not any(a <= 2 < b for a, b in zip(apple, mine)), (mine, apple)


if __name__ == "__main__":
    if sys.argv[1] == "--replay":
        compare_saved(Path(sys.argv[2]))
    else:
        main()
