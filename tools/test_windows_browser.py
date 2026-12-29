#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Compare actual Windows browser downloads with the Windows native build."""
import argparse
from functools import partial
from hashlib import sha256
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
from threading import Thread
import traceback

from playwright.sync_api import expect, sync_playwright

from test_studio import SAMPLE, browser_arguments, browser_options, ready, viewport_options

BUILD = Path("_build")
NATIVE = Path("candidate/_build/native/release/build")
CLI = NATIVE / "cmd/moondng/moondng.exe"
REFERENCE = NATIVE / "tools/verify_recipe_hdr/verify_recipe_hdr.exe"
OUTPUT = BUILD / "exports"


def compare(left, right, *, diagnostic=False):
    a, b = left.read_bytes(), right.read_bytes()
    if not a or not b:
        raise ValueError(f"Empty output in {left} or {right}")
    print(f"{left}  {len(a)} B  {sha256(a).hexdigest()}  vs {right}", end="  ")
    if a != b:
        offset = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
        message = f"DIFFERENT at {offset}, reference {len(b)} B {sha256(b).hexdigest()}"
        print(message)
        if not diagnostic:
            raise ValueError(message)
    else:
        print("IDENTICAL")


def export(page, directory):
    field = page.locator("#adjust").get_by_role("textbox", name="Exposure", exact=True)
    field.fill("0.8")
    field.press("Enter")
    track = page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)
    expect(track).to_have_attribute("aria-valuenow", "0.8")
    ready(page)
    box = page.locator("#saver")

    def button(name):
        return box.get_by_role("button", name=name, exact=True)

    for name, options in (("standard.jpg", ("JPEG", "Standard")), ("hdr.jpg", ("JPEG", "HDR")),
                          ("edited.dng", ("DNG", "Lossless", "Include"))):
        page.locator("#export").click()
        for option in options:
            button(option).click()
        if name == "standard.jpg":
            with page.expect_download() as recipe:
                button("Save recipe").click()
            recipe.value.save_as(directory / "recipe.json")
            data = json.loads((directory / "recipe.json").read_bytes())
            if (data["edits"]["exposure"], data["format"], data["quality"], data["edge"]) != (.8, "jpg", 92, 0):
                raise ValueError(data)
            print("Saved full-size +0.8 EV recipe", data["sampling"])
        else:
            expect(button("Save recipe")).to_be_hidden()
        with page.expect_download(timeout=180000) as download:
            button("Export").click()
        download.value.save_as(directory / name)
        print(f"Downloaded {download.value.suggested_filename} to {directory / name}")
        expect(page.locator("#notice")).to_contain_text(download.value.suggested_filename)
        expect(box).to_be_hidden()
    if b"hdrgm:GainMapMax" not in (directory / "hdr.jpg").read_bytes():
        raise ValueError("Missing gain map in the HDR download")


def verify(src, directory):
    recipe = directory / "recipe.json"
    for command, name in (("develop", "standard.jpg"), ("convert", "edited.dng")):
        output = directory / ("cli-" + name)
        subprocess.run([CLI, command, src, output, "--recipe", recipe], check=True)
        compare(directory / name, output)
    # The release CLI only applies recipes to SDR. Keep both direct CLI checks
    # visible, independently of the full, recipe-aware library comparison.
    target = directory / "cli-recipe-hdr.jpg"
    result = subprocess.run([CLI, "develop", src, target, "--recipe", recipe, "--ultra-hdr"],
                            capture_output=True, text=True)
    if result.returncode != 2 or "without other options" not in result.stderr or target.exists():
        raise ValueError(result)
    print(f"CLI --recipe + --ultra-hdr: exit {result.returncode}, {result.stderr.splitlines()[0]}")
    direct = directory / "cli-hdr.jpg"
    subprocess.run([CLI, "develop", src, direct, "--ultra-hdr", "--rgb-gain-map", "--quality", "92",
                    "--exposure", "0.8", "--algorithm", "ahd"], check=True)
    print("Direct CLI flags (no studio recipe), diagnostic only")
    compare(directory / "hdr.jpg", direct, diagnostic=True)
    native = directory / "library-hdr.jpg"
    subprocess.run([REFERENCE, src, recipe, native], check=True)
    print("Native library with the exact saved studio recipe and RGB HDR")
    compare(directory / "hdr.jpg", native)


def exercise(browser, url, label, number, offline):
    directory = OUTPUT / label / number
    directory.mkdir(parents=True)
    src = SAMPLE if number == "7280" else BUILD / "site/samples/1043.dng"
    print(f"{label} #{number} {url}, source SHA-256 {sha256(src.read_bytes()).hexdigest()}")
    errors = []
    with browser.new_context(offline=offline, locale="en-US", **viewport_options(browser.browser_type.name, False)) as ctx:
        ctx.set_default_timeout(90000)
        page = ctx.new_page()
        page.on("pageerror", lambda e: errors.append(str(e)))
        if offline:
            ctx.on("request", lambda r: errors.append(r.url) if r.url.startswith(("http:", "https:")) else None)
        try:
            page.goto(url)
            page.locator("html.started").wait_for()
            print(browser.version, page.evaluate("navigator.userAgent"))
            if offline and (not page.url.startswith("file:") or page.evaluate("navigator.onLine")):
                raise ValueError("Expected an offline local file")
            if number == "7280" and not offline:
                with page.expect_file_chooser() as chooser:
                    page.locator("#choose").click()
                chooser.value.set_files(src)
            else:
                page.locator(f'button.sample[data-sample="{number}"]').click()
            ready(page)
            print("Opened", page.locator("#name").inner_text())
            export(page, directory)
            if errors or (offline and page.evaluate("navigator.onLine")):
                raise ValueError(f"Unexpected browser activity: {errors}")
            if offline:
                print("Offline from file navigation through all downloads, no HTTP(S) requests.")
        except Exception:
            print("Page errors and unexpected requests", errors)
            page.screenshot(path=directory / "failure.png", timeout=10000)
            raise
    verify(src, directory)


def cross_check():
    for number in ("7280", "1043"):
        labels = ["chrome", "firefox"]
        if number == "7280":
            labels.append("offline")
        for label in labels:
            for name in ("standard.jpg", "hdr.jpg", "edited.dng"):
                compare(OUTPUT / label / number / name, OUTPUT / "msedge" / number / name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    browser_arguments(parser)
    parser.add_argument("--offline", action="store_true")
    parser.add_argument("--cross-check", action="store_true")
    args = parser.parse_args()
    if args.cross_check:
        cross_check()
        return
    label = args.channel or args.engine
    with sync_playwright() as pw, getattr(pw, args.engine).launch(**browser_options(args)) as browser:
        if args.offline:
            with tempfile.TemporaryDirectory() as root:
                path = Path(root) / "相片 冬天" / "moondng-example.html"
                path.parent.mkdir()
                shutil.copyfile(BUILD / "assets" / path.name, path)
                print("Offline path", path)
                exercise(browser, path.as_uri(), "offline", "7280", True)
            return
        handler = partial(SimpleHTTPRequestHandler, directory=BUILD / "site")
        with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            failed = []
            try:
                for number in ("7280", "1043"):
                    try:
                        exercise(browser, f"http://127.0.0.1:{server.server_port}/", label, number, False)
                    except Exception:
                        traceback.print_exc()
                        failed.append(number)
            finally:
                server.shutdown()
                thread.join()
            if failed:
                raise ValueError(f"{label} failed: {failed}")


if __name__ == "__main__":
    main()
