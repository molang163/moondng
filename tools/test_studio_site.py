#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Open a built studio at a project subpath, stop the server and use it offline."""
import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import tempfile
from threading import Event, Thread

from PIL import Image
from playwright.sync_api import expect, sync_playwright

from test_studio import SAMPLE, browser_arguments, browser_options, ready, viewport_options


def check(ctx, site, shots, *, mobile):
    requests = []
    errors = []
    started, resume, disconnected = Event(), Event(), Event()

    def open_site():
        page = ctx.new_page()
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.on("console", lambda m: errors.append(m.text) if m.type == "error" else None)
        page.goto(url)
        page.locator("html.started").wait_for()
        return page

    def select(control):
        if mobile:
            control.tap()
        else:
            control.click()

    class Handler(SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            requests.append(self.path)
            super().do_GET()

        def copyfile(self, source, output):
            if self.path.endswith(".dng") and not started.is_set():
                output.write(source.read(128 * 1024))
                started.set()
                resume.wait(8)
                try:
                    super().copyfile(source, output)
                except (ConnectionResetError, BrokenPipeError):
                    disconnected.set()
            else:
                super().copyfile(source, output)

    with tempfile.TemporaryDirectory() as root:
        (Path(root) / "moondng").symlink_to(site.resolve(), target_is_directory=True)
        handler = partial(Handler, directory=root)
        with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            url = f"http://127.0.0.1:{server.server_port}/moondng/"
            try:
                page = open_site()
                page.evaluate("""() => Promise.race([
                    navigator.serviceWorker.ready.then(() => true),
                    new Promise((_, fail) => setTimeout(() => fail(Error("no service worker")), 15000))
                ])""")
                page.reload()
                page.locator("html.started").wait_for()
                if not page.evaluate("!!navigator.serviceWorker.controller"):
                    raise ValueError("studio is not controlled after install")
                cards = page.locator(".sample")
                names = [f.stem for f in (site / "samples").glob("*.dng")]
                expect(cards).to_have_count(len(names))
                page.evaluate("Promise.all([...document.querySelectorAll('.sample img')].map(img => img.decode()))")
                if any(path.endswith(".dng") for path in requests):
                    raise ValueError("install fetched a full-size DNG")
                expected = "mobile.wasm" if mobile else "engine.wasm"
                fetched = {path for path in requests if path.endswith(".wasm")}
                if fetched != {"/moondng/" + expected}:
                    raise ValueError(f"expected only {expected}, got {fetched}")
                if shots:
                    shots.mkdir(parents=True, exist_ok=True)
                    for width, height in ([(320, 568), (363, 690)] if mobile else [(1366, 836)]):
                        page.set_viewport_size(dict(width=width, height=height))
                        page.screenshot(path=shots / f"home-{width}.png", scale="css")
                if names:
                    sample = cards.first.get_attribute("data-sample") + ".dng"
                    # Small examples may fit in the socket buffer even if
                    # the client is gone. Exercise cancellation on the gallery.
                    cancel = (site / "samples" / sample).stat().st_size > 8 * 1024**2
                    if cancel:
                        select(cards.first)
                        if not started.wait(5):
                            raise ValueError("sample download did not start")
                        select(cards.first)
                        expect(page.locator(".sample.loading")).to_have_count(0)
                        resume.set()
                        if not disconnected.wait(5):
                            raise ValueError("download continued after cancelling the sample")
                    else:
                        resume.set()
                    select(cards.first)
                    ready(page)
                    expect(page.locator("#name")).to_have_text(sample)
                    downloads = [path for path in requests if path.endswith(".dng")]
                    if downloads != ["/moondng/samples/" + sample] * (2 if cancel else 1):
                        raise ValueError(f"unexpected downloads: {downloads}")
            finally:
                resume.set()
                server.shutdown()
                thread.join()

        # There is no listener now. Neither the engine nor the selected
        # example should need another trip to the server.
        page.close()
        ctx.set_offline(True)
        page = open_site()
        if names:
            select(page.locator(".sample").first)
            ready(page)
            expect(page.locator("#name")).to_have_text(sample)
            select(page.locator("#home"))
        page.locator("#file").set_input_files(SAMPLE)
        ready(page)
        expect(page.locator("#name")).to_have_text("20240229_191021.dng")
        select(page.locator("#export"))
        with page.expect_download(timeout=60000) as event:
            select(page.locator("#saver").get_by_role("button", name="导出", exact=True))
        with Image.open(event.value.path()) as image:
            image.load()
            if image.format != "JPEG" or image.size != (1920, 1080):
                raise ValueError(f"unexpected offline export: {image.format} {image.size}")
        if errors:
            raise ValueError(errors)
        browser = ctx.browser
        print(f"{browser.browser_type.name} {browser.version}: {expected} installed with "
              f"{len(names)} sample cards. Reopen, local DNG and JPEG export passed offline.", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("site", type=Path, help="site folder from studio/build.py")
    browser_arguments(parser)
    parser.add_argument("--shots", type=Path)
    args = parser.parse_args()
    with sync_playwright() as pw:
        engine = getattr(pw, args.engine)
        # WebKit clears entries in a private tab's Cache Storage on reload.
        # Install each version in a clean, disk-backed browser profile.
        for mobile in (True, False):
            with tempfile.TemporaryDirectory() as profile:
                with engine.launch_persistent_context(profile, locale="zh-CN", **browser_options(args),
                                                      **viewport_options(args.engine, mobile)) as ctx:
                    check(ctx, args.site, args.shots, mobile=mobile)


if __name__ == "__main__":
    main()
