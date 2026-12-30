#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Try the long-press image helper on real, offline mobile studio exports."""
import argparse
from hashlib import sha256
from pathlib import Path

from playwright.sync_api import expect

from test_studio import (SAMPLE, browser_arguments, browser_options, download, expose,
                         open_page, ready, sync_playwright)


def check(page, script):
    page.add_script_tag(path=script)
    assert page.evaluate("""() => [
        embeddedBrowserHint("iPhone Mobile/15E148 MicroMessenger/8.0.1"),
        embeddedBrowserHint("Linux; Android 15; wv) Chrome/124 MicroMessenger/8.0.1"),
        embeddedBrowserHint("Linux; Android 15; wv) Chrome/124 Mobile Safari/537.36"),
        embeddedBrowserHint("Linux; Android 15) Chrome/124 Mobile Safari/537.36"),
        embeddedBrowserHint("iPhone AppleWebKit/605.1.15 Mobile/15E148"),
        embeddedBrowserHint("iPhone Version/26.2 Mobile/15E148 Safari/604.1")
    ]""") == ["wechat", "wechat", "android-webview", "", "", ""]

    with page.expect_file_chooser() as picker:
        page.locator("#choose").tap()
    picker.value.set_files(SAMPLE)
    ready(page)
    expose(page, "#adjust", .8)
    # Observe the Files handed to the browser without changing the download.
    page.evaluate("""() => {
        const create = URL.createObjectURL, revoke = URL.revokeObjectURL;
        window.revoked = [];
        URL.createObjectURL = file => {
            const href = create.call(URL, file);
            if (file instanceof File) window.latest = {file, href};
            return href;
        };
        URL.revokeObjectURL = href => { revoked.push(href); revoke.call(URL, href); };
    }""")
    for fmt, option in [("JPEG", "Standard"), ("JPEG", "HDR"), ("PNG", None)]:
        result = download(page, fmt, option=option).read_bytes()
        if option == "HDR":
            assert b"hdrgm:GainMapMax" in result
        digest = page.evaluate("""async () => {
            const {file, href} = latest;
            const view = createSaveImage(file);
            if (latest.file !== file || latest.href !== view.image.src || href === view.image.src)
                throw Error("expected a separate URL for the same File");
            window.original = href;
            window.view = view;
            document.body.append(view.image);
            await view.image.decode();
            if (!view.image.dispatchEvent(new MouseEvent("contextmenu", {bubbles:true, cancelable:true})))
                throw Error("the studio canceled the image menu");
            const sha = await crypto.subtle.digest("SHA-256", await file.arrayBuffer());
            return Array.from(new Uint8Array(sha), n => n.toString(16).padStart(2,"0")).join("");
        }""")
        assert digest == sha256(result).hexdigest()
        page.wait_for_timeout(5700)  # The studio releases its own download URL at 5 seconds.
        assert page.evaluate("""async () => {
            const url = view.image.src;
            if (!revoked.includes(original) || revoked.includes(url)) return false;
            const fresh = new Image();
            fresh.src = url;
            await fresh.decode();
            view.close();
            view.close();
            return !view.image.isConnected && !view.image.hasAttribute("src") &&
                revoked.filter(href => href === url).length === 1 &&
                fresh.naturalWidth === 1920 && fresh.naturalHeight === 1080;
        }"""), fmt
        print(option or fmt, digest, "still readable after download URL expiry, then released")

    for fmt in ["DNG", "PPM", "Data"]:
        result = download(page, fmt)
        assert page.evaluate("latest.file.size") == result.stat().st_size
        assert page.evaluate("createSaveImage(latest.file) === null"), fmt
    assert page.evaluate("""() => [null, new File([], "empty.jpg", {type:"image/jpeg"}),
        new File(["{}"], "recipe.json", {type:"application/json"})]
        .every(f => createSaveImage(f) === null)""")
    page.evaluate("""() => {
        const bad = new File(["incomplete"], "bad.jpg", {type: "image/jpeg"});
        window.failed = createSaveImage(bad).image;
        window.brokenUrl = failed.src;
        document.body.append(failed);
    }""")
    expect(page.locator('img[alt="bad.jpg"]')).to_have_count(0)
    assert page.evaluate("revoked.includes(brokenUrl) && !failed.isConnected")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--html", type=Path, required=True)
    browser_arguments(parser)
    args = parser.parse_args()
    errors = []
    with sync_playwright() as pw:
        browser = getattr(pw, args.engine).launch(**browser_options(args))
        try:
            check(open_page(browser, args.html, errors, mobile=True),
                  Path(__file__).resolve().parents[1] / "studio/phone-save.js")
        finally:
            browser.close()
    if errors:
        raise ValueError(errors)
    print(args.engine, "passed")


if __name__ == "__main__":
    main()
