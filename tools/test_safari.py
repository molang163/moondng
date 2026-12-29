#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Open the gallery in Apple's Simulator, using its own Safari."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import subprocess
import sys
from threading import Event, Thread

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
        body = html.replace("</body>", f"<script>{test}</script></body>").encode()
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


def serve(site, screenshot, navigate):
    handler = partial(Gallery, directory=str(site))
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        server.screenshot = screenshot
        server.offline = False
        server.visited = Event()
        server.finished = Event()
        server.error = None
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            navigate(f"http://localhost:{server.server_port}/", server)
            if not server.finished.wait(1200):
                raise TimeoutError("No result from Safari")
            if server.error:
                raise RuntimeError(server.error["error"])
            print("Completed online edits and offline reopen")
        except Exception:
            screenshot("error")
            raise
        finally:
            server.shutdown()


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    devices = json.loads(sim("list", "devices", "available", "-j"))["devices"]
    (OUT / "devices.json").write_text(json.dumps(devices, indent=2))
    runtimes = [r for r in devices if ".iOS-" in r and devices[r]]
    runtime = max(runtimes, key=lambda r: tuple(map(int, r.split("-")[1:])))
    phone = next(d for d in devices[runtime] if d["name"].startswith("iPhone") and d["name"].endswith(" Pro"))
    udid = phone["udid"]
    print(runtime, phone["name"], udid)
    # CoreSimulator can keep stdout open after simctl exits. Write the
    # cold-boot log directly to disk, including when bootstatus times out.
    if "--boot" in sys.argv:
        with (OUT / "boot.log").open("w") as log:
            subprocess.run(["xcrun", "simctl", "boot", udid], check=True,
                           stdout=log, stderr=subprocess.STDOUT, timeout=240)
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
        serve("_build/site", screenshot, lambda url, server: openurl(url, udid, server.visited))
    finally:
        subprocess.run(["xcrun", "simctl", "shutdown", udid], timeout=120, check=False)


if __name__ == "__main__":
    main()
