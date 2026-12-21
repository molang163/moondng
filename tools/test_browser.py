#!/usr/bin/env python3
"""Exercise the local HTML with Playwright and compare downloads with the native CLI."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from playwright.sync_api import expect, sync_playwright

from build_demo import BUILD, ROOT
from verify_raw import read_samples, sample_file


def display_samples(element):
    # Decode a downloaded PNG in the browser's own color-managed image viewer.
    return element.evaluate("""async source => {
        if (source.decode) await source.decode();
        const canvas = document.createElement("canvas");
        canvas.width = source.naturalWidth || source.width;
        canvas.height = source.naturalHeight || source.height;
        const ctx = canvas.getContext("2d");
        ctx.drawImage(source, 0, 0);
        const pixels = ctx.getImageData(0, 0, canvas.width, canvas.height).data;
        const samples = [];
        for (let y = 40; y < canvas.height; y += 96) {
            for (let x = 40; x < canvas.width; x += 96) {
                const i = (y * canvas.width + x) * 4;
                samples.push(pixels[i], pixels[i + 1], pixels[i + 2]);
            }
        }
        return [canvas.width, canvas.height, samples];
    }""")


def exercise(page, cli, files, folder):
    def control(name):
        return page.locator("#" + name)

    def ready():
        expect(control("png")).to_be_enabled(timeout=45000)
        expect(control("photo")).to_be_visible()
        expect(control("status")).to_be_hidden()

    def export(kind, source, *options):
        expected = folder / ("native." + kind)
        command = "raw" if kind == "raw" else "develop"
        subprocess.run([cli, command, source, expected, *options], check=True)
        with page.expect_download(timeout=45000) as save:
            control(kind).click()
        actual = save.value.path()
        if actual.read_bytes() != expected.read_bytes():
            raise ValueError(f"browser {kind} does not match native {options}")
        if kind == "png":
            width, height, preview = display_samples(control("photo"))
            viewer = page.context.new_page()
            download = folder / "download.png"
            save.value.save_as(download)
            viewer.goto(download.as_uri())
            png_width, png_height, saved = display_samples(viewer.locator("img"))
            viewer.close()
            download.unlink()
            if (width, height) != (png_width, png_height) or not preview:
                raise ValueError("PNG and preview sizes differ")
            error = max(abs(p - s) for p, s in zip(preview, saved))
            if error > 1:
                raise ValueError(f"PNG and preview differ by up to {error} codes for {options}")
            print(f"{source.name} {options}: {len(saved) // 3} preview pixels, max RGB error {error}")
        expected.unlink()

    page.goto((BUILD / "moondng-example.html").as_uri())
    control("about").click()
    expect(control("licenses")).to_be_visible()
    control("licenses").get_by_role("button").click()
    expect(control("licenses")).to_be_hidden()
    control("sample").click()
    ready()
    expect(control("size")).to_have_text("2816 × 2112")
    control("photo").hover()
    expect(control("point")).to_contain_text(" · 原值 ")
    control("zoom").click()
    expect(control("zoom")).to_have_text("适应窗口")
    control("zoom").click()
    export("raw", files["5098"])
    export("png", files["5098"])

    control("tone").select_option("2")
    ready()
    export("png", files["5098"], "--tone", "linear")

    # A slider burst and quick stage changes must leave the latest edit on screen.
    for label in ("Bayer 灰度", "去马赛克", "白平衡"):
        page.get_by_text(label, exact=True).click()
    for ev in ("-1.0", "1.5", "0.5"):
        control("ev").fill(ev)
    control("tone").select_option("1")
    control("orientation").select_option("6")
    ready()
    expect(control("size")).to_have_text("2112 × 2816")
    export("png", files["5098"], "--stage", "balanced", "--tone", "clip",
           "--orientation", "6", "--exposure", "0.5")
    control("reset").click()
    ready()
    expect(control("ev")).to_have_value("0")
    expect(control("size")).to_have_text("2816 × 2112")

    page.set_viewport_size({"width": 390, "height": 844})
    control("viewport").drop({"files": files["2649"]})
    expect(control("status")).to_contain_text("compression 7", timeout=20000)
    expect(control("photo")).to_be_hidden()
    for name in ("raw", "png"):
        expect(control(name)).to_be_disabled()
    control("viewport").drop({"files": files["3864"]})
    ready()
    control("orientation").select_option("8")
    ready()
    expect(control("size")).to_have_text("2432 × 3248")
    export("png", files["3864"], "--orientation", "8")
    page.reload()
    expect(control("png")).to_be_disabled()
    page.goto((BUILD / "moondng.html").as_uri())
    expect(control("sample")).to_be_hidden()
    expect(control("credit")).to_be_hidden()
    with page.expect_file_chooser() as chooser:
        control("choose").click()
    chooser.value.set_files(files["5098"])
    ready()
    with page.expect_file_chooser() as chooser:
        control("open").click()
    chooser.value.set_files(files["5098"])
    ready()
    expect(control("model")).to_contain_text("PowerShot")
    if page.locator("body").evaluate("body => body.scrollWidth > innerWidth"):
        raise ValueError("page overflows a 390px viewport")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--browser", help="Chromium or Chrome executable")
    args = parser.parse_args()
    files = {s["id"]: sample_file(s, args.cache, False).resolve() for s in read_samples()
             if s["id"] in ("3864", "5098", "2649")}
    build = [sys.executable, ROOT / "tools/build_demo.py"]
    subprocess.run(build, check=True)
    subprocess.run([*build, "--sample-cache", args.cache], check=True)
    executable = args.browser or shutil.which("google-chrome-stable") or shutil.which("google-chrome")
    with sync_playwright() as p, tempfile.TemporaryDirectory() as folder:
        browser = p.chromium.launch(executable_path=executable)
        context = browser.new_context(viewport={"width": 1366, "height": 836}, offline=True)
        page = context.new_page()
        errors, remote = [], []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.on("request", lambda r: remote.append(r.url) if r.url.startswith(("http:", "https:")) else None)
        exercise(page, args.cli.resolve(), files, Path(folder))
        browser.close()
        if errors or remote:
            raise ValueError(f"page errors {errors}, network requests {remote}")
        print(f"Chromium {browser.version}: offline open, edit, probe, export and recovery passed")


if __name__ == "__main__":
    main()
