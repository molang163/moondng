#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Verify the two CLI image streams against the recorded Windows HDR downloads."""
from hashlib import sha256
from pathlib import Path
import struct
import subprocess
import tempfile

# Input, CLI --recipe, CLI --ultra-hdr, actual browser HDR. Run 52522071773.
EXPECTED = {
    "7280": (
        "80ae0b8fdce3f58286fc194513c6ec0080ab07caca753408b00ca72c90e5ad0c",
        "95fdabdd8c4c21ef0ac8c3d35ba0f1dd5eb5c5d3edd6c627d4947013723ede0b",
        "33219ea041d04f3138408334983cfa8f5b4bbfd37b4d2c452eba4a4f346a40e1",
        "ef2be4da2e74d8ed41e25c39b4619c35a3457983cc2fb7e7a09594530b6f6273",
    ),
    "1043": (
        "6719693cddbbe348781592144cbd2ac375adbb8ed80e9e8753f429e2a89c97c9",
        "283f09b5909508d70b622682cd75560c7d7c1954b54dc85144355d7cca023724",
        "a90e9f4637da1eab6e38f52fb4ef99f003f63fddab721fd1be4bc486c0c4e48f",
        "d54cdcd77643fe1c6a278102a2ed836c73aa802dc57846533506d723e70a7a32",
    ),
}
BUILD = Path("_build")
NATIVE = Path("candidate/_build/native/release/build")
CLI = NATIVE / "cmd/moondng/moondng.exe"
REFERENCE = NATIVE / "tools/verify_recipe_hdr/verify_recipe_hdr.exe"


def checked(path, digest):
    data = path.read_bytes()
    if sha256(data).hexdigest() != digest:
        raise ValueError(f"{path} differs from run 52522071773")
    return data


def split(data):
    """Read this encoder's big-endian MP Index and keep both complete JPEG streams."""
    tiff = data.index(b"MPF\0MM\0*") + 4
    entries = tiff + struct.unpack_from(">I", data, tiff + 42)[0]
    size, second, offset = struct.unpack_from(">I12xII", data, entries + 4)
    if size != tiff + offset or size + second != len(data) or data[size - 2:size + 2] != b"\xff\xd9\xff\xd8":
        raise ValueError("MP Index does not match the two JPEG boundaries")
    start = 4 + int.from_bytes(data[4:6], "big")
    end = entries + 32
    if data[end:end + 2] != b"\xff\xdb":
        raise ValueError("expected DQT after MP Index")
    return data[:start] + data[end:size], data[size:], data[start:end]


def inspect(number, root):
    source, standard, direct, browser = EXPECTED[number]
    src = Path("candidate/examples/7280.dng") if number == "7280" else BUILD / "site/samples/1043.dng"
    checked(src, source)
    recipe = BUILD / "exports/msedge" / number / "recipe.json"
    plain, flags, hdr = (root / f"{number}-{kind}.jpg" for kind in ("plain", "flags", "hdr"))
    subprocess.run([CLI, "develop", src, plain, "--recipe", recipe], check=True)
    subprocess.run([CLI, "develop", src, flags, "--ultra-hdr", "--rgb-gain-map", "--quality", "92",
                    "--exposure", "0.8", "--algorithm", "ahd"], check=True)
    subprocess.run([REFERENCE, src, recipe, hdr], check=True)
    jpeg = checked(plain, standard)
    flat, gain, metadata = split(checked(flags, direct))
    photo, secondary, tags = split(checked(hdr, browser))
    print(f"#{number}: all four full SHA-256 values match the Windows run")
    print("Initial segments (browser, CLI HDR)", photo[:12].hex(), flat[:12].hex())
    for name, left, right in (("SDR vs CLI recipe", photo, jpeg), ("gain JPEG vs CLI HDR", secondary, gain)):
        print(name, len(left), sha256(left).hexdigest(), "vs", len(right), sha256(right).hexdigest())
    # Retain all CLI HDR metadata. Only the primary image size and the
    # relative location of the second image move when replacing the base.
    p = 4 + int.from_bytes(jpeg[4:6], "big")
    extra = bytearray(metadata)
    tiff = extra.index(b"MPF\0MM\0*") + 4
    entries = tiff + struct.unpack_from(">I", extra, tiff + 42)[0]
    primary = len(jpeg) + len(extra)
    struct.pack_into(">I", extra, entries + 4, primary)
    struct.pack_into(">I", extra, entries + 24, primary - p - tiff)
    combined = jpeg[:p] + extra + jpeg[p:] + gain
    print("CLI components reassembled", len(combined), sha256(combined).hexdigest())
    print("Metadata identical after MPF size and offset adjustment:", extra == tags)
    if jpeg != photo or gain != secondary or extra != tags or sha256(combined).hexdigest() != browser:
        return False
    print(f"#{number}: both JPEG streams and the reassembled HDR file match")
    return True


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        failed = [key for key in EXPECTED if not inspect(key, Path(tmp))]
        if failed:
            raise ValueError(f"The two CLI image streams did not reproduce these downloads: {failed}")
