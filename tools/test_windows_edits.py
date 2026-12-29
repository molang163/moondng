#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Check actual JPEG downloads and undo histories on either side of the two studio fixes."""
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
        track.scroll_into_view_if_needed()
        box = track.bounding_box()
        y = box["y"] + box["height"] / 2
        page.mouse.move(box["x"] + .5 * box["width"], y)
        page.mouse.down()
        try:
            page.mouse.move(box["x"] + .7 * box["width"], y, steps=6)
            value = track.get_attribute("aria-valuenow")
            if abs(float(value) - 2) > .06:
                raise ValueError(f"unexpected exposure while dragging: {value}")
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
    cases = [(immediate, SAMPLE), (switch, "drag"), (switch, "add")]
    if not args.before:
        cases += [(immediate, MOBILE), (switch, "click")]
    failed = []
    with sync_playwright() as pw, getattr(pw, args.engine).launch(**browser_options(args)) as browser:
        print(f"Edits {args.channel or args.engine} {browser.version} {html.name}")
        for check, arg in cases:
            errors = []
            page = open_page(browser, html, errors)
            try:
                try:
                    check(page, arg)
                except Regression as exc:
                    if not args.before:
                        raise
                    print(f"Negative control {arg}: {exc}")
                else:
                    if args.before:
                        raise AssertionError(f"did not reproduce the old failure for {arg}")
                if errors:
                    raise ValueError(errors)
            except Exception:
                traceback.print_exc()
                failed.append(str(arg))
            finally:
                page.context.close()
    if failed:
        raise SystemExit(f"Failed edit checks: {failed}")


if __name__ == "__main__":
    main()
