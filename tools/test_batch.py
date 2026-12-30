#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Compare real offline studio downloads with batch output from a built CLI."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np
from playwright.sync_api import expect, sync_playwright

from test_studio import SAMPLE, download, drag, expose, open_page, ready
from verify_opcodes import write as write_linear


def export(page, recipe, kind, bits=8, *, quality=False):
    page.locator("#export").click()
    box = page.locator("#saver")
    save = box.get_by_role("button", name="Save recipe", exact=True)
    for option in ("Data", "DNG", "JPEG"):
        box.get_by_role("button", name=option, exact=True).click()
        if option == "JPEG":
            box.get_by_role("button", name="HDR", exact=True).click()
        # The batch command cannot write these formats.
        expect(save).to_be_hidden()
    box.get_by_role("button", name="Standard", exact=True).click()
    box.get_by_role("button", name=kind, exact=True).click()
    box.get_by_role("button", name="1600", exact=True).click()
    if kind != "JPEG":
        box.get_by_role("button", name=f"{bits}-bit", exact=True).click()
    if quality:
        box.get_by_role("slider", name="Quality").press("Shift+ArrowLeft")
    with page.expect_download() as saved:
        save.click()
    if not saved.value.suggested_filename.endswith(".moondng.json"):
        raise ValueError(saved.value.suggested_filename)
    saved.value.save_as(recipe)
    with page.expect_download(timeout=60000) as image:
        box.get_by_role("button", name="Export", exact=True).click()
    return image.value.path().read_bytes()


def compare(clis, source, recipe, photos):
    inputs = {p.stem: p for p in source.iterdir() if p.suffix.lower() == ".dng"}
    for cli in clis:
        command = ["moonrun", cli] if cli.suffix == ".wasm" else [cli]
        with tempfile.TemporaryDirectory(dir=source.parent) as folder:
            result = subprocess.run([*command, "batch", source, folder, "--recipe", recipe],
                                    capture_output=True, text=True)
            if result.returncode:
                raise ValueError(result.stderr)
            if {p.name for p in Path(folder).iterdir()} != set(photos):
                raise ValueError(f"unexpected output files: {result.stdout}")
            for name, expected in photos.items():
                actual = (Path(folder) / name).read_bytes()
                if actual != expected:
                    raise ValueError(f"{cli.name} {name}: byte mismatch, CLI {len(actual)}, studio {len(expected)}")
                single = Path(folder) / ("single-" + name)
                subprocess.run([*command, "develop", inputs[Path(name).stem], single,
                                "--recipe", recipe], check=True)
                if single.read_bytes() != actual:
                    raise ValueError(f"{cli.name} {name}: develop --recipe differs from batch")
                print(f"{cli.name} {name}: {len(actual)} bytes identical in studio, batch and develop", flush=True)


def mobile(page, clis, source, recipe):
    # Reopen before the last format so the final recipe uses restored edits.
    for kind, suffix, bits in (("JPEG", "jpg", 8), ("PNG", "png", 16), ("PPM", "ppm", 8)):
        if kind == "PPM":
            page.reload()
        if kind != "PNG":
            page.locator("#file").set_input_files(source / "月光.DNG")
            ready(page)
        if kind == "JPEG":
            expose(page, "#adjust", .8)
        data = export(page, recipe, kind, bits)
        values = json.loads(recipe.read_bytes())
        if (not values["sampling"]["touch"] or abs(values["edits"]["exposure"] - .8) > .06
                or (values["format"], values["bits"], values["edge"]) != (suffix, bits, 1600)):
            raise ValueError(f"missing phone edits for {kind}")
        compare(clis, source, recipe, {f"月光.{suffix}": data})
        if kind == "JPEG":
            hdr = download(page, "JPEG", option="HDR").read_bytes()
            if b"hdrgm:GainMapMax" not in hdr:
                raise ValueError("studio HDR export has no gain map")
            for cli in clis:
                command = ["moonrun", cli] if cli.suffix == ".wasm" else [cli]
                target = source.parent / "hdr.jpg"
                subprocess.run([*command, "develop", source / "月光.DNG", target, "--recipe", recipe,
                                "--ultra-hdr", "--rgb-gain-map"], check=True)
                if target.read_bytes() != hdr:
                    raise ValueError(f"{cli.name}: HDR JPEG differs from studio")
                target.unlink()
                print(f"{cli.name}: {len(hdr)} HDR bytes identical in studio and develop", flush=True)


def desktop(page, clis, source, recipe):
    # Copy a color edit to a single-channel sensor. Batch must apply the
    # same restrictions as Paste, including white balance and chroma noise.
    photo, mono = source / "月光.DNG", source / "mono.dng"
    y, x = np.ogrid[:131, :63]
    write_linear(mono, ((y**2 + 3*x) % 227 * 173 + 1000).astype("u2"), {})
    page.locator("#file").set_input_files([photo, mono])
    ready(page)
    expose(page, "#adjust", .8)
    white = page.locator("#section-white")
    if not white.locator("input").first.is_visible():
        white.locator(".head").click()
    field = white.get_by_role("textbox", name="Temperature", exact=True)
    field.fill("6000")
    field.press("Enter")
    page.locator("#section-detail").get_by_role("button", name="Enhance", exact=True).click()
    page.locator("#copy").click()
    color = export(page, recipe, "JPEG")
    edits = json.loads(recipe.read_bytes())["edits"]
    if (edits["temperature"], edits["color_noise"], edits["sharpen"]) != (6000, 50, 40):
        raise ValueError("missing white balance or detail")
    page.locator(".frame").nth(1).click()
    expect(page.locator("#name")).to_have_text(mono.name)
    ready(page)
    page.locator("#paste").click()
    gray = download(page, "JPEG").read_bytes()
    compare(clis, source, recipe, {"月光.jpg": color, "mono.jpg": gray})

    page.reload()
    mono.unlink()
    page.locator("#file").set_input_files(photo)
    ready(page)
    page.get_by_role("button", name="Crop", exact=True).click()
    for action in ("1:1", "Mirror", "Done"):
        page.locator("#crop").get_by_role("button", name=action, exact=True).click()
    page.locator("#tabs").get_by_role("button", name="Local", exact=True).click()
    page.locator(".add").get_by_role("button", name="Radial", exact=True).click()
    # A crop hides the previous canvas until the new frame is ready.
    ready(page)
    area = page.locator("#base").bounding_box()
    center = (area["x"] + area["width"]/2, area["y"] + area["height"]/2)
    drag(page, center, (center[0] + area["width"]/4, center[1] + area["height"]/4))
    expose(page, "#masks", -1.7)
    cropped = export(page, recipe, "JPEG", quality=True)
    values = json.loads(recipe.read_bytes())
    edits = values["edits"]
    if (values["quality"] >= 90 or not edits["geometry"]["mirror"]
            or edits["geometry"]["width"] >= 1 or abs(edits["locals"][0]["exposure"] + 1.7) > .06):
        raise ValueError("missing JPEG quality, crop or local edit")
    compare(clis, source, recipe, {"月光.jpg": cropped})

    # A copy of the photograph starts without the edits kept by the browser.
    # The recipe brings them back.
    fresh = recipe.with_name("fresh.DNG")
    shutil.copyfile(photo, fresh)
    page.reload()
    page.locator("#file").set_input_files(fresh)
    ready(page)
    page.locator("#file").set_input_files(recipe)
    expect(page.locator("#notice")).to_contain_text("Recipe applied")
    ready(page)
    again = recipe.with_name("again.moondng.json")
    if export(page, again, "JPEG", quality=True) != cropped or json.loads(again.read_bytes()) != values:
        raise ValueError("a loaded recipe gives another photograph")
    page.keyboard.press("Escape")
    page.keyboard.press("Control+z")
    ready(page)
    export(page, again, "JPEG")
    if json.loads(again.read_bytes())["edits"]["geometry"]["width"] != 1:
        raise ValueError("undo keeps the crop of a loaded recipe")
    print("recipe loaded, exported again and undone", flush=True)


def check(run, args):
    with tempfile.TemporaryDirectory() as folder, sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=args.browser or shutil.which("google-chrome-stable"),
                                     args=["--disable-gpu", "--disable-background-networking"])
        source, edits = Path(folder) / "photos", Path(folder) / "edits.moondng.json"
        source.mkdir()
        shutil.copyfile(SAMPLE, source / "月光.DNG")
        errors = []
        page = open_page(browser, args.html, errors, mobile=run is mobile)
        edits.write_text("{}")
        page.locator("#file").set_input_files(edits)
        expect(page.locator("#notice")).to_contain_text("Open a photo first")
        run(page, [cli.resolve() for cli in args.cli], source, edits)
        browser.close()
        if errors:
            raise ValueError(errors)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--html", type=Path, required=True)
    parser.add_argument("--cli", type=Path, action="append", required=True,
                        help="built executable or .wasm, repeat to compare both with the same downloads")
    parser.add_argument("--browser")
    args = parser.parse_args()
    with ThreadPoolExecutor() as pool:
        list(pool.map(check, (mobile, desktop), (args, args)))


if __name__ == "__main__":
    main()
