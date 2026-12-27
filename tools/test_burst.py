#!/usr/bin/env python3
"""Test _build/burst.html offline against a CLI PNG. Requires Python Playwright with Locator.drop."""
import argparse
from pathlib import Path
import shutil
import tempfile
import time

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]


def renderer_peak(browser):
    # Linux records the high-water mark, including the renderer's worker threads.
    session = browser.new_browser_cdp_session()
    processes = session.send("SystemInfo.getProcessInfo")["processInfo"]
    session.detach()
    peak = 0
    for process in processes:
        if process["type"] != "renderer":
            continue
        try:
            status = Path(f"/proc/{process['id']}/status").read_text()
        except OSError:
            continue
        for line in status.splitlines():
            if line.startswith("VmHWM:"):
                peak = max(peak, int(line.split()[1]))
    return f"{peak / 1024:.1f} MiB" if peak else "unavailable"


def edit_download(browser, studio, dng):
    # Reuse the studio's real controls. Measuring the burst renderer is
    # complete before opening a second page with its own editing workers.
    from PIL import Image, ImageStat
    from test_studio import download, expose, open_page, ready

    def exported(page):
        with Image.open(download(page, "PNG", 8)) as image:
            assert image.format == "PNG" and image.mode == "RGB"
            return image.size, sum(ImageStat.Stat(image).mean) / 3

    errors = []
    page = open_page(browser, studio, errors)
    with page.expect_file_chooser() as chosen:
        page.locator("#choose").click()
    chosen.value.set_files(dng)
    ready(page)
    size, before = exported(page)
    expose(page, "#adjust", 0.8)
    edited_size, after = exported(page)
    if size != edited_size or after <= before:
        raise ValueError(f"unexpected +0.8 EV export: {size} {before} -> {edited_size} {after}")
    print(f"studio: {size[0]}x{size[1]} PNG, mean RGB {before:.2f} -> {after:.2f} at +0.8 EV", flush=True)
    assert not errors, errors
    page.context.close()


def exercise(browser, args, mobile, dng=None):
    mode = "mobile" if mobile else "desktop"
    viewport = {"width": 360, "height": 780} if mobile else {"width": 1366, "height": 836}
    context = browser.new_context(viewport=viewport, is_mobile=mobile, has_touch=mobile, offline=True)
    page = context.new_page()
    errors, workers = [], []
    page.on("pageerror", lambda error: errors.append(str(error)))
    page.on("request", lambda req: errors.append(req.url) if req.url.startswith("http") else None)
    page.on("worker", lambda worker: workers.append(worker.url))
    page.goto(args.html.resolve().as_uri())
    pick, go = page.locator("#pick"), page.locator("#go")
    reference, status = page.locator("#reference"), page.locator("#status")
    save, raw, preview = page.locator("#save"), page.locator("#raw"), page.locator("#preview")

    def snapshot(step):
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), "horizontal overflow"
        if args.screenshots:
            args.screenshots.mkdir(parents=True, exist_ok=True)
            page.screenshot(path=args.screenshots / f"{mode}-{step}.png", full_page=True)

    snapshot("empty")
    page.locator("summary").click()
    assert "Apache License" in page.locator("pre").inner_text()
    page.locator("summary").click()
    bad = {"name": "broken.dng", "mimeType": "image/x-adobe-dng", "buffer": b"broken"}
    for count in (2, 16):
        pick.drop({"files": [bad] * count})
        assert go.is_disabled() and "3–15" in status.inner_text()
    pick.drop({"files": [bad] * 3})
    go.click()
    page.locator("#status.error").wait_for()
    assert bad["name"] in status.inner_text() and save.is_hidden(), status.inner_text()
    snapshot("error")

    with page.expect_file_chooser() as picker:
        pick.tap() if mobile else pick.click()
    picker.value.set_files(args.photos)
    assert reference.input_value() == "-1" and reference.locator("option").count() == len(args.photos) + 1
    reference.select_option("1")
    go.click()
    page.keyboard.press("Enter")
    assert "已取消" in status.inner_text() and reference.is_enabled(), status.inner_text()
    assert save.is_hidden() and raw.is_hidden() and preview.is_hidden()

    reference.select_option(str(args.reference))
    snapshot("selected")
    workers.clear()
    started = time.monotonic()
    go.tap() if mobile else go.click()
    page.locator("#status.error, #save:not([hidden])").wait_for(timeout=240_000)
    elapsed = time.monotonic() - started
    assert save.is_visible(), status.inner_text()
    if args.reference >= 0:
        assert f"第 {args.reference + 1} 张" in status.inner_text()
    preview.evaluate("img => img.decode()")
    assert preview.is_visible() and preview.evaluate("img => img.naturalWidth > 0")
    with page.expect_download() as event:
        save.tap() if mobile else save.click()
    download = event.value
    assert download.suggested_filename == "burst.png"
    if download.path().read_bytes() != args.expected.read_bytes():
        raise ValueError(f"{mode} PNG differs from {args.expected}")
    if args.expected_dng or dng:
        assert raw.is_visible(), status.inner_text()
        with page.expect_download() as event:
            raw.tap() if mobile else raw.click()
        download = event.value
        assert download.suggested_filename == "burst.dng"
        if args.expected_dng:
            if download.path().read_bytes() != args.expected_dng.read_bytes():
                raise ValueError(f"{mode} DNG differs from {args.expected_dng}")
            print(f"{mode}: DNG matches {args.expected_dng}", flush=True)
        if dng:
            download.save_as(dng)
    print(f"{mode}: {len(workers)} worker(s), {elapsed:.2f} s, peak renderer RSS {renderer_peak(browser)}, "
          f"{status.inner_text()} PNG matches {args.expected}", flush=True)
    snapshot("done")
    pick.drop({"files": [bad] * 3})
    assert save.is_hidden() and raw.is_hidden() and preview.is_hidden() and reference.input_value() == "-1"
    page.reload()
    assert go.is_disabled() and save.is_hidden() and preview.is_hidden()
    assert not errors, errors
    context.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--html", type=Path, default=ROOT / "_build/burst.html")
    parser.add_argument("--browser", default=shutil.which("google-chrome-stable") or shutil.which("google-chrome"))
    parser.add_argument("--screenshots", type=Path)
    parser.add_argument("--reference", type=int, default=-1, help="zero-based index, or -1 for automatic")
    parser.add_argument("--expected", type=Path, required=True, help="PNG produced by the CLI for the same inputs")
    parser.add_argument("--expected-dng", type=Path, help="also compare the DNG download to the CLI")
    parser.add_argument("--studio", type=Path, help="open the downloaded DNG in this offline studio and export an edit")
    parser.add_argument("photos", type=Path, nargs="+")
    args = parser.parse_args()
    if not 3 <= len(args.photos) <= 15 or not -1 <= args.reference < len(args.photos):
        parser.error("provide 3–15 input frames and a valid reference")
    with sync_playwright() as p, tempfile.TemporaryDirectory() as tmp:
        browser = p.chromium.launch(executable_path=args.browser, args=["--disable-gpu"])
        dng = Path(tmp) / "burst.dng" if args.studio else None
        exercise(browser, args, False, dng)
        exercise(browser, args, True)
        if dng:
            edit_download(browser, args.studio, dng)
        browser.close()


if __name__ == "__main__":
    main()
