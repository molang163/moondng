#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Check actual JPEG downloads, undo histories and the clipped gray chart on Windows."""
import argparse
from hashlib import sha256
from pathlib import Path
import re
import traceback

from playwright.sync_api import expect, sync_playwright

from test_studio import SAMPLE, browser_arguments, browser_options, download, open_page, ready

BUILD = Path("_build").resolve()
MOBILE = BUILD / "site/samples/1043.dng"


class Regression(AssertionError):
    """An observed edit was lost or applied to the wrong photograph."""


def immediate(page, photo):
    page.locator("#file").set_input_files(photo)
    ready(page)
    button = page.locator(".presets button:has(canvas)")
    action = "Camera"
    if not button.is_visible():
        action = "Auto"
        button = page.locator("#section-light").get_by_role("button", name=action, exact=True)
    expect(button).to_be_enabled()
    expect(page.locator("#undo")).to_be_disabled()
    # Run all three clicks in one event turn. No worker reply can slip in between.
    with page.expect_download(timeout=120000) as first:
        button.evaluate("""button => {
            button.click();
            document.querySelector("#export").click();
            document.querySelector("#saver .primary").click();
        }""")
    expect(page.locator("#saver")).to_be_hidden()
    a = first.value.path().read_bytes()
    b = download(page).read_bytes()
    if not all(data.startswith(b"\xff\xd8") and data.endswith(b"\xff\xd9") for data in (a, b)):
        raise ValueError("expected two complete JPEGs")
    print(f"{photo.stem} {action} first={len(a)}:{sha256(a).hexdigest()} second={len(b)}:{sha256(b).hexdigest()}")
    if a != b:
        raise Regression("first and second downloads differ")
    undo = page.locator("#undo")
    if not undo.is_enabled():
        raise Regression(f"neither download applied {action}")
    if action == "Camera":
        expect(button).to_have_attribute("aria-pressed", "true")
    undo.click()
    original = download(page).read_bytes()
    if original == a:
        raise Regression(f"undoing {action} did not change the download")
    print(f"{photo.stem} {action} identical, undo={len(original)}:{sha256(original).hexdigest()}")


def quality(page):
    page.locator("#file").set_input_files(MOBILE)
    ready(page)
    camera = page.locator(".presets button:has(canvas)")
    expect(camera).to_be_visible()
    # Defer the first Camera request until the mouse has moved the slider.
    # The real worker still produces the reply, after we confirm the export.
    camera.evaluate("""button => {
        const post = Worker.prototype.postMessage;
        Worker.prototype.postMessage = function(...args) {
            if (args[0].kind !== "cameraLook") return post.apply(this, args);
            Worker.prototype.postMessage = post;
            window.sendLook = () => post.apply(this, args);
        };
        button.click();
        document.querySelector("#export").click();
    }""")
    slider = page.locator("#saver").get_by_role("slider", name="Quality", exact=True)
    expect(slider).to_have_attribute("aria-valuenow", "92")
    box = slider.bounding_box()
    y = box["y"] + box["height"] / 2
    page.mouse.move(box["x"] + .8 * box["width"], y)
    page.mouse.down()
    page.mouse.move(box["x"] + .5 * box["width"], y, steps=6)
    page.mouse.up()
    expect(slider).to_have_attribute("aria-valuenow", "80")
    expect(camera).to_have_class(re.compile(r"\bbusy\b"))
    with page.expect_download(timeout=120000) as first:
        page.locator("#saver .primary").evaluate("b => { window.sendLook(); b.click() }")
    expect(page.locator("#saver")).to_be_hidden()
    a = first.value.path().read_bytes()
    applied = camera.get_attribute("aria-pressed") == "true"
    # Use a known applied look for the reference even if the first click was lost.
    if not applied:
        camera.click()
    expect(camera).to_have_attribute("aria-pressed", "true", timeout=30000)
    expect(page.locator("#undo")).to_be_enabled()
    page.locator("#export").click()
    expect(slider).to_have_attribute("aria-valuenow", "80")
    with page.expect_download(timeout=120000) as second:
        page.locator("#saver .primary").click()
    b = second.value.path().read_bytes()
    print(f"1043 Camera 92->80 pending applied={applied} first={sha256(a).hexdigest()} stable={sha256(b).hexdigest()}")
    if not all(data.startswith(b"\xff\xd8") and data.endswith(b"\xff\xd9") for data in (a, b)):
        raise ValueError("expected JPEG downloads")
    if not applied or a != b:
        raise Regression("changing JPEG quality lost the pending Camera adjustment")


def start_drag(page, track):
    track.scroll_into_view_if_needed()
    box = track.bounding_box()
    y = box["y"] + box["height"] / 2
    page.mouse.move(box["x"] + .5 * box["width"], y)
    page.mouse.down()
    page.mouse.move(box["x"] + .7 * box["width"], y, steps=6)
    value = track.get_attribute("aria-valuenow")
    if abs(float(value) - 2) > .06:
        raise ValueError(f"unexpected exposure while dragging: {value}")
    return value, box, y


def held_export(page):
    picker = page.locator("#file")
    picker.set_input_files(SAMPLE)
    ready(page)
    track = page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)
    undo = page.locator("#undo")
    # Undo writes to local storage. Repeat the gesture so it cannot hide a missing save.
    for test in ("undo", "reload"):
        expect(track).to_have_attribute("aria-valuenow", "0")
        value, _, _ = start_drag(page, track)
        try:
            page.keyboard.press("Control+e")
            with page.expect_download(timeout=120000) as dl:
                page.locator("#saver .primary").press("Enter")
            image = dl.value.path().read_bytes()
            expect(page.locator("#saver")).to_be_hidden()
        finally:
            page.mouse.up()
        if not image.startswith(b"\xff\xd8") or not image.endswith(b"\xff\xd9"):
            raise ValueError("expected a complete JPEG before releasing the mouse")
        expect(track).to_have_attribute("aria-valuenow", value)
        print(f"7280 held Ctrl+E {test} exposure={value} undo={undo.is_enabled()} sha256={sha256(image).hexdigest()}")
        if test == "undo" and undo.is_enabled():
            undo.click()
            expect(track).to_have_attribute("aria-valuenow", "0")
            expect(undo).to_be_disabled()
            continue
        page.reload()
        page.locator("html.started").wait_for()
        picker.set_input_files(SAMPLE)
        ready(page)
        restored = track.get_attribute("aria-valuenow")
        print(f"7280 held Ctrl+E restored={restored}")
        if test != "reload" or restored != value:
            raise Regression("export before mouseup lost undo or the saved exposure")
        if download(page).read_bytes() != image:
            raise Regression("reloaded export differs from the one made while dragging")


def clipped(page):
    page.locator("#language").click()
    page.locator("#file").set_input_files(BUILD / "4169.dng")
    ready(page)
    page.locator("#tabs button").first.click()
    panel = page.locator("#section-white")
    sliders = [panel.get_by_role("slider", name=name, exact=True) for name in ("色温", "色调")]
    before = [s.get_attribute("aria-valuenow") for s in sliders]
    panel.get_by_role("button", name="吸管取灰").click()
    box = page.locator("#base").bounding_box()
    page.mouse.click(box["x"] + 932 / 4056 * box["width"], box["y"] + 2284 / 3040 * box["height"])
    notice = page.locator("#notice")
    expect(notice).to_contain_text("这里没法当作灰色")
    expect(notice).not_to_have_text(re.compile("[A-Za-z]"))
    for slider, value in zip(sliders, before):
        expect(slider).to_have_attribute("aria-valuenow", value)
    expect(page.locator("#undo")).to_be_disabled()
    print(f"4169 clipped (932,2284) white balance unchanged {before} {notice.inner_text()}")


def switch(page, mode):
    picker = page.locator("#file")
    picker.set_input_files(SAMPLE if mode == "add" else [SAMPLE, MOBILE])
    ready(page)
    frames = page.locator("#strip .frame")
    track = page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)
    undo = page.locator("#undo")
    active = re.compile(r"\bon\b")
    expect(frames.first).to_have_class(active)
    expect(track).to_have_attribute("aria-valuenow", "0")
    expect(undo).to_be_disabled()
    if mode == "drag":
        value, box, y = start_drag(page, track)
        try:
            page.keyboard.press("PageDown")
            ready(page)
            page.mouse.move(box["x"] + .78 * box["width"], y)
        finally:
            page.mouse.up()
    else:
        value = "1.9"
        field = page.locator("#adjust input[aria-label=Exposure]")
        field.fill(value)
        expect(field).to_be_focused()
        expect(field).to_have_value(value)
        if mode == "add":
            # Like a drop, opening the other photograph does not first blur the field.
            picker.set_input_files(MOBILE)
        else:
            frames.last.click()
        ready(page)
    expect(frames).to_have_count(2)
    expect(frames.last).to_have_class(active)
    second = (track.get_attribute("aria-valuenow"), undo.is_enabled())
    frames.first.click()
    ready(page)
    expect(frames.first).to_have_class(active)
    first = (track.get_attribute("aria-valuenow"), undo.is_enabled())
    print(f"{mode} entered={value} exposure/undo first={first} second={second}")
    if first != (value, True) or second != ("0", False):
        raise Regression(f"{mode} changed the wrong photo or lost the edit")
    undo.click()
    expect(track).to_have_attribute("aria-valuenow", "0")
    expect(undo).to_be_disabled()
    expect(page.locator("#redo")).to_be_enabled()
    frames.last.click()
    ready(page)
    expect(track).to_have_attribute("aria-valuenow", "0")
    expect(undo).to_be_disabled()
    print(f"{mode} undo OK, both exposures zero")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    browser_arguments(parser)
    parser.add_argument("--before", action="store_true", help="require the original bugs to reproduce")
    args = parser.parse_args()
    html = BUILD / ("before.html" if args.before else "assets/moondng.html")
    cases = {"auto": (immediate, SAMPLE), "camera": (immediate, MOBILE),
             "drag": (switch, "drag"), "add": (switch, "add"), "click": (switch, "click"),
             "quality": (quality,), "held": (held_export,), "gray": (clipped,)}
    failed = []
    with sync_playwright() as pw, getattr(pw, args.engine).launch(**browser_options(args)) as browser:
        print(f"Edits {args.channel or args.engine} {browser.version} {html.name}")
        for name, (check, *params) in cases.items():
            errors = []
            page = open_page(browser, html, errors)
            try:
                try:
                    check(page, *params)
                except Regression as exc:
                    if not args.before:
                        raise
                    print(f"Negative control {name}: {exc}")
                else:
                    if args.before and args.channel == "msedge" and name in ("auto", "drag", "add"):
                        raise AssertionError(f"did not reproduce the old failure for {name}")
                    print(f"PASS {name}")
                if errors:
                    raise ValueError(errors)
            except Exception:
                traceback.print_exc()
                failed.append(name)
            finally:
                page.context.close()
    if failed:
        raise SystemExit(f"Failed edit checks: {failed}")


if __name__ == "__main__":
    main()
