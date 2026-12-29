#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Run a gallery build in Safari on iOS simulators and macOS."""
import base64
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from threading import Event, Thread
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen
from xml.etree import ElementTree

OUT = Path("_build/safari")


def sim(*args):
    # Simulator services may outlive simctl and keep a pipe open. Only
    # the device inventory needs stdout. Screenshots go directly to disk.
    output = subprocess.PIPE if args[0] == "list" else subprocess.DEVNULL
    return subprocess.run(["xcrun", "simctl", *args], check=True, text=True,
                          stdout=output, timeout=180).stdout


def openurl(url, udid, visited):
    # Safari can return success while still showing its first-run keyboard.
    # Check for real navigation before trying again so we never open twice.
    for attempt in range(3):
        if visited.is_set():
            return
        try:
            sim("openurl", udid, url)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
            print("Safari launch", exc)
        # iPad can deliver the URL a minute after simctl itself timed out.
        # Wait for the request without competing with the first screenshot.
        if visited.wait(90):
            return
        if attempt == 2:
            break
        command = "launch" if attempt == 0 else "terminate"
        try:
            subprocess.run(["xcrun", "simctl", command, udid, "com.apple.mobilesafari"],
                           timeout=90, check=False)
        except subprocess.TimeoutExpired as exc:
            print("Safari", command, exc)
        if visited.wait(10):
            return
    raise TimeoutError("Safari could not open the gallery")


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

    def check_layers(self, step, info):
        names = ("photo", "camera", "histogram", "filmstrip")
        for name, ok in zip(names, info["layers"]):
            if not ok:
                self.server.changed.append(f"{step}: blank {name}")

    def do_POST(self):
        name = self.path.rsplit("/", 1)[-1]
        data = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if self.path.startswith("/step/") and re.fullmatch("[a-z-]+", name):
            info = json.loads(data)
            print(name, info)
            if name == "home":
                (OUT / "viewport.json").write_bytes(data)
            if name == "foreground":
                self.check_layers(name, info)
                # Keep testing the offline reload even if the OS never switched apps.
                states = [e["state"] for e in info["events"] if e["event"] == "visibilitychange"]
                if "hidden" not in states or states[-1] != "visible":
                    self.server.changed.append("missing hidden/visible event pair")
            with (OUT / "steps.jsonl").open("a") as log:
                print(json.dumps(dict(step=name, **info)), file=log)
            if self.server.mode == "native" and name == "jpeg":
                # Let XCTest read the 15-second Share notice immediately.
                Thread(target=self.server.screenshot, args=(name,), daemon=True).start()
            else:
                try:
                    self.server.screenshot(name)
                except (subprocess.TimeoutExpired, subprocess.CalledProcessError) as exc:
                    # A missing diagnostic must fail the checks without
                    # preventing the download and offline tests from running.
                    print("Screenshot failed", name, exc)
                    self.server.changed.append(f"{name}: screenshot failed")
        elif self.path.startswith("/file/") and name in ("recipe.json", "image.jpg", "image.dng", "hdr.jpg"):
            (OUT / name).write_bytes(data)
        elif self.server.device and self.path in (
            "/device/portrait", "/device/landscape", "/device/background", "/device/share"
        ):
            if self.headers.get("Origin") != f"http://localhost:{self.server.server_port}":
                return self.send_error(403)
            try:
                self.server.device(name, self.server.hidden)
            except Exception as exc:
                print("Simulator failed", exc)
                self.server.error = {"error": str(exc)}
                self.server.finished.set()
                return self.send_error(500)
        elif self.path == "/hidden":
            self.server.hidden.set()
        elif self.path == "/canvas":
            info = json.loads(data)
            with (OUT / "canvas.jsonl").open("a") as log:
                print(json.dumps(info), file=log)
            self.check_layers(info["step"], info)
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
        if self.path in ("/done", "/fail", "/device/share"):
            self.server.finished.set()


def serve(site, screenshot, navigate, mode="standard", device=None):
    handler = partial(Gallery, directory=str(site))
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        server.mode = mode
        server.device = device
        server.screenshot = screenshot
        server.offline = False
        server.visited = Event()
        server.hidden = Event()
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
                raise RuntimeError(f"Safari checks failed: {server.changed}")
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
        try:
            root = connect(driver, 4444, {"browserName": "Safari", "platformName": "macOS"}, 120)
        except (RuntimeError, TimeoutError) as exc:
            # On some images Safari launches normally but will not attach
            # to WebDriver. The same reporting script works in a regular tab.
            print("No WebDriver session, opening Safari directly", exc)
            def screen(name):
                subprocess.run(["screencapture", "-x", str(OUT / (name + ".png"))],
                               timeout=30, check=False)
            return serve("_build/site", screen, lambda url, _: subprocess.run(
                ["open", "-a", "Safari", url], check=True, timeout=60))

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
        with (OUT / "desktop-gpu.log").open("w") as log:
            subprocess.run(["/usr/bin/log", "show", "--style", "compact", "--last", "10m",
                            "--predicate", 'eventMessage CONTAINS[c] "GPUProcess" OR eventMessage CONTAINS[c] "GPU process"'],
                           stdout=log, stderr=subprocess.STDOUT, timeout=90, check=False)


def native(udid, capture, navigate):
    # Safari cannot rotate the simulator or grant itself user activation.
    # Use Appium's XCTest runner only for these system interactions.
    with (OUT / "wda.log").open("w") as log:
        driver = subprocess.Popen([
            "xcodebuild", "-project", "_build/wda/WebDriverAgent.xcodeproj",
            "-scheme", "WebDriverAgentRunner", "-destination", "id=" + udid,
            "-derivedDataPath", "_build/wda-output", "-parallel-testing-enabled", "NO",
            "COMPILER_INDEX_STORE_ENABLE=NO", "test",
        ], env={**os.environ, "TEST_RUNNER_USE_IP": "127.0.0.1", "TEST_RUNNER_USE_PORT": "8100"},
            stdout=log, stderr=subprocess.STDOUT)
    try:
        root = connect(driver, 8100, {"appium:shouldWaitForQuiescence": False,
                                     "appium:waitForIdleTimeout": 0}, 1100)

        def device(action, _hidden):
            if action in ("portrait", "landscape"):
                webdriver(8100, root + "/orientation", {"orientation": action.upper()})
                return
            if action == "background":
                webdriver(8100, root + "/wda/deactivateApp", {"duration": 3})
                return
            start = time.monotonic()
            source = webdriver(8100, root + "/source")
            (OUT / "before-share.xml").write_text(source)
            # Safari also has its own Share button outside the web view.
            button = next((b for web in ElementTree.fromstring(source).iter("XCUIElementTypeWebView")
                           for b in web.iter("XCUIElementTypeButton")
                           if "Share" in (b.get("label"), b.get("name")) and b.get("visible") != "false"), None)
            if button is None:
                raise RuntimeError("No visible Share button inside Safari's web view")
            webdriver(8100, root + "/wda/tap", {
                "x": float(button.get("x")) + float(button.get("width")) / 2,
                "y": float(button.get("y")) + float(button.get("height")) / 2,
            })
            time.sleep(3)
            capture("share")
            sheet = webdriver(8100, root + "/source")
            (OUT / "share.xml").write_text(sheet)
            actions = [s for s in ("AirDrop", "Save Image", "Save to Files", "Shared Album") if s in sheet]
            with (OUT / "steps.jsonl").open("a") as out:
                print(json.dumps(dict(step="share", ms=round((time.monotonic()-start)*1000), actions=actions)), file=out)
            if not actions:
                raise RuntimeError("No iOS share sheet actions found")

        serve("_build/site", capture, navigate, "native", device)
    finally:
        driver.terminate()
        try:
            driver.wait(timeout=30)
        except subprocess.TimeoutExpired:
            driver.kill()
            driver.wait()
        print((OUT / "wda.log").read_text()[-1200:])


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
        if device["name"] == "iPhone Duo":
            # simctl cannot choose between the two displays on this device.
            for screen in ("1", "3"):
                tag = name if screen == "1" else name + "-second"
                sim("io", udid, "screenshot", "--display=" + screen, str(OUT / (tag + ".png")))
        else:
            sim("io", udid, "screenshot", str(OUT / (name + ".png")))

    def navigate(url, server):
        openurl(url, udid, server.visited)

    def foreground(action, hidden):
        if action != "background":
            raise ValueError(action)
        for app in ("com.apple.Preferences", "com.apple.mobilesafari"):
            subprocess.run(["xcrun", "simctl", "launch", udid, app], check=True,
                           stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT, timeout=90)
            if app == "com.apple.Preferences":
                if not hidden.wait(30):
                    print("No beacon before returning to Safari")
                time.sleep(3)
                screenshot("background")

    try:
        if mode == "tablet":
            sim("ui", udid, "appearance", "dark")
        if mode == "native":
            native(udid, screenshot, navigate)
        else:
            serve("_build/site", screenshot, navigate, mode, foreground)
    finally:
        if mode in ("canvas", "latest", "tablet", "oldest"):
            # If a frame disappears, correlate the screenshot with iOS GPU events.
            with (OUT / "gpu.log").open("w") as log:
                try:
                    subprocess.run(["xcrun", "simctl", "spawn", udid, "log", "show", "--style", "compact",
                                    "--last", "20m", "--predicate",
                                    'eventMessage CONTAINS[c] "GPUProcess" OR eventMessage CONTAINS[c] "GPU process"'],
                                   stdout=log, stderr=subprocess.STDOUT, timeout=120, check=False)
                except subprocess.TimeoutExpired:
                    print("GPU log collection timed out")
        subprocess.run(["xcrun", "simctl", "shutdown", udid], timeout=120, check=False)


def runtime_order(runtime):
    # Xcode also installs device-specific runtimes (e.g. iOS-27-2-iPhone19-4).
    # Prefer the generic runtime for the full pass and boot both for coverage.
    parts = runtime.split(".iOS-")[-1].split("-")
    return int(parts[0]), int(parts[1]), len(parts) == 2


def main():
    global OUT
    OUT.mkdir(parents=True, exist_ok=True)
    role = sys.argv[1]
    if role == "desktop":
        return desktop()
    devices = json.loads(sim("list", "devices", "available", "-j"))["devices"]
    (OUT / "devices.json").write_text(json.dumps(devices, indent=2))
    versions = sorted((r for r in devices if ".iOS-" in r and devices[r]), key=runtime_order)
    primary = versions[0] if role == "oldest" else versions[-1]
    if role == "tablet":
        primary = next((r for r in versions if r.endswith(".iOS-26-4")), primary)
        pads = [d for d in devices[primary] if d["name"].startswith("iPad")]
        device = next((d for d in pads if "11-inch" in d["name"]), pads[0])
        return simulator(primary, device, "tablet")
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
    device = next((d for d in phones if d["name"].endswith(model) or model == " SE" and model in d["name"]), phones[0])
    simulator(primary, device, role)


if __name__ == "__main__":
    main()
