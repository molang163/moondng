#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Drive the offline studio through its controls and decode the actual downloads."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image
from playwright.sync_api import expect, sync_playwright

ROOT = Path(__file__).resolve().parents[1]
SAMPLE = ROOT / "examples/7280.dng"


def open_page(browser, path, errors, *, mobile=False):
    size = (363, 690) if mobile else (1366, 836)
    ctx = browser.new_context(offline=True, locale="en-US", has_touch=mobile, is_mobile=mobile,
                              device_scale_factor=3.5 if mobile else 1,
                              viewport=dict(zip(("width", "height"), size)))
    page = ctx.new_page()
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.on("console", lambda e: errors.append(e.text) if e.type == "error" else None)
    page.on("request", lambda r: errors.append(r.url) if r.url.startswith(("http:", "https:")) else None)
    page.goto(path.resolve().as_uri())
    page.locator("html.started").wait_for()
    return page


def ready(page):
    page.locator("html.open:not(.waiting) #base:visible").wait_for()
    expect(page.locator("#export")).to_be_enabled()


def drag(page, start, end):
    page.mouse.move(*start)
    page.mouse.down()
    page.mouse.move(*end, steps=9)
    page.mouse.up()


def expose(page, panel, amount):
    track = page.locator(panel).get_by_role("slider", name="Exposure", exact=True)
    track.scroll_into_view_if_needed()
    box = track.bounding_box()
    y = box["y"] + box["height"] / 2
    center = box["x"] + 0.5 * box["width"]
    drag(page, (center, y), (center + amount / 10 * box["width"], y))
    value = float(track.get_attribute("aria-valuenow"))
    if abs(value - amount) > 0.06:
        raise ValueError(f"exposure did not follow the pointer: {value} vs {amount}")


def jpeg(page):
    page.locator("#export").click()
    with page.expect_download(timeout=60000) as dl:
        page.locator("#saver").get_by_role("button", name="Export", exact=True).click()
    with Image.open(dl.value.path()) as image:
        if image.format != "JPEG" or image.size != (1080, 1080):
            raise ValueError(f"wrong format or crop: {image.format} {image.size}")
        return np.array(image.convert("RGB"), dtype=np.int16)


def desktop(page):
    with page.expect_file_chooser() as chosen:
        page.locator("#choose").click()
    chosen.value.set_files(SAMPLE)
    ready(page)
    page.get_by_role("button", name="Crop", exact=True).click()
    page.locator("#crop").get_by_role("button", name="1:1", exact=True).click()
    page.locator("#crop").get_by_role("button", name="Done", exact=True).click()
    before = jpeg(page)
    expose(page, "#adjust", 0.8)
    brighter = jpeg(page)
    page.locator("#tabs").get_by_role("button", name="Local", exact=True).click()
    page.locator(".add").get_by_role("button", name="Radial", exact=True).click()
    area = page.locator("#base").bounding_box()
    middle = tuple(area[pos] + area[size] / 2 for pos, size in (("x", "width"), ("y", "height")))
    drag(page, middle, (middle[0] + area["width"] * .25, middle[1] + area["height"] * .25))
    expose(page, "#masks", -1.7)
    masked = jpeg(page)
    gain = (brighter - before).mean()
    center = (brighter - masked)[510:570, 510:570].mean()
    edge = np.abs(brighter[:100] - masked[:100]).max()
    if gain < 4 or center < 10 or edge > 1:
        raise ValueError(f"exported RGB change: exposure {gain:.1f}, radial {center:.1f}, outside {edge}")
    print(f"JPEG 1080x1080, exposure +{gain:.1f}, radial -{center:.1f}, outside max {edge}")
    page.locator("#reset").click()
    expect(page.locator("#about")).to_contain_text("1920 × 1080")
    page.locator("#undo").click()
    expect(page.locator("#about")).to_contain_text("1080 × 1080")
    page.reload()
    page.locator("#file").set_input_files(SAMPLE)
    ready(page)
    expect(page.locator("#about")).to_contain_text("1080 × 1080")
    if not np.array_equal(jpeg(page), masked):
        raise ValueError("edits changed when reopening the file")
    page.locator("#shortcuts").click()
    page.keyboard.press("c")
    page.keyboard.press("Escape")
    expect(page.locator("#adjust")).to_be_visible()
    page.locator("#home").click()
    expect(page.locator("#choose")).to_be_visible()
    expect(page.locator(".frame")).to_have_count(0)
    page.locator("#file").set_input_files({"name": "broken.dng", "mimeType": "image/x-adobe-dng",
                                           "buffer": b"II*\0"})
    expect(page.locator("#notice")).to_contain_text("broken.dng")
    expect(page.locator("#export")).to_be_disabled()
    expect(page.locator("#base")).to_be_hidden()
    page.locator("#file").set_input_files(SAMPLE)
    ready(page)
    expect(page.locator("#strip")).to_be_visible()
    expect(page.locator("#copy")).to_be_visible()
    if not np.array_equal(jpeg(page), masked):
        raise ValueError("edits changed after returning home and opening another file")
    page.context.close()


def swipe(cdp, start, end):
    def send(kind, points):
        cdp.send("Input.dispatchTouchEvent", {"type": kind, "touchPoints": [
            {"x": x, "y": y, "id": i + 1} for i, (x, y) in enumerate(points)]})
    send("touchStart", start)
    for k in range(1, 9):
        send("touchMove", [(x + (u - x) * k / 8, y + (v - y) * k / 8)
                           for (x, y), (u, v) in zip(start, end)])
    send("touchEnd", [])


def phone(page):
    page.locator(".sample").tap()
    ready(page)
    expect(page.locator("#strip")).to_be_hidden()
    expect(page.locator("#copy")).to_be_hidden()
    for button in page.locator("header button").all():
        expect(button).to_be_in_viewport(ratio=1)
    expect(page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)).to_be_in_viewport(ratio=1)
    cdp = page.context.new_cdp_session(page)
    temperature = page.locator("#adjust").get_by_role("slider", name="Temperature")
    temperature.scroll_into_view_if_needed()
    box = temperature.bounding_box()
    x, y = box["x"] + box["width"] / 4, box["y"] + box["height"] / 2
    original = temperature.get_attribute("aria-valuenow")
    # A tap while kinetic scrolling is still active stops the scroll.
    # Wait for the panel to settle before selecting the next tool.
    panel = page.locator("#adjust")
    top = panel.evaluate("panel => panel.scrollTop")
    panel.evaluate("""panel => {
        const top = panel.scrollTop;
        panel.addEventListener("scrollend", () => { panel.scrolled = panel.scrollTop - top > 25; });
    }""")
    swipe(cdp, [(x, y)], [(x + 2, y - 150)])
    expect(panel).to_have_js_property("scrolled", True)
    if panel.evaluate("panel => panel.scrollTop") - top < 25:
        raise ValueError("vertical drag over a slider did not scroll the panel")
    expect(temperature).to_have_attribute("aria-valuenow", original)
    page.locator("#tabs").get_by_role("button", name="Local", exact=True).tap()
    page.locator(".add").get_by_role("button", name="Radial", exact=True).tap()
    before = page.locator("#zoom").inner_text()
    # Start on the photo, clear of the floating zoom buttons.
    photo = page.locator("#base").bounding_box()
    y = photo["y"] + photo["height"] / 2
    x = photo["x"] + photo["width"] / 2
    swipe(cdp, [(x - 55, y), (x + 55, y)], [(x - 130, y), (x + 130, y)])
    expect(page.locator("#zoom")).not_to_have_text(before)
    expect(page.locator(".local")).to_have_count(0)
    expect(page.locator("#undo")).to_be_disabled()
    page.locator("#fit").tap()
    page.locator("#language").tap()
    expect(page.locator("#export")).to_have_text("导出")
    page.set_viewport_size({"width": 390, "height": 844})
    expect(page.locator("#fit")).to_be_in_viewport(ratio=1)
    page.set_viewport_size({"width": 667, "height": 375})
    page.evaluate("() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))")
    if page.locator("#base").bounding_box()["height"] <= 140:
        raise ValueError("landscape photo is too short")
    page.context.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--html", type=Path, help="test an existing standalone build")
    parser.add_argument("--browser", help="Chrome or Chromium executable")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as folder, sync_playwright() as pw:
        path = args.html or Path(folder) / "studio.html"
        if not args.html:
            subprocess.run([sys.executable, ROOT / "studio/build.py", path], check=True)
        errors = []
        browser = pw.chromium.launch(executable_path=args.browser or shutil.which("google-chrome-stable"),
                                     args=["--disable-gpu", "--disable-background-networking"])
        desktop(open_page(browser, path, errors))
        phone(open_page(browser, path, errors, mobile=True))
        browser.close()
        if errors:
            raise ValueError(f"offline studio made external requests or raised errors: {errors}")
        print(f"Chrome {browser.version}: offline editing, reopening and touch gestures passed")


if __name__ == "__main__":
    main()
