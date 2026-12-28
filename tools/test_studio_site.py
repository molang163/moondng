#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Open a built studio at a project subpath, stop the server and use it offline."""
import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import re
import shutil
import tempfile
from threading import Event, Thread

from playwright.sync_api import expect, sync_playwright

from test_studio import SAMPLE, ready


def slow_start(browser, site):
    """Choose a photo before the program arrives, over a line that breaks twice."""
    asked, program = [], Event()

    class Handler(SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            name = self.path.split("?")[0].rsplit("/", 1)[1]
            asked.append(name)
            first = asked.count(name) == 1
            if name == "app.js" and first:
                self.close_connection = True
                return
            if name == "app.js":
                program.wait(20)
            self.broken = name == "engine.wasm" and first
            try:
                super().do_GET()
            except (ConnectionResetError, BrokenPipeError):
                self.close_connection = True

        def copyfile(self, source, output):
            if self.broken:
                output.write(source.read(128 * 1024))
                self.close_connection = True
            else:
                super().copyfile(source, output)

    handler = partial(Handler, directory=site)
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        page = browser.new_page(locale="zh-CN")
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        words = "[...document.querySelectorAll('#welcome, footer')].map(e => e.innerText).join()"
        try:
            page.goto(f"http://127.0.0.1:{server.server_port}/", wait_until="commit")
            expect(page.locator("#choose-label")).to_have_text("选择照片")
            before = page.evaluate(words)
            with page.expect_file_chooser() as chooser:
                page.locator("#choose").click()
            chooser.value.set_files(SAMPLE)
            expect(page.locator("#choose-wait")).to_be_visible()
            program.set()
            ready(page)
            expect(page.locator("#name")).to_have_text("20240229_191021.dng")
            page.locator("#home").click()
            if page.evaluate(words) != before:
                raise ValueError("the start page changed its words when the program arrived")
        finally:
            program.set()
            page.close()
            server.shutdown()
            thread.join()
    if errors or asked.count("app.js") < 2 or asked.count("engine.wasm") < 2:
        raise ValueError(f"unexpected recovery: {errors} {asked}")
    print("A photo chosen before the program arrived opened after two lost connections.")


def update(browser, site):
    """Publish another version. An idle page moves to it, an open photo stays."""
    class Handler(SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass

    with tempfile.TemporaryDirectory() as root:
        shutil.copytree(site, root, dirs_exist_ok=True, ignore=shutil.ignore_patterns("samples"))
        with ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=root)) as server:
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            url = f"http://127.0.0.1:{server.server_port}/"
            idle, busy = (browser.new_context(locale="zh-CN").new_page() for _ in range(2))
            try:
                for page in (idle, busy):
                    page.goto(url)
                    page.locator("html.started").wait_for()
                    page.evaluate("navigator.serviceWorker.ready.then(() => true)")
                for name, old, new in (("index.html", r" · v[\d.]+<", " · v99.0.0<"),
                                       ("sw.js", r'"[0-9a-f]{16}-"', '"ffffffffffffffff-"')):
                    path = Path(root) / name
                    text, count = re.subn(old, new, path.read_text(encoding="utf-8"))
                    if count != 1:
                        raise ValueError(f"no version in {name}")
                    path.write_text(text, encoding="utf-8")
                    later = path.stat().st_mtime + 60
                    os.utime(path, (later, later))
                for page in (busy, idle):
                    page.reload()
                    page.locator("html.started").wait_for()
                    if page is busy:
                        page.locator("#file").set_input_files(SAMPLE)
                        ready(page)
                expect(idle.locator("footer")).to_contain_text("v99.0.0", timeout=15000)
                busy.evaluate("""async () => {
                    while (!(await caches.keys()).every(key => key.includes("-ffff"))) await new Promise(r => setTimeout(r, 50));
                }""")
                expect(busy.locator("html")).to_have_class(re.compile("open"))
                busy.locator("#home").click()
                busy.locator("html.started").wait_for()
                busy.reload()
                expect(busy.locator("footer")).to_contain_text("v99.0.0")
            finally:
                idle.context.close()
                busy.context.close()
                server.shutdown()
                thread.join()
    print("A new version replaced an idle page and left an open photo alone.")


def check(browser, site, shots, *, mobile):
    requests, answers = [], []
    started, resume, disconnected = Event(), Event(), Event()

    class Handler(SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            requests.append(self.path)
            super().do_GET()

        def send_response(self, code, message=None):
            answers.append((self.path, int(code)))
            super().send_response(code, message)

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
            viewport = {"width": 363, "height": 690} if mobile else {"width": 1366, "height": 836}
            ctx = browser.new_context(viewport=viewport, locale="zh-CN", has_touch=mobile,
                                      is_mobile=mobile, device_scale_factor=3.5 if mobile else 1)
            page = ctx.new_page()
            errors = []
            page.on("pageerror", lambda e: errors.append(str(e)))
            page.on("console", lambda m: errors.append(m.text) if m.type == "error" else None)
            try:
                page.goto(f"http://127.0.0.1:{server.server_port}/moondng/")
                page.locator("html.started").wait_for()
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
                if answers.count(("/moondng/" + expected, 200)) != 1:
                    raise ValueError("the engine was sent twice on the first visit")
                if shots:
                    shots.mkdir(parents=True, exist_ok=True)
                    for width, height in [(320, 568), (363, 690), (1366, 836)]:
                        page.set_viewport_size(dict(width=width, height=height))
                        page.screenshot(path=shots / f"home-{width}.png", scale="css")
                    page.set_viewport_size(dict(width=363, height=690))
                if names and mobile:
                    sample = cards.first.get_attribute("data-sample") + ".dng"
                    # Small examples may fit in the socket buffer even if
                    # the client is gone. Exercise cancellation on the gallery.
                    cancel = (site / "samples" / sample).stat().st_size > 8 * 1024**2
                    if cancel:
                        cards.first.tap()
                        if not started.wait(5):
                            raise ValueError("sample download did not start")
                        cards.first.tap()
                        expect(page.locator(".sample.loading")).to_have_count(0)
                        resume.set()
                        if not disconnected.wait(5):
                            raise ValueError("download continued after cancelling the sample")
                    else:
                        resume.set()
                    cards.first.tap()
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
        ctx.set_offline(True)
        page.reload()
        page.locator("html.started").wait_for()
        if names and mobile:
            cards.first.tap()
            ready(page)
            expect(page.locator("#name")).to_have_text(sample)
            page.locator("#home").tap()
        page.locator("#file").set_input_files(SAMPLE)
        ready(page)
        expect(page.locator("#name")).to_have_text("20240229_191021.dng")
        ctx.close()
        if errors:
            raise ValueError(errors)
        print(f"{expected} installed with {len(names)} sample cards. Reload and local DNG passed offline.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("site", type=Path, help="site folder from studio/build.py")
    parser.add_argument("--browser")
    parser.add_argument("--shots", type=Path)
    args = parser.parse_args()
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=args.browser or shutil.which("google-chrome-stable"),
                                     args=["--disable-gpu", "--disable-background-networking"])
        try:
            slow_start(browser, args.site)
            update(browser, args.site)
            check(browser, args.site, args.shots, mobile=True)
            check(browser, args.site, None, mobile=False)
        finally:
            browser.close()


if __name__ == "__main__":
    main()
