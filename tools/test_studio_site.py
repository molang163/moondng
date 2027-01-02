#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Open a built studio at a project subpath, stop the server and use it offline."""
import argparse
from functools import partial
from hashlib import sha256
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import re
import shutil
import tempfile
from threading import Event, Thread

from PIL import Image
from playwright.sync_api import Locator, expect, sync_playwright

from test_studio import SAMPLE, browser_arguments, browser_options, ready, viewport_options


def slow_start(ctx, site):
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
        page = ctx.new_page()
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


def lost_line(ctx, site):
    """Lose the connection in the middle of an example. Only the rest is asked for again."""
    stalled, asked = Event(), []
    step = 3 * 1024**2

    class Handler(SimpleHTTPRequestHandler):
        protocol_version = "HTTP/1.1"  # Browsers keep no partial copy from 1.0.

        def log_message(self, *args):
            pass

        def do_GET(self):
            if not self.path.endswith(".dng"):
                super().do_GET()
                return
            data = (site / self.path.lstrip("/")).read_bytes()
            asked.append(self.headers["Range"])
            start = int(asked[-1][6:-1]) if asked[-1] else 0
            turn, small = len(asked), len(data) < step
            # The small one is replaced on the server after the first break.
            if small and turn == 1:
                data = data[:-1000]
            # The servers behind one address don't agree on the time of a file, so
            # a browser that checks its own partial copy would get all of it again.
            if self.headers["If-Range"]:
                start = 0
            self.send_response(206 if start else 200)
            self.send_header("ETag", f'"{turn}"')
            self.send_header("Cache-Control", "max-age=600")
            self.send_header("Content-Length", str(len(data) - start))
            if start:
                self.send_header("Content-Range", f"bytes {start}-{len(data) - 1}/{len(data)}")
            self.end_headers()
            stop = start + (len(data) // 2 if small else step) if turn < (2 if small else 4) else None
            try:
                self.wfile.write(data[start:stop])
                self.wfile.flush()
                if stop:
                    # Go quiet before the line breaks. Cancelling ends the first
                    # long silence, the page itself has to end the second.
                    stalled.wait(30 if not small and turn in (1, 3) else 1)
            except (ConnectionResetError, BrokenPipeError):
                pass
            self.close_connection = True

    with ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=site)) as server:
        server.daemon_threads = True
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        page = ctx.new_page()
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        try:
            page.goto(f"http://127.0.0.1:{server.server_port}/")
            page.locator("html.started").wait_for()
            page.evaluate("""() => {
                // Reconnecting is too short to catch by looking now and then.
                window.captions = [];
                new MutationObserver(list => captions.push(...list.map(one => one.target.dataset.cancel)))
                    .observe(document.getElementById("samples"), {subtree: true, attributeFilter: ["data-cancel"]});
            }""")
            # Cancel while the page still looks for a stored copy.
            page.locator('.sample[data-sample="1043"]').evaluate("card => { card.click(); card.click(); }")
            page.wait_for_timeout(500)
            if asked:
                raise ValueError(f"a cancelled example was downloaded: {asked}")
            for name in ("1043", "7280"):
                card = page.locator(f'.sample[data-sample="{name}"]')
                asked.clear()
                card.click()
                if name == "1043":
                    expect(card).to_have_attribute("data-cancel", re.compile(r"下载中 \d+%"))
                    card.click()
                    expect(page.locator(".sample.loading")).to_have_count(0)
                    card.click()
                ready(page)
                expect(page.locator("#name")).to_have_text(name + ".dng")
                starts = [int(text[6:-1]) if text else 0 for text in asked]
                if name == "1043":
                    wanted = len(starts) == 4 and starts == sorted(starts) and starts[0] == 0 < starts[1]
                else:
                    wanted = len(starts) == 3 and starts[0] == starts[2] == 0 < starts[1]
                if not wanted:
                    raise ValueError(f"unexpected requests for {name}: {asked}")
                if not any(re.match(r"重新连接 \d+%", text) for text in page.evaluate("captions.splice(0)")):
                    raise ValueError(f"no word about the lost connection for {name}")
                digest = page.evaluate("""async name => {
                    const key = (await caches.keys()).find(key => key.startsWith("moondng-samples-"));
                    const saved = await (await caches.open(key)).match("samples/" + name + ".dng");
                    const hash = await crypto.subtle.digest("SHA-256", await saved.arrayBuffer());
                    return Array.from(new Uint8Array(hash), b => b.toString(16).padStart(2, "0")).join("");
                }""", name)
                if digest != sha256((site / "samples" / f"{name}.dng").read_bytes()).hexdigest():
                    raise ValueError(f"{name} was joined wrongly")
                page.locator("#home").click()
        finally:
            stalled.set()
            page.close()
            server.shutdown()
            thread.join()
    if errors:
        raise ValueError(errors)
    print("Two examples arrived whole over a line that broke, went quiet and changed the file.")


def update(ctx, site, *, scenario):
    """Distinguish a cache switch from an update before or during photo selection."""
    retired = []
    truncated = Event()

    class Handler(SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            if truncated.is_set() and self.path.startswith("/mobile.wasm?"):
                # A dropped connection without a Content-Length looks like a valid 200.
                self.send_response(200)
                self.send_header("Content-Type", "application/wasm")
                self.end_headers()
                self.wfile.write((site / "mobile.wasm").read_bytes()[:131072])
                return
            if self.path.lstrip("/") in retired:
                self.send_error(404)
                return
            super().do_GET()

    with tempfile.TemporaryDirectory() as root:
        shutil.copytree(site, root, dirs_exist_ok=True, ignore=shutil.ignore_patterns("samples"))
        with ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=root)) as server:
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            page = ctx.new_page()
            footer = page.locator("footer")
            try:
                url = f"http://127.0.0.1:{server.server_port}/"
                if scenario in ("0.5.2", "switch"):
                    # The first mobile visit can be controlled by 0.5.2's worker
                    # URL after a background update, or by the desktop cache.
                    (Path(root) / "old.html").write_text("<!doctype html>", encoding="utf-8")
                    page.goto(url + "old.html")
                    page.evaluate("""async url => {
                        await navigator.serviceWorker.register(url);
                        await navigator.serviceWorker.ready;
                    }""", "./sw.js" if scenario == "0.5.2" else "./sw.js?engine")
                    page.close()
                    if scenario == "0.5.2":
                        # Firefox's service worker can bypass context offline mode.
                        server.shutdown()
                        server.server_close()
                        ctx.set_offline(True)
                    page = ctx.new_page()
                    navigations = []
                    page.on("framenavigated", lambda frame: navigations.append(frame.url))
                    if scenario == "switch":
                        # Wait passively. A Playwright evaluation can itself
                        # count as interaction and mask an unwanted reload.
                        page.add_init_script("""navigator.serviceWorker.addEventListener(
                            "controllerchange", () => console.debug(navigator.serviceWorker.controller.scriptURL)
                        )""")
                        with page.expect_event("console", predicate=lambda m: m.text == url + "sw.js?mobile"):
                            page.goto(url)
                    else:
                        page.goto(url)
                    page.locator("html.started").wait_for()
                    page.locator("#file").set_input_files(SAMPLE)
                    ready(page)
                    if navigations != [url]:
                        raise ValueError(f"unexpected navigation while choosing a photo: {navigations}")
                    if scenario == "switch":
                        print("Switching the cached engine kept the current page and the chosen photo.")
                    else:
                        print("The first mobile visit after a 0.5.2 update opened a DNG offline.")
                    return
                page.goto(url)
                page.locator("html.started").wait_for()
                page.evaluate("navigator.serviceWorker.ready.then(() => true)")
                if scenario in ("busy", "picker"):
                    # Start choosing a photo under the old worker before a real update
                    # can legitimately refresh the still-idle start page.
                    page.reload()
                    page.locator("html.started").wait_for()
                    if scenario == "picker":
                        with page.expect_file_chooser() as picker:
                            page.locator("#choose").click()
                    else:
                        page.locator("#file").set_input_files(SAMPLE)
                        ready(page)
                        # An upgrade from 0.5.2 leaves four unversioned files.
                        # Also seed a second, older generation that must expire.
                        stale = ["app.js", "engine.wasm", "worker.js", "style.css",
                                 "app.js?0123456789abcdef", "mobile.wasm?0123456789abcdef"]
                        retired = page.evaluate("""async stale => {
                            const cache = await caches.open((await caches.keys())[0]);
                            for (const path of stale) await cache.put(path, new Response("old"));
                            return [document.querySelector("script[src]").getAttribute("src"),
                                    engineNames[matchMedia("(pointer: coarse)").matches ? "mobile" : "engine"]];
                        }""", stale)
                replacements = {}
                for asset in retired:
                    name = asset.split("?")[0]
                    path = Path(root) / name
                    payload = path.read_bytes()
                    # Add a newline to the script or an empty Wasm custom section.
                    changed = payload + (b"\n" if name == "app.js" else b"\0\1\0")
                    path.write_bytes(changed)
                    replacements[asset] = name + "?" + sha256(changed).hexdigest()[:16]
                    if name.endswith(".wasm"):
                        replacements[str(len(payload))] = str(len(changed))
                for name, old, new in (("index.html", r" · v[\d.]+<", " · v99.0.0<"),
                                       ("sw.js", r'"[0-9a-f]{16}-"', '"ffffffffffffffff-"')):
                    path = Path(root) / name
                    text, count = re.subn(old, new, path.read_text(encoding="utf-8"))
                    if count != 1:
                        raise ValueError(f"no version in {name}")
                    for before, after in replacements.items():
                        text = text.replace(before, after)
                    path.write_text(text, encoding="utf-8")
                    later = path.stat().st_mtime + 60
                    os.utime(path, (later, later))
                if scenario == "busy":
                    truncated.set()
                    page.evaluate("""async () => {
                        const reg = await navigator.serviceWorker.ready;
                        const old = reg.active;
                        const outcome = new Promise((resolve, reject) => {
                            reg.addEventListener("updatefound", () => {
                                const next = reg.installing;
                                next.addEventListener("statechange", () => {
                                    if (next.state !== "installing") resolve(next.state);
                                });
                            }, {once: true});
                            setTimeout(() => reject(Error("no update")), 15000);
                        });
                        await reg.update();
                        if (await outcome !== "redundant" || reg.active !== old)
                            throw Error("a short engine displaced the working installation");
                    }""")
                    truncated.clear()
                if scenario in ("busy", "picker"):
                    page.evaluate("""async () => {
                        const sw = navigator.serviceWorker;
                        if (!sw.controller) throw Error("the old page is not controlled");
                        const registration = await sw.ready;
                        const changed = new Promise((resolve, reject) => {
                            sw.addEventListener("controllerchange", () => {
                                const next = sw.controller;
                                const check = () => { if (next.state === "activated") resolve() };
                                next.addEventListener("statechange", check);
                                check();
                            }, {once: true});
                            setTimeout(() => reject(Error("no controller change")), 15000);
                        });
                        await Promise.all([changed, registration.update()]);
                    }""")
                    keys = page.evaluate("caches.keys()")
                    if len(keys) != 1 or "-ffffffffffffffff-" not in keys[0]:
                        raise ValueError(f"unexpected caches after activation: {keys}")
                    if scenario == "picker":
                        picker.value.set_files(SAMPLE)
                        ready(page)
                    else:
                        page.evaluate("""async ([retired, stale]) => {
                            const errors = [];
                            for (const path of stale) {
                                if (await caches.match(path)) errors.push("stale " + path);
                            }
                            for (const path of retired) {
                                const response = await fetch(path, {cache: "no-store"});
                                const hash = await crypto.subtle.digest("SHA-256", await response.arrayBuffer());
                                const hex = Array.from(new Uint8Array(hash).slice(0, 8),
                                    b => b.toString(16).padStart(2, "0")).join("");
                                if (!response.ok || !path.endsWith("?" + hex)) errors.push("lost " + path);
                            }
                            if (errors.length) throw Error(errors.join(", "));
                        }""", [retired, stale])
                    page.locator("#home").click()
                    page.locator("html.started").wait_for()
                    expect(footer).not_to_contain_text("v99.0.0")
                    page.reload()
                else:
                    # Leave the page untouched until it reloads itself.
                    visits = []
                    page.on("framenavigated", lambda frame: visits.append(frame.url))
                    with page.expect_event("framenavigated", predicate=lambda _: len(visits) == 2, timeout=15000):
                        page.reload()
                    if visits != [url, url]:
                        raise ValueError(f"unexpected navigation during update: {visits}")
                page.locator("html.started").wait_for()
                expect(footer).to_contain_text("v99.0.0", timeout=15000)
            finally:
                page.close()
                server.shutdown()
                thread.join()
    if scenario == "picker":
        print("A new version waited for the file chooser.")
    else:
        print("A new version waited for an open photo." if scenario == "busy" else "A new version replaced an idle page.")


def upgrade(ctx, site, *, previous, http_only=False, hot=False):
    """Reuse a tab across deployments, keeping its HTTP and in-memory script caches."""
    offline = False

    class Handler(SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            # Firefox's service worker can bypass context offline mode.
            if offline:
                self.send_error(503)
                return
            # The earlier build has an older mtime even when deployed last.
            del self.headers["If-Modified-Since"]
            super().do_GET()

        def end_headers(self):
            policy = "no-store" if not hot and self.path.endswith(("/", ".html")) else "max-age=600"
            self.send_header("Cache-Control", policy)
            super().end_headers()

    with tempfile.TemporaryDirectory() as root:
        current = Path(root) / "app"
        current.symlink_to(previous.resolve(), target_is_directory=True)
        (Path(root) / "blank.html").write_text("<!doctype html>", encoding="utf-8")
        with ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=root)) as server:
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            url = f"http://127.0.0.1:{server.server_port}/app/"
            page = ctx.new_page()

            def verify(response, build):
                if response.body() != (build / "index.html").read_bytes():
                    raise ValueError(f"wrong document for {build}")
                # WebKit can run a cached script even when the document and Cache Storage
                # are correct. Compare a function whose source changed between releases.
                source = page.evaluate("Function.prototype.toString.call(inspectionCanvas)")
                other = site if build == previous else previous
                if source not in (build / "app.js").read_text(encoding="utf-8") or source in (other / "app.js").read_text(encoding="utf-8"):
                    raise ValueError(f"wrong running script for {build}")
                page.locator("html.started").wait_for()
                labels = set(page.locator("#saver-body button").all_text_contents())
                expected = {"RAW data"} if build == previous else {"Standard", "DNG"}
                if labels & {"RAW data", "Standard", "DNG"} != expected:
                    raise ValueError(f"wrong export menu for {build}: {labels}")
                export_photo(page, True, button="Export")
                print(f"Menu and JPEG passed on {build}, running script marker {sha256(source.encode()).hexdigest()[:16]}.")

            def leave(refresh=None):
                # Keep the WebKit process alive outside the worker's scope.
                registration = page.evaluate_handle("navigator.serviceWorker.ready")
                page.wait_for_function("r => r.waiting?.state === 'installed'", arg=registration)
                if refresh:
                    verify(page.reload(), refresh)
                page.goto(url + "../blank.html")
                registration = page.evaluate_handle("navigator.serviceWorker.getRegistration('/app/')")
                page.wait_for_function("r => r.active?.state === 'activated' && !r.installing && !r.waiting",
                                       arg=registration)

            try:
                verify(page.goto(url), previous)
                if not http_only:
                    page.wait_for_function("navigator.serviceWorker.controller?.state === 'activated'")
                current.unlink()
                current.symlink_to(site.resolve(), target_is_directory=True)
                if http_only:
                    page = ctx.new_page()
                    verify(page.goto(url), site)
                    return
                page.evaluate("async () => { await (await navigator.serviceWorker.ready).update() }")
                leave(previous)
                # A hot document may still be old, but it needs its own script and engine.
                response = page.goto(url)
                old = hot and response.body() == (previous / "index.html").read_bytes()
                verify(response, previous if old else site)
                verify(page.reload(), site)
                # Close once more to let the per-device worker take over from plain sw.js.
                leave()
                offline = True
                ctx.set_offline(True)
                verify(page.goto(url), site)
                ctx.set_offline(False)
                offline = False
                current.unlink()
                current.symlink_to(previous.resolve(), target_is_directory=True)
                page.evaluate("async () => { await (await navigator.serviceWorker.ready).update() }")
                leave()
                response = page.goto(url)
                # The 0.5.2 worker drops query strings. Refresh a hot newer document once.
                if hot and response.body() == (site / "index.html").read_bytes():
                    response = page.reload()
                verify(response, previous)
                page.close()
                page = ctx.new_page()
                server.shutdown()
                server.server_close()
                ctx.set_offline(True)
                verify(page.goto(url), previous)
            finally:
                page.close()
                server.shutdown()
                thread.join()


def check(ctx, site, shots, *, mobile):
    requests, answers = [], []
    errors = []
    started, resume, disconnected = Event(), Event(), Event()

    def open_site():
        page = ctx.new_page()
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.on("console", lambda m: errors.append(m.text) if m.type == "error" else None)
        page.goto(url)
        page.locator("html.started").wait_for()
        script = "app.js?" + sha256((site / "app.js").read_bytes()).hexdigest()[:16]
        expect(page.locator('link[rel="preload"][as="script"]')).to_have_attribute("href", script)
        expect(page.locator("script[src]")).to_have_attribute("src", script)
        return page

    select = Locator.tap if mobile else Locator.click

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
            url = f"http://127.0.0.1:{server.server_port}/moondng/"
            try:
                page = open_site()
                page.evaluate("""() => Promise.race([
                    navigator.serviceWorker.ready.then(() => true),
                    new Promise((_, fail) => setTimeout(() => fail(Error("no service worker")), 15000))
                ])""")
                # The first worker marks the page started. Let WebKit finish loading
                # the others before reloading, or it reports their old blob URLs as errors.
                page.wait_for_load_state("networkidle")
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
                name = "mobile.wasm" if mobile else "engine.wasm"
                expected = "/moondng/" + name + "?" + sha256((site / name).read_bytes()).hexdigest()[:16]
                fetched = {path for path in requests if path.partition("?")[0].endswith(".wasm")}
                if fetched != {expected}:
                    raise ValueError(f"expected only {expected}, got {fetched}")
                if answers.count((expected, 200)) != 1:
                    raise ValueError("the engine was sent twice on the first visit")
                # Damage a previously installed engine without changing its length.
                # A normal reload must repair it before we disconnect below.
                page.evaluate("""async path => {
                    const cache = await caches.open((await caches.keys())[0]);
                    const bytes = new Uint8Array(await (await cache.match(path)).arrayBuffer());
                    bytes[0] ^= 1;
                    await cache.put(path, new Response(bytes, {headers: {"Content-Type": "application/wasm"}}));
                }""", expected)
                page.wait_for_load_state("networkidle")
                page.reload()
                page.locator("html.started").wait_for(timeout=15000)
                expect(page.locator(".sample.away")).to_have_count(0)
                if not mobile:
                    # Inner sizes of full browser windows on common screens.
                    size = page.viewport_size
                    for width, height in ((1366, 641), (1536, 730), (1440, 789), (1920, 950)):
                        page.set_viewport_size(dict(width=width, height=height))
                        for card in cards.all():
                            expect(card).to_be_in_viewport(ratio=1)
                    page.set_viewport_size(size)
                if shots:
                    shots.mkdir(parents=True, exist_ok=True)
                    for width, height in ([(320, 568), (363, 690)] if mobile else [(1366, 836)]):
                        page.set_viewport_size(dict(width=width, height=height))
                        page.screenshot(path=shots / f"home-{width}.png", scale="css")
                if names:
                    # The small example also explains the sensor below.
                    sample = "7280.dng"
                    card = page.locator('.sample[data-sample="7280"]')
                    large = max(names, key=lambda name: (site / "samples" / f"{name}.dng").stat().st_size)
                    # Small examples may fit in the socket buffer even if
                    # the client is gone. Exercise cancellation on the gallery.
                    cancel = (site / "samples" / f"{large}.dng").stat().st_size > 8 * 1024**2
                    if cancel:
                        other = page.locator(f'.sample[data-sample="{large}"]')
                        select(other)
                        if not started.wait(5):
                            raise ValueError("sample download did not start")
                        select(other)
                        expect(page.locator(".sample.loading")).to_have_count(0)
                        resume.set()
                        if not disconnected.wait(5):
                            raise ValueError("download continued after cancelling the sample")
                    else:
                        resume.set()
                    select(card)
                    ready(page)
                    expect(page.locator("#name")).to_have_text(sample)
                    downloads = [path.rsplit("/", 1)[1] for path in requests if path.endswith(".dng")]
                    if downloads != [f"{large}.dng"] * cancel + [sample]:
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
            # Only the opened example is stored. The others say what they need.
            card = page.locator('.sample[data-sample="7280"]')
            expect(page.locator(".sample.away")).to_have_count(len(names) - 1)
            expect(card).not_to_contain_text("需要联网", use_inner_text=True)
            if len(names) > 1:
                expect(page.locator(".sample").last).to_contain_text("需要联网", use_inner_text=True)
            select(card)
            ready(page)
            expect(page.locator("#name")).to_have_text(sample)
            select(page.locator("#home"))
            # The question under the button leads to the readings of this photo.
            select(page.locator("#sensor"))
            expect(page.locator("#raw-loupe")).to_be_visible(timeout=60000)
            expect(page.locator("#raw-stage-0")).to_have_class(re.compile(r"\bon\b"))
            expect(page.locator("#raw-point")).to_have_text(re.compile(r"\d+, *\d+.*\d"))
            select(page.locator("#raw-close"))
            expect(page.locator("#inspect")).to_be_visible()
            select(page.locator("#home"))
        export_photo(page, mobile)
        if errors:
            raise ValueError(errors)
        browser = ctx.browser
        print(f"{browser.browser_type.name} {browser.version}: {expected} installed with "
              f"{len(names)} sample cards. Reopen, local DNG and JPEG export passed offline.", flush=True)
        return url


def export_photo(page, mobile, *, button="导出"):
    select = Locator.tap if mobile else Locator.click
    page.locator("#file").set_input_files(SAMPLE)
    ready(page)
    expect(page.locator("#name")).to_have_text("20240229_191021.dng")
    select(page.locator("#export"))
    with page.expect_download(timeout=60000) as event:
        select(page.locator("#saver").get_by_role("button", name=button, exact=True))
    with Image.open(event.value.path()) as image:
        image.load()
        if image.format != "JPEG" or image.size != (1920, 1080):
            raise ValueError(f"unexpected offline export: {image.format} {image.size}")


def changed_pointer(ctx, url, mobile):
    # A detachable keyboard can change the primary pointer while the app
    # is closed. Only the engine for the previous pointer is on disk.
    page = ctx.new_page()
    errors = []
    page.on("pageerror", lambda e: errors.append(str(e)))
    response = page.goto(url)
    if not response.from_service_worker or page.evaluate("matchMedia('(pointer: coarse)').matches") != mobile:
        raise ValueError("expected a cached page with the other primary pointer")
    page.locator("html.started").wait_for(timeout=15000)
    export_photo(page, mobile)
    if errors:
        raise ValueError(errors)
    print(f"Offline restart and JPEG export passed after changing touch to {mobile}.", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("site", type=Path, help="site folder from studio/build.py")
    browser_arguments(parser)
    parser.add_argument("--shots", type=Path)
    parser.add_argument("--previous-site", type=Path, help="0.5.2 site folder for upgrade and rollback checks")
    args = parser.parse_args()
    with sync_playwright() as pw:
        engine = getattr(pw, args.engine)
        # WebKit clears entries in a private tab's Cache Storage on reload.
        # Install each version in a clean, disk-backed browser profile.
        def visit(act, touch, *, locale="zh-CN", service_workers="allow", **options):
            with tempfile.TemporaryDirectory() as profile:
                with engine.launch_persistent_context(profile, locale=locale, service_workers=service_workers,
                                                      **browser_options(args),
                                                      **viewport_options(args.engine, touch)) as ctx:
                    url = act(ctx, args.site, **options)
                if act is check:
                    with engine.launch_persistent_context(profile, locale="zh-CN", offline=True, **browser_options(args),
                                                          **viewport_options(args.engine, not touch)) as ctx:
                        changed_pointer(ctx, url, not touch)

        if args.previous_site:
            visit(upgrade, True, previous=args.previous_site, http_only=True, locale="en-US", service_workers="block")
            for hot in (False, True):
                visit(upgrade, True, previous=args.previous_site, hot=hot, locale="en-US")
        visit(slow_start, False)
        if (args.site / "samples/1043.dng").exists():
            visit(lost_line, False)
        visit(update, False, scenario="idle")
        visit(update, True, scenario="busy")
        visit(update, True, scenario="picker")
        visit(update, True, scenario="switch")
        visit(update, True, scenario="0.5.2")
        for mobile in (True, False):
            visit(check, mobile, shots=args.shots, mobile=mobile)


if __name__ == "__main__":
    main()
