#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Open the gallery in Apple's Simulator, using its own Safari and WebDriver."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from threading import Thread
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

OUT = Path("_build/safari")


def sim(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True, timeout=180)


def request(path, body=None, method=None):
    data = None if body is None else json.dumps(body).encode()
    req = Request("http://127.0.0.1:4444" + path, data, {"Content-Type": "application/json"}, method=method)
    try:
        with urlopen(req, timeout=100) as response:
            return json.load(response)["value"]
    except HTTPError as exc:
        raise RuntimeError(exc.read().decode()[:2000]) from exc


def wait(check, timeout=60):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        try:
            result = check()
            if result:
                return result
        except URLError:
            pass
        time.sleep(0.3)
    raise TimeoutError(str(check))


def check(url, udid):
    wait(lambda: request("/status"), 10)
    caps = {"browserName": "Safari", "platformName": "iOS",
            "safari:useSimulator": True, "safari:deviceUDID": udid}
    session = request("/session", {"capabilities": {"alwaysMatch": caps}})
    print(session)
    root = "/session/" + session["sessionId"]

    def js(script):
        return request(root + "/execute/sync", {"script": script, "args": []})

    def screenshot(name):
        time.sleep(0.5)
        sim("io", udid, "screenshot", str(OUT / (name + ".png")))

    try:
        request(root + "/url", {"url": url})
        print(js("return [navigator.userAgent, innerWidth, innerHeight]"))
        wait(lambda: js("return document.documentElement.classList.contains('started')"))
        screenshot("home")
        js("document.querySelector('.sample[data-sample=\"1043\"]').click()")
        result = wait(lambda: js("""
          const c = document.querySelector('html.open:not(.waiting) #base')
          if (c && c.clientWidth && c.clientHeight && !document.querySelector('#export').disabled
              && document.querySelector('#name').textContent === '1043.dng')
            return [c.width, c.height, c.clientWidth, c.clientHeight]
        """), 90)
        print("Opened 1043.dng", result)
        screenshot("sample")
    except Exception:
        print(js("return [document.documentElement.className,document.body.innerText.slice(0, 800)]"))
        raise
    finally:
        request(root, method="DELETE")


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    devices = json.loads(sim("list", "devices", "available", "-j"))["devices"]
    (OUT / "devices.json").write_text(json.dumps(devices, indent=2))
    runtimes = [r for r in devices if ".iOS-" in r and devices[r]]
    runtime = max(runtimes, key=lambda r: tuple(map(int, r.split("-")[1:])))
    phone = next(d for d in devices[runtime] if d["name"].startswith("iPhone") and d["name"].endswith(" Pro"))
    udid = phone["udid"]
    print(runtime, phone["name"], udid)
    sim("bootstatus", udid, "-b")
    handler = partial(SimpleHTTPRequestHandler, directory="_build/site")
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        driver = subprocess.Popen(["safaridriver", "-p", "4444"])
        try:
            check(f"http://localhost:{server.server_port}/", udid)
        except Exception:
            sim("io", udid, "screenshot", str(OUT / "error.png"))
            raise
        finally:
            driver.terminate()
            driver.wait(timeout=10)
            server.shutdown()
            sim("shutdown", udid)


if __name__ == "__main__":
    main()
