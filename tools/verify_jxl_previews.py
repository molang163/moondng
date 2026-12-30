#!/usr/bin/env python3
"""Compare synthetic DNG preview color with djxl (8-bit SDR RGB or gray)."""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile

import imagecodecs
import numpy as np
from PIL import ImageCms
import tifffile

from verify_auxiliary import output
from verify_icc import curve, fixed, profile
from verify_jxl_depth import icc_stream, pnm


def preview(path, streams, shape, pcs=None, outer=None, *, dtype="u1"):
    tags = [(274, "H", 1, 1, False), (50706, "B", 4, (1, 7, 1, 0), False),
            (50707, "B", 4, (1, 7, 0, 0), False), (50708, "s", 0, "JXL preview", False)]
    if pcs is not None:
        tags.append((50970, "I", 1, pcs, False))
    with tifffile.TiffWriter(path) as tif:
        tif.write(iter(streams), shape=(shape[0]*len(streams), *shape[1:]), dtype=dtype,
                  compression=52546, rowsperstrip=shape[0], metadata=None, subfiletype=1,
                  subifds=1, photometric="rgb" if len(shape) == 3 else "minisblack",
                  iccprofile=outer, extratags=tags)
        tif.write(np.zeros((32, 32, 3), "u2"), photometric="rgb", metadata=None)
    with tifffile.TiffFile(path, mode="r+") as tif:
        tif.pages[0].pages[0].tags[262].overwrite(34892)


def stream(folder, pixels, encoding, *, lossy=False, container=False):
    src, jxl, dst = (folder / name for name in ("input.pnm", "block.jxl", "ref.pnm"))
    src.write_bytes(pnm(pixels, 8))
    subprocess.run(["cjxl", src, jxl, "-e", "3", "-d", str(int(lossy)), "--num_threads=0",
                    "--quiet", f"--container={int(container)}", "-x", encoding], check=True)
    gray = pixels.ndim == 2
    color = "Gra_D65_Rel_SRG" if gray else "RGB_D65_SRG_Rel_SRG"
    subprocess.run(["djxl", jxl, dst, f"--color_space={color}", "--bits_per_sample=8",
                    "--num_threads=0", "--quiet"], check=True)
    header, data = dst.read_bytes().rsplit(b"\n255\n", 1)
    if header != (b"P5\n8 8" if gray else b"P6\n8 8"):
        raise AssertionError(header)
    ref = np.frombuffer(data, "u1").reshape(pixels.shape)
    return jxl.read_bytes(), np.repeat(ref[..., None], 3, axis=-1) if gray else ref


def check_xyb_icc(cli, folder, pixels, dest=None):
    """Decode to sRGB directly with djxl, independent of the embedded input ICC."""
    block = icc_stream(folder, pixels, 1)
    if not imagecodecs.jpegxl_info(block)["xyb"]:
        raise AssertionError("expected XYB with a custom input ICC")
    gray = pixels.ndim == 2
    color = "Gra_D65_Rel_SRG" if gray else "RGB_D65_SRG_Rel_SRG"
    name = "xyb-icc-gray" if gray else "xyb-icc-rgb"
    jxl, dst, src = (folder / f"{name}.{ext}" for ext in ("jxl", "png", "dng"))
    jxl.write_bytes(block)
    subprocess.run(["djxl", jxl, dst, f"--color_space={color}", "--bits_per_sample=8",
                    "--num_threads=0", "--quiet"], check=True)
    expected = imagecodecs.png_decode(dst.read_bytes())
    if gray:
        expected = np.repeat(expected[..., None], 3, axis=-1)
    dst.unlink()
    preview(src, [block], pixels.shape, dtype="u2")
    got = output(cli, src, "extract", "preview")
    np.testing.assert_allclose(got, expected, atol=1, rtol=0)
    print(name, "max error vs djxl", np.abs(got.astype(int) - expected).max())
    if dest:
        shutil.copyfile(src, dest / f"preview-jxl-{name}.dng")


def camera_fixture(cli, folder):
    # Pair a small LinearRaw ramp with two copies of its default rendering.
    src = folder / "look.dng"
    y, x = np.indices((96, 144))
    raw = np.stack((1000+300*x, 2000+400*y, 3000+150*x+110*y), -1).astype("u2")
    matrix = (32405, -15371, -4985, -9693, 18760, 415, 556, -2040, 10572)
    tags = [(50706, "B", 4, (1, 7, 1, 0), False), (50708, "s", 0, "JXL look", False),
            (50778, "H", 1, 21, False), (50728, "2I", 3, (1, 1)*3, False),
            (50721, "2i", 9, tuple(n for v in matrix for n in (v, 10000)), False)]

    def write(*previews):
        with tifffile.TiffWriter(src) as tif:
            tif.write(raw, photometric="rgb", metadata=None, subifds=len(previews), extratags=tags)
            for shape, stream, digest in previews:
                tif.write(iter([stream]), shape=shape, dtype="u1", metadata=None, subfiletype=1,
                          compression=52546, photometric="rgb", rowsperstrip=shape[0],
                          extratags=[(50969, "B", 16, digest, False)])
        with tifffile.TiffFile(src, mode="r+") as tif:
            tif.pages[0].tags[262].overwrite(34892)
        return src

    write()
    pixels = output(cli, src, "develop", "--bits", "8")

    def frame(n, trim=0):
        rgb = pixels.repeat(n, 0).repeat(n, 1)[trim:]
        return rgb.shape, imagecodecs.jpegxl_encode(rgb, lossless=True, numthreads=1), bytes(16)

    return write, frame


def check_camera_look(cli, folder):
    write, frame = camera_fixture(cli, folder)

    def look(*frames):
        return subprocess.check_output([*cli, "camera-look", write(*frames)])

    large, small = frame(6), frame(5)  # long edges 864 and 720
    expected = look(large)
    assert expected != b"null\n"
    broken_large = (large[0], b"bad", large[2])
    broken_small = (small[0], b"bad", small[2])
    assert look(broken_large, small) == expected
    assert look(broken_small, large) == expected
    assert look(broken_large, broken_small) == b"null\n"
    assert look(broken_large, frame(4)) == b"null\n"
    assert look(broken_large, frame(5, trim=1)) != b"null\n"
    assert look(broken_large, frame(5, trim=2)) == b"null\n"
    assert look(broken_large, (small[0], small[1], bytes(range(16)))) == b"null\n"
    print("JPEG XL camera preview selection and fallback passed")


def check(cli, folder, dest):
    # An explicit D50-adapted RGB matrix with identity curves forces an
    # embedded ICC, distinct from a linear enum with similar color.
    fields = {}
    for channel, xyz in zip((b"r", b"g", b"b"), [[.4361, .2225, .0139],
                            [.3851, .7169, .0971], [.1430, .0606, .7139]], strict=True):
        fields[channel + b"XYZ"] = b"XYZ " + bytes(4) + fixed(xyz)
        fields[channel + b"TRC"] = curve()
    icc = folder / "linear.icc"
    icc.write_bytes(profile(4, b"RGB ", b"XYZ ", fields))
    srgb = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
    rgb = np.tile(np.array([[128, 128, 128], [64, 128, 224]], "u1"), (8, 4, 1))
    gray = rgb[..., 0]
    src = folder / "input.dng"
    samples = {}
    for name, pixels, encoding in [
            ("linear", rgb, "color_space=RGB_D65_SRG_Rel_Lin"),
            ("p3", rgb, "color_space=RGB_D65_DCI_Rel_SRG"),
            ("xyb-p3", rgb, "color_space=RGB_D65_DCI_Rel_SRG"),
            ("gray", gray, "color_space=Gra_D65_Rel_Lin"),
            ("icc", rgb, f"icc_pathname={icc}"),
            ("container", rgb, f"icc_pathname={icc}")]:
        block, expected = stream(folder, pixels, encoding, lossy=name == "xyb-p3",
                                 container=name == "container")
        samples[name] = block
        preview(src, [block], pixels.shape, pcs=0 if name == "icc" else None)
        if name != "xyb-p3":
            raw = output(cli, src, "extract", "preview", suffix="raw")
            if raw != pixels.astype("<u2").tobytes():
                raise AssertionError(f"{name}: color transform changed original samples")
        got = output(cli, src, "extract", "preview")
        np.testing.assert_allclose(got, expected, atol=1, rtol=0)
        print(name, "max error vs djxl", np.abs(got.astype(int)-expected).max())
        if dest:
            shutil.copyfile(src, dest / f"preview-jxl-{name}.dng")
    # Outer ICC beats an inner ICC. A declared DNG space beats a stream
    # enum. Conflicting strip profiles still allow a raw-code export.
    for key, pcs, outer in [("icc", 3, srgb), ("linear", 2, None)]:
        preview(src, [samples[key]], rgb.shape, pcs, outer)
        np.testing.assert_array_equal(output(cli, src, "extract", 0), rgb)
    preview(src, [samples["linear"], samples["p3"]], rgb.shape)
    output(cli, src, "extract", 0, reject=True)
    assert output(cli, src, "extract", 0, suffix="raw") == rgb.astype("<u2").tobytes()*2
    print("ICC precedence, explicit PreviewColorSpace and mismatched strips passed")
    for pixels in (gray, rgb):
        check_xyb_icc(cli, folder, pixels.astype("u2") * 257, dest)
    check_camera_look(cli, folder)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        check([args.cli], Path(tmp), args.output)
