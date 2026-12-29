#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Run a gallery build in Safari on iOS simulators and macOS."""
import base64
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import subprocess
import sys
from threading import Event, Thread
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

OUT = Path("_build/safari")


def sim(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True, timeout=180)


def openurl(url, udid, visited):
    # SpringBoard may tell simctl it timed out even while Safari launches.
    # Never click the sample twice if the first navigation reached the server.
    try:
        sim("openurl", udid, url)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
        print("First Safari launch", exc)
        if not visited.wait(60):
            sim("io", udid, "screenshot", str(OUT / "launch.png"))
            subprocess.run(["xcrun", "simctl", "launch", udid, "com.apple.mobilesafari"], timeout=180)
            if not visited.wait(15):
                subprocess.run(["xcrun", "simctl", "openurl", udid, url], timeout=180)


class Gallery(SimpleHTTPRequestHandler):
    """After /offline, only accept the test reports. Serve no page assets."""

    def do_HEAD(self):
        if self.server.offline:
            self.close_connection = True
            return
        super().do_HEAD()

    def do_GET(self):
        if self.server.offline:
            print("Offline request denied", self.path)
            self.close_connection = True
            return
        if self.path not in ("/", "/index.html"):
            return super().do_GET()
        self.server.visited.set()
        html = (Path(self.directory) / "index.html").read_text()
        test = Path(__file__).with_suffix(".js").read_text()
        body = html.replace("</body>", f'<script data-test="{self.server.mode}">{test}</script></body>').encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html;charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        name = self.path.rsplit("/", 1)[-1]
        data = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if self.path.startswith("/step/") and re.fullmatch("[a-z-]+", name):
            info = json.loads(data)
            print(name, info)
            if name == "home":
                (OUT / "viewport.json").write_bytes(data)
            with (OUT / "steps.jsonl").open("a") as log:
                print(json.dumps(dict(step=name, **info)), file=log)
            self.server.screenshot(name)
        elif self.path.startswith("/file/") and name in ("recipe.json", "image.jpg", "image.dng", "hdr.jpg"):
            (OUT / name).write_bytes(data)
        elif self.path == "/canvas":
            info = json.loads(data)
            with (OUT / "canvas.jsonl").open("a") as log:
                print(json.dumps(info), file=log)
            if info["before"] != info["current"]:
                print("Canvas changed after export", info)
                self.server.changed.append(info["step"])
        elif self.path == "/offline":
            self.server.offline = True
        elif self.path == "/fail":
            self.server.error = json.loads(data)
            (OUT / "error.json").write_bytes(data)
            print("Failed", self.server.error)
        elif self.path != "/done":
            return self.send_error(404)
        self.send_response(204)
        self.end_headers()
        if self.path in ("/done", "/fail"):
            self.server.finished.set()


def serve(site, screenshot, navigate, mode="standard"):
    handler = partial(Gallery, directory=str(site))
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        server.mode = mode
        server.screenshot = screenshot
        server.offline = False
        server.visited = Event()
        server.finished = Event()
        server.changed = []
        server.error = None
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            navigate(f"http://localhost:{server.server_port}/", server)
            if not server.visited.wait(120):
                raise TimeoutError("Safari did not navigate to the gallery")
            if not server.finished.wait(1200):
                raise TimeoutError("No result from Safari")
            if server.error:
                raise RuntimeError(server.error["error"])
            if server.changed:
                raise RuntimeError(f"Canvas changed after export: {server.changed}")
            print("Safari checks complete")
        except Exception:
            screenshot("error")
            raise
        finally:
            server.shutdown()


def webdriver(port, path, body=None, method=None):
    data = None if body is None else json.dumps(body).encode()
    req = Request(f"http://127.0.0.1:{port}" + path, data,
                  {"Content-Type": "application/json"}, method=method)
    try:
        with urlopen(req, timeout=180) as response:
            return json.load(response)["value"]
    except HTTPError as exc:
        raise RuntimeError(exc.read().decode()[:1000]) from exc


def connect(driver, port, capabilities, timeout):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if driver.poll() is not None:
            raise RuntimeError(f"Driver exited with {driver.returncode}")
        try:
            if webdriver(port, "/status").get("ready"):
                break
        except URLError:
            pass
        time.sleep(2)
    else:
        raise TimeoutError("Driver did not start")
    session = webdriver(port, "/session", {"capabilities": {"alwaysMatch": capabilities}})
    print(session)
    return "/session/" + session["sessionId"]


def desktop():
    driver = subprocess.Popen(["safaridriver", "-p", "4444"])
    try:
        root = connect(driver, 4444, {"browserName": "Safari", "platformName": "macOS"}, 120)

        def capture(name):
            data = webdriver(4444, root + "/screenshot")
            (OUT / (name + ".png")).write_bytes(base64.b64decode(data))

        try:
            serve("_build/site", capture, lambda url, _: webdriver(4444, root + "/url", {"url": url}))
        finally:
            webdriver(4444, root, method="DELETE")
    finally:
        driver.terminate()
        driver.wait(timeout=30)


def simulator(runtime, device, mode):
    udid = device["udid"]
    details = dict(runtime=runtime, name=device["name"], udid=udid)
    print(details)
    (OUT / "device.json").write_text(json.dumps(details))
    # CoreSimulator can keep stdout open after simctl exits.
    if device["state"] == "Shutdown":
        with (OUT / "boot.log").open("w") as log:
            subprocess.run(["xcrun", "simctl", "boot", udid], check=True,
                           stdout=log, stderr=subprocess.STDOUT, timeout=240)
    if "--boot" in sys.argv:
        return
    try:
        with (OUT / "boot.log").open("a") as log:
            subprocess.run(["xcrun", "simctl", "bootstatus", udid], check=True,
                           stdout=log, stderr=subprocess.STDOUT, timeout=900)
    except (subprocess.TimeoutExpired, subprocess.CalledProcessError):
        print((OUT / "boot.log").read_text()[-2000:])
        subprocess.run(["xcrun", "simctl", "io", udid, "screenshot", str(OUT / "boot.png")],
                       timeout=45, check=False)
        raise
    print("Boot finished", (OUT / "boot.log").read_text()[-300:])

    def screenshot(name):
        sim("io", udid, "screenshot", str(OUT / (name + ".png")))

    try:
        serve("_build/site", screenshot, lambda url, server: openurl(url, udid, server.visited), mode)
    finally:
        if mode != "smoke":
            # If a frame disappears, correlate the screenshot with iOS GPU events.
            with (OUT / "gpu.log").open("w") as log:
                subprocess.run(["xcrun", "simctl", "spawn", udid, "log", "show", "--style", "compact",
                                "--last", "20m", "--predicate",
                                'eventMessage CONTAINS[c] "GPUProcess" OR eventMessage CONTAINS[c] "GPU process"'],
                               stdout=log, stderr=subprocess.STDOUT, timeout=120, check=False)
        subprocess.run(["xcrun", "simctl", "shutdown", udid], timeout=120, check=False)


def main():
    global OUT
    OUT.mkdir(parents=True, exist_ok=True)
    role = sys.argv[1]
    if role == "desktop":
        return desktop()
    devices = json.loads(sim("list", "devices", "available", "-j"))["devices"]
    (OUT / "devices.json").write_text(json.dumps(devices, indent=2))
    versions = sorted((r for r in devices if ".iOS-" in r and devices[r]),
                      key=lambda r: tuple(map(int, r.split("-")[1:])))
    primary = versions[0] if role == "oldest" else versions[-1]
    if "--others" in sys.argv:
        folder = OUT
        failures = []
        for runtime in versions:
            if runtime == primary or (role == "latest" and ".iOS-27-" not in runtime):
                continue
            OUT = folder / runtime.split(".")[-1]
            OUT.mkdir(exist_ok=True)
            try:
                device = next(d for d in devices[runtime] if d["name"].startswith("iPhone"))
                simulator(runtime, device, "smoke")
            except Exception as error:
                print(runtime, "failed", error)
                failures.append(runtime)
        if failures:
            raise RuntimeError(failures)
        return
    phones = [d for d in devices[primary] if d["name"].startswith("iPhone")]
    model = " SE" if role == "oldest" else " Pro"
    device = next((d for d in phones if model in d["name"]), phones[0])
    simulator(primary, device, "standard")


if __name__ == "__main__":
    main()
