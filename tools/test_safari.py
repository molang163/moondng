#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Run a gallery build in Safari on iOS simulators and macOS."""
import base64
from hashlib import sha256
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
from threading import Event, Thread
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen
from xml.etree import ElementTree

OUT = Path(os.environ.get("SAFARI_OUT", "_build/safari"))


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

    def end_headers(self):
        if self.command == "GET" and self.server.mode == "upgrade" and self.static:
            self.send_header("Cache-Control", "max-age=600")
        super().end_headers()

    static = False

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
        if self.server.mode == "upgrade":
            if self.path == "/":
                self.server.launcher.set()
                return self.html(Path(__file__).with_name("safari_start.html").read_bytes())
            if self.path == "/park":
                return self.html(b"<!doctype html><title>Outside the gallery</title>")
            if not self.path.startswith("/app/"):
                return self.send_error(404)
            self.static = True
            self.path = self.path[4:]
            if not self.server.deployed:
                self.directory = str(self.server.old)
        if self.path not in ("/", "/index.html"):
            return super().do_GET()
        self.server.visited.set()
        html = (Path(self.directory) / "index.html").read_text()
        test = Path(__file__).with_suffix(".js").read_text()
        gpu = "yes" if self.server.gpu else "no"
        tab = " data-same-tab" if self.server.same_tab else ""
        exports = " data-exports" if self.server.exports else ""
        tag = f'<script data-test="{self.server.mode}" data-gpu="{gpu}"{tab}{exports}>{test}</script>'
        marker = '<script src="app.js' if self.server.mode == "upgrade" else "</body>"
        if html.count(marker) != 1:
            return self.send_error(500, "Cannot install the Safari observer")
        body = html.replace(marker, tag + marker).encode()
        self.html(body)

    def html(self, body):
        self.send_response(200)
        self.send_header("Content-Type", "text/html;charset=utf-8")
        if not self.static:
            self.send_header("Cache-Control", "no-store")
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
        elif self.path.startswith("/file/") and name in (
            "recipe.json", "online.json", "image.jpg", "image.dng", "smaller.dng",
            "hdr.jpg", "offline.jpg", "restored.jpg", "online.jpg",
            "camera.jpg", "camera-again.jpg", "camera.json", "held.jpg", "held.json"
        ):
            (OUT / name).write_bytes(data)
            print("Saved", name, len(data), sha256(data).hexdigest())
            with (OUT / "hashes.jsonl").open("a") as log:
                print(json.dumps(dict(name=name, bytes=len(data), sha256=sha256(data).hexdigest())), file=log)
        elif self.path == "/deploy" and self.server.mode == "upgrade":
            self.server.deployed = True
            print("Serving new build at the same URL")
        elif self.server.device and self.path in (
            "/device/portrait", "/device/landscape", "/device/background", "/device/share",
            "/device/gpu", "/device/diagnose", "/device/swipe",
        ):
            if self.headers.get("Origin") != f"http://localhost:{self.server.server_port}":
                return self.send_error(403)
            try:
                if name == "swipe":
                    self.server.device(name, self.server.hidden, json.loads(data))
                else:
                    self.server.device(name, self.server.hidden)
            except Exception as exc:
                print("Simulator failed", exc)
                self.server.error = {"error": str(exc)}
                self.server.finished.set()
                return self.send_error(500)
        elif self.path == "/hidden":
            self.server.hidden.set()
        elif self.path == "/scripts" and self.server.mode == "upgrade":
            report = json.loads(data)
            phase = report["phase"]
            source = report.pop("executedSource").encode()
            if phase not in ("old", "first", "offline", "reload", "open-error", "offline-error",
                              "new-startup", "reload-startup", "failed-startup"):
                return self.send_error(400)
            (OUT / (phase + "-function.js")).write_bytes(source)
            # Both sites are byte-for-byte builds. Their public function
            # differs, so the live source must identify exactly one of them.
            scripts = [(Path(root) / "app.js").read_bytes()
                       for root in (self.server.old, self.directory)]
            legacy = phase in ("old", "first", "new-startup") and report["version"] == "0.5.2"
            expected = sha256(scripts[0 if legacy else 1]).hexdigest()
            root = Path(self.server.old if legacy else self.directory)
            engines = ["engine.wasm"] if legacy else ["engine.wasm", "mobile.wasm"]
            expected_engines = {name: sha256((root / name).read_bytes()).hexdigest() for name in engines}
            report["expectedEngines"] = expected_engines
            matches = [sha256(body).hexdigest() for body in scripts if source and source in body]
            report.update(expected=expected, functionSHA256=sha256(source).hexdigest(),
                          executed=matches[0] if len(matches) == 1 else None)
            print("Scripts", report)
            with (OUT / "scripts.jsonl").open("a") as log:
                print(json.dumps(report), file=log)
            if report["executed"] != expected:
                self.server.changed.append(phase + ": wrong running app.js or ambiguous source")
            if report.get("engine") not in expected_engines.values():
                self.server.changed.append(phase + ": wrong engine sent to workers")
            key = report["url"].rsplit("/", 1)[-1]
            if not any(c["hashes"].get(key) == expected for c in report["caches"]):
                self.server.changed.append(phase + ": wrong cached app.js")
            if phase != "old" and report.get("fetched") != expected:
                self.server.changed.append(phase + ": wrong app.js response")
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
        elif self.path == "/park" and self.server.same_tab:
            self.server.park.set()
        elif self.path != "/done":
            return self.send_error(404)
        self.send_response(204)
        self.end_headers()
        if self.path in ("/done", "/fail", "/device/share"):
            self.server.finished.set()
            self.server.park.set()


def serve(site, screenshot, navigate, mode="standard", device=None, old="_build/old", *, gpu=False, exports=False):
    handler = partial(Gallery, directory=str(site))
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        server.mode = mode
        server.exports = exports
        server.gpu = gpu
        server.launcher = Event()
        server.same_tab = False
        server.park = Event()
        server.deployed = False
        server.old = old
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
            if mode == "upgrade":
                image = (OUT / ("image.jpg" if exports else "offline.jpg")).read_bytes()
                if not server.offline or not server.deployed or not image:
                    raise RuntimeError("Incomplete offline upgrade test")
                if exports:
                    if (OUT / "online.jpg").read_bytes() != image:
                        raise RuntimeError("Offline JPEG differs from the online JPEG")
                    first = (OUT / "camera.jpg").read_bytes()
                    if first == image or first != (OUT / "camera-again.jpg").read_bytes():
                        raise RuntimeError("First camera export did not use the final look")
                    for path in ("hdr.jpg", "image.dng", "recipe.json", "camera.json"):
                        if not (OUT / path).stat().st_size:
                            raise RuntimeError(f"Empty download: {path}")
                if gpu and (OUT / "restored.jpg").read_bytes() != image:
                    raise RuntimeError("Restored JPEG differs from the offline export")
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


def paired_upgrade(capture, start, device=None):
    # Keep the same Safari, system and machine. A new loopback port gives
    # each pair a fresh origin without clearing any browser data.
    global OUT
    parent = OUT
    failures = []
    for label, site in (("control", "_build/control"), ("candidate", "_build/site")):
        OUT = parent / label
        OUT.mkdir()
        print("Upgrade", label, site, flush=True)
        try:
            serve(site, capture, start, "upgrade", device,
                  gpu=label == "candidate" and device is not None and os.getenv("SAFARI_SE") == "1")
            print(label, "completed without a mixed menu")
        except Exception as error:
            print(label, "failed:", error)
            # The control may reproduce the known symptom. Require both
            # observations before reporting it as a completed comparison.
            log = OUT / "steps.jsonl"
            steps = {row["step"]: row for row in map(json.loads, log.read_text().splitlines())} if log.exists() else {}
            bad_menu = (steps.get("first-menu", {}).get("correct") is False
                        and "Export controls do not match" in str(error))
            mixed_engine = "import studio:progress" in steps.get("new-startup", {}).get("error", "")
            if (label == "control" and (bad_menu or mixed_engine)
                    and ("reload-menu" in steps or "reload-startup" in steps)):
                print("Control reproduced the mismatch. Correct after reload:",
                      steps.get("reload-menu", {}).get("correct", False))
            else:
                failures.append(f"{label}: {error}")
        finally:
            OUT = parent
    if failures:
        raise RuntimeError(failures)


WAIT_ACTIVE = """
const done = arguments[arguments.length - 1];
navigator.serviceWorker.getRegistration("/app/").then(reg => {
  if (!reg) return done("no registration");
  const next = reg.waiting || reg.installing || reg.active;
  if (!next) return done("no worker");
  function check() {
    if (next.state === "activated" || next.state === "redundant") done(next.state);
  }
  next.addEventListener("statechange", check);
  check();
}, error => done(String(error)));
"""


def desktop(upgrade=False):
    driver = subprocess.Popen(["safaridriver", "-p", "4444"])
    try:
        try:
            root = connect(driver, 4444, {"browserName": "Safari", "platformName": "macOS"}, 120)
        except (RuntimeError, TimeoutError) as exc:
            if upgrade:
                # The upgrade test navigates the same tab with WebDriver.
                raise
            # On some images Safari launches normally but will not attach
            # to WebDriver. The same reporting script works in a regular tab.
            print("No WebDriver session, opening Safari directly", exc)
            def screen(name):
                subprocess.run(["screencapture", "-x", str(OUT / (name + ".png"))],
                               timeout=30, check=False)
            return serve("_build/site", screen, lambda url, _: subprocess.run(
                ["open", "-a", "Safari", url], check=True, timeout=60))

        def launch(url, server):
            server.same_tab = True
            webdriver(4444, root + "/url", {"url": url + "app/"})
            if not server.park.wait(240):
                raise TimeoutError("No report from 0.5.2 before leaving its scope")
            if server.finished.is_set():
                return
            # Leave the worker's scope without changing Safari sessions or
            # clearing the in-memory cache, then wait for the update to activate.
            webdriver(4444, root + "/url", {"url": url + "park"})
            result = webdriver(4444, root + "/execute/async", {
                "script": WAIT_ACTIVE, "args": [],
            })
            if result != "activated":
                raise RuntimeError(f"Worker did not activate outside /app/: {result}")
            print("Same tab: new worker activated at /park")
            webdriver(4444, root + "/url", {"url": url + "app/"})

        def capture(name):
            data = webdriver(4444, root + "/screenshot")
            (OUT / (name + ".png")).write_bytes(base64.b64decode(data))

        try:
            if upgrade:
                return serve("_build/site", capture, launch, "upgrade", exports=True)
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


def gpu_in_simulator(udid):
    # Never select by process name alone: Safari also runs on the host.
    booted = json.loads(sim("list", "devices", "booted", "-j"))["devices"]
    if [d["udid"] for devices in booted.values() for d in devices] != [udid]:
        raise RuntimeError("Expected only the test simulator to be booted")
    listing = subprocess.run(
        ["xcrun", "simctl", "spawn", udid, "launchctl", "list"],
        text=True, stdout=subprocess.PIPE, timeout=30,
    ).stdout
    labels = {int(row.split()[0]): row for row in listing.splitlines()
              if row.strip() and row.split()[0].isdigit()}
    table = subprocess.check_output(["ps", "-wwaxo", "pid=,ppid=,comm="], text=True)
    processes = {}
    for row in table.splitlines():
        fields = row.strip().split(None, 2)
        if len(fields) < 3:
            continue
        pid, ppid, command = fields
        processes[int(pid)] = (int(ppid), command)
    candidates = []
    for pid, (parent, cmd) in processes.items():
        name = Path(cmd).name
        if name not in ("MobileSafari", "com.apple.WebKit.GPU", "launchd_sim"):
            continue
        label = labels.get(pid, "")
        print("Simulator process", pid, parent, cmd, label, flush=True)
        if name != "com.apple.WebKit.GPU":
            continue
        # Some runtimes expose XPC services only in the host process list.
        from_sim = (Path(processes.get(parent, (0, ""))[1]).name == "launchd_sim"
                    and any(p == parent and Path(c).name == "MobileSafari"
                            for p, c in processes.values()))
        if "com.apple.WebKit.GPU" in label or from_sim or "/RuntimeRoot/" in cmd:
            candidates.append(pid)
    if len(candidates) != 1:
        raise RuntimeError(f"Cannot identify a unique simulator WebKit GPU: {candidates}")
    return candidates[0]


def native(udid, capture, navigate, upgrade=None):
    # Safari cannot rotate the simulator or grant itself user activation.
    # Use Appium's XCTest runner only for these system interactions.
    def start_driver():
        command = [
            "xcodebuild", "-project", "_build/wda/WebDriverAgent.xcodeproj",
            "-scheme", "WebDriverAgentRunner", "-destination", "id=" + udid,
            "-derivedDataPath", "_build/wda-output", "-parallel-testing-enabled", "NO",
            "COMPILER_INDEX_STORE_ENABLE=NO", "test",
        ]
        with (OUT / "wda.log").open("w") as log:
            return subprocess.Popen(command, env={**os.environ, "TEST_RUNNER_USE_IP": "127.0.0.1",
                                    "TEST_RUNNER_USE_PORT": "8100"}, stdout=log, stderr=subprocess.STDOUT)

    driver = start_driver()
    try:
        options = {"appium:shouldWaitForQuiescence": False, "appium:waitForIdleTimeout": 0}
        try:
            root = connect(driver, 8100, options, 1100)
        except RuntimeError:
            # Retry only a failed XCTest initialization before opening Safari.
            if driver.poll() != 65 or "Timed out waiting for AX loaded" not in (OUT / "wda.log").read_text():
                raise
            print("XCTest exited before accessibility was ready. Retrying its startup once.")
            (OUT / "wda.log").rename(OUT / "wda-ax.log")
            driver = start_driver()
            root = connect(driver, 8100, options, 1100)

        if upgrade:
            def start(url, server):
                openurl(url, udid, server.launcher)
                end = time.monotonic() + 60
                tapped = False
                while True:
                    source = webdriver(8100, root + "/source")
                    label = "launcher-retry" if tapped else "launcher"
                    (OUT / f"{label}.xml").write_text(source)
                    button = next((b for b in ElementTree.fromstring(source).iter("XCUIElementTypeButton")
                                   if "Open darkroom" in (b.get("name"), b.get("label"))
                                   and b.get("visible") == b.get("enabled") == "true"), None)
                    if button is not None:
                        capture(label)
                        if server.visited.is_set() or server.finished.is_set():
                            return
                        webdriver(8100, root + "/wda/tap", {
                            "x": float(button.get("x")) + float(button.get("width")) / 2,
                            "y": float(button.get("y")) + float(button.get("height")) / 2,
                        })
                        # Safari's first-run tip can consume the tap. Only retry
                        # if no request arrived and the launcher is still enabled.
                        if tapped or server.visited.wait(10) or server.finished.is_set():
                            return
                        tapped = True
                    elif tapped:
                        return
                    elif time.monotonic() >= end:
                        raise TimeoutError("Safari did not display the launcher")
                    else:
                        time.sleep(1)

            def gesture(action, hidden, info=None):
                if action != "swipe":
                    return upgrade(action, hidden)
                # The Safari bars differ between devices and may collapse.
                # Measure the actual viewport offset from a visible control.
                source = webdriver(8100, root + "/source")
                label = "horizontal" if info["dx"] else "vertical"
                (OUT / f"{label}.xml").write_text(source)
                sliders = ElementTree.fromstring(source).iter("XCUIElementTypeSlider")
                target = next((b for b in sliders if b.get("visible") == "true" and
                               "Exposure" in (b.get("name"), b.get("label"))), None)
                if target is None:
                    raise RuntimeError("No visible Exposure slider in Safari")
                x = float(target.get("x")) + float(target.get("width")) * info["fraction"]
                y = float(target.get("y")) + float(target.get("height")) / 2
                print("Native swipe", label, info, "slider position", x, y)

                def move(i):
                    return {"type": "pointerMove", "duration": 35 if i else 0, "origin": "viewport",
                            "x": round(x + info["dx"] * i / 12),
                            "y": round(y + info["dy"] * i / 12)}

                actions = [move(0), {"type": "pointerDown", "button": 0},
                           {"type": "pause", "duration": 70},
                           *(move(i) for i in range(1, 13)),
                           {"type": "pause", "duration": 100}, {"type": "pointerUp", "button": 0}]
                webdriver(8100, root + "/actions", {"actions": [{
                    "type": "pointer", "id": "finger", "parameters": {"pointerType": "touch"},
                    "actions": actions,
                }]})

            return serve("_build/site", capture, start, "upgrade", gesture, exports=True)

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

    def gpu_log(name):
        with (OUT / name).open("w") as log:
            try:
                subprocess.run(["xcrun", "simctl", "spawn", udid, "log", "show", "--style", "compact",
                                "--last", "20m", "--predicate",
                                'eventMessage CONTAINS[c] "GPUProcess" OR eventMessage CONTAINS[c] "GPU process"'],
                               stdout=log, stderr=subprocess.STDOUT, timeout=120, check=False)
            except subprocess.TimeoutExpired:
                print("GPU log collection timed out")

    gpu_requested = False

    def foreground(action, hidden):
        nonlocal gpu_requested
        if mode == "tablet" and action == "diagnose":
            gpu_log("gpu-before-slider.log" if (OUT / "tablet-stuck.png").exists() else "gpu-after-crop.log")
            return
        if mode == "upgrade" and action == "gpu" and not gpu_requested:
            gpu_requested = True
            pid = gpu_in_simulator(udid)
            print("Terminating simulator WebKit GPU once", udid, pid, flush=True)
            os.kill(pid, signal.SIGKILL)
            (OUT / "gpu-pid.txt").write_text(str(pid))
            return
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
        if mode == "upgrade":
            native(udid, screenshot, navigate, foreground)
        elif mode == "native":
            native(udid, screenshot, navigate)
        else:
            serve("_build/site", screenshot, navigate, mode, foreground)
    finally:
        if mode in ("canvas", "latest", "tablet", "oldest", "upgrade"):
            # If a frame disappears, correlate the screenshot with iOS GPU events.
            gpu_log("gpu.log")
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
    if role in ("desktop", "upgrade-desktop"):
        return desktop(role == "upgrade-desktop")
    devices = json.loads(sim("list", "devices", "available", "-j"))["devices"]
    (OUT / "devices.json").write_text(json.dumps(devices, indent=2))
    versions = sorted((r for r in devices if ".iOS-" in r and devices[r]), key=runtime_order)
    if role == "upgrade":
        release, model = {
            "se": ("18-5", "iPhone SE (3rd generation)"),
            "latest": ("26-2", "iPhone 17 Pro"),
            "tablet": ("26-2", "iPad Pro 11-inch (M5)"),
        }[os.environ["SAFARI_DEVICE"]]
        runtime = next(r for r in versions if r.endswith(".iOS-" + release))
        device = next(d for d in devices[runtime] if d["name"] == model)
        return simulator(runtime, device, "upgrade")
    small = role == "oldest" or (role == "upgrade" and os.environ.get("SAFARI_SE") == "1")
    primary = versions[0] if small else versions[-1]
    if role in ("tablet-upgrade", "tablet-fresh"):
        runtime = next(r for r in versions if r.endswith(".iOS-26-2"))
        ipad = next(d for d in devices[runtime] if d["name"] == "iPad Pro 11-inch (M5)")
        return simulator(runtime, ipad, "upgrade" if role == "tablet-upgrade" else "tablet")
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
    model = " SE" if small else " Pro"
    device = next((d for d in phones if d["name"].endswith(model) or model == " SE" and model in d["name"]), phones[0])
    simulator(primary, device, role)


if __name__ == "__main__":
    main()
