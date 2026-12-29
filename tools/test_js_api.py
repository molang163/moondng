#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Check the public JS module and all three offline examples against the native CLI."""
import argparse
import base64
import json
from pathlib import Path
import shutil
from struct import pack
import subprocess
import sys
import tempfile
import unittest
import zlib

import imagecodecs
import numpy as np
from playwright.sync_api import sync_playwright
from PIL import Image
import tifffile

from test_cli import check_short_write, fixture
from verify_auxiliary import write_auxiliary

ROOT = Path(__file__).resolve().parents[1]
EXAMPLES = ROOT / "js/examples"
PHOTO = ROOT / "examples/7280.dng"


def recipes(folder, cli):
    # Compare uncompressed RGB. Switch only the CLI encoder to PNG for the
    # supplied JPEG recipe, then also test a cropped 16-bit mobile recipe.
    source = folder / "photos"
    source.mkdir()
    shutil.copyfile(PHOTO, source / "test.dng")
    original = json.loads((ROOT / "examples/light.moondng.json").read_bytes())
    for bits in (8, 16):
        if bits == 16:
            original.update(bits=16, edge=480, format="png")
            original["sampling"]["touch"] = True
            edits = original["edits"]
            edits.update(temperature=6000, color_noise=50, sharpen=40)
            edits["geometry"].update(quarter_turns=1, mirror=True, width=0.8)
        (folder / f"style{bits}.json").write_text(json.dumps(original))
        recipe = folder / f"cli{bits}.json"
        recipe.write_text(json.dumps({**original, "format": "png"}))
        subprocess.run([cli, "batch", source, folder / f"cli{bits}", "--recipe", recipe], check=True)


def prepare(folder, cli):
    ramp = folder / "ramp.dng"
    ramp.write_bytes(fixture())
    (folder / "unsupported.dng").write_bytes(fixture(compression=32773))
    # Valid Deflate header, one byte short after decompression. Only raw() should hit it.
    (folder / "damaged.dng").write_bytes(fixture(compression=8, samples=zlib.compress(bytes(23))))
    for name, fmt, samples in [
        ("uint", 1, pack("<12I", *(0xffffffff - i for i in range(12)))),
        ("float", 3, pack("<12f", *(i / 8 for i in range(12)))),
    ]:
        (folder / (name + ".dng")).write_bytes(fixture(
            bits=32, compression=8, sample_format=fmt, samples=zlib.compress(samples)))
    # A full 6x6 X-Trans period, in sensor order despite orientation 6.
    xtrans = folder / "xtrans.dng"
    xtrans.write_bytes(fixture(width=6, height=6, samples=pack("<36H", *range(36))))
    pattern = "RGRBGBGBGGRGGRGGBGBGBRGRGRGGBGGBGGRG"
    with tifffile.TiffFile(xtrans, mode="r+") as tif:
        tif.pages[0].tags[33421].overwrite((6, 6))
        tif.pages[0].tags[33422].overwrite(bytes("RGB".index(c) for c in pattern))
    aux = folder / "aux.dng"
    images = write_auxiliary(aux, order=">", big=True)
    # Replace only the IFD0 preview with a complete JPEG, preserving the main RAW.
    jpeg = folder / "jpeg.dng"
    shutil.copyfile(aux, jpeg)
    original = folder / "preview.jpg"
    Image.fromarray(images["preview"]).save(original, quality=91)
    with jpeg.open("ab") as out:
        start = out.tell()
        count = out.write(original.read_bytes())
    with tifffile.TiffFile(jpeg, mode="r+") as tif:
        for tag, value in [(259, 7), (262, 6), (273, start), (279, count)]:
            tif.pages[0].tags[tag].overwrite(value)

    subprocess.run([cli, "raw", PHOTO, folder / "sigma.raw"], check=True)
    subprocess.run([cli, "extract", aux, "preview", folder / "preview.png"], check=True)
    subprocess.run([cli, "develop", ramp, folder / "ramp.png"], check=True)
    for ext in ("png", "ppm"):
        subprocess.run([cli, "develop", ramp, folder / ("edit." + ext), "--bits", "16",
                        "--exposure", "0.75", "--temperature", "5200", "--tint", "-10",
                        "--saturation", "0.6"], check=True)
    recipes(folder, cli)
    subprocess.run(["node", ROOT / "js/test.mjs", folder], check=True)
    for bits in (8, 16):
        actual = imagecodecs.png_decode((folder / f"style{bits}.png").read_bytes())
        expected = imagecodecs.png_decode((folder / f"cli{bits}/test.png").read_bytes())
        np.testing.assert_array_equal(actual, expected, strict=True)
    for bits, name, value in [(8, "ramp.png", 173), (16, "edit.png", 0xbeef)]:
        expected = imagecodecs.png_decode((folder / name).read_bytes())
        expected[0, 0, 0] = value
        actual = imagecodecs.png_decode((folder / f"modified{bits}.png").read_bytes())
        np.testing.assert_array_equal(actual, expected, strict=True)


def convert(folder, expected):
    ramp = folder / "ramp.dng"
    for tool, example in [("node", "convert.mjs"), (sys.executable, "convert.py")]:
        command = [tool, EXAMPLES / example]
        if sys.platform.startswith("linux"):
            check_short_write(unittest.TestCase(), command, ramp, f"short-{example}.png", 16)
        if sys.platform != "win32":
            link = folder / f"link-{example}.png"
            link.symlink_to("missing.png")
            before = set(folder.iterdir())
            result = subprocess.run([*command, ramp, link], cwd=folder, capture_output=True)
            if result.returncode != 1 or set(folder.iterdir()) != before or link.readlink() != Path("missing.png"):
                raise AssertionError(f"{example} replaced or followed a dangling link")
        target = folder / f"照片 {example}.png"
        subprocess.run([*command, PHOTO, target], cwd=folder, check=True)
        np.testing.assert_array_equal(imagecodecs.png_decode(target.read_bytes()), expected, strict=True)
        saved = target.read_bytes()
        for source, dest in [(ramp, target), (folder / "bad.dng", folder / "bad.png")]:
            result = subprocess.run([*command, source, dest], cwd=folder, capture_output=True)
            if result.returncode != 1 or not result.stderr:
                raise AssertionError((example, source, result))
        if target.read_bytes() != saved or (folder / "bad.png").exists():
            raise AssertionError(f"{example} overwrote a file or published a failed conversion")


def browser_test(folder, expected, executable):
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=executable, args=["--disable-gpu"])
        page = browser.new_page(offline=True)
        errors = []
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.on("request", lambda req: errors.append(req.url) if req.url.startswith("http") else None)
        page.goto((ROOT / "_build/js-api/drop.html").as_uri())
        canvas = page.locator("canvas")
        picker = page.locator("input")
        # Use a second file input to put the original File into a native drag payload.
        handle = page.evaluate_handle("() => Object.assign(document.createElement('input'), {type: 'file'})")
        handle.as_element().set_input_files(PHOTO)
        page.evaluate("""input => {
            const dataTransfer = new DataTransfer();
            dataTransfer.items.add(input.files[0]);
            document.body.dispatchEvent(new DragEvent('drop', {dataTransfer, cancelable: true}));
        }""", handle)
        canvas.wait_for(state="visible")
        encoded = canvas.evaluate("node => node.toDataURL().split(',')[1]")
        rgba = imagecodecs.png_decode(base64.b64decode(encoded))
        np.testing.assert_array_equal(rgba[:, :, :3], expected, strict=True)
        np.testing.assert_array_equal(rgba[:, :, 3], 255)
        picker.set_input_files(folder / "bad.dng")
        page.wait_for_function("() => document.querySelector('output').textContent.includes('TIFF')")
        if canvas.is_visible():
            raise AssertionError("failed drop still displays the previous photo")
        for width in (1280, 390):
            if width == 390:
                page.set_viewport_size({"width": width, "height": 844})
                page.reload()
            with page.expect_file_chooser() as chooser:
                page.get_by_role("button", name="选择文件").click()
            chooser.value.set_files(folder / "ramp.dng")
            canvas.wait_for(state="visible")
            if canvas.evaluate("el => [el.width, el.height]") != [3, 4]:
                raise AssertionError("wrong orientation after file selection")
            if page.evaluate("document.documentElement.scrollWidth > innerWidth"):
                raise AssertionError(f"horizontal overflow at {width}px")
        browser.close()
        if errors:
            raise AssertionError(errors)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--browser", default=shutil.which("google-chrome-stable"))
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        folder = Path(directory)
        (folder / "bad.dng").write_bytes(b"bad")
        prepare(folder, args.cli.resolve())
        subprocess.run([args.cli, "develop", PHOTO, folder / "reference.png"], check=True)
        expected = imagecodecs.png_decode((folder / "reference.png").read_bytes())
        convert(folder, expected)
        browser_test(folder, expected, args.browser)
        print("Node, Python and offline Chromium match the native CLI at every pixel", expected.shape)


if __name__ == "__main__":
    main()
