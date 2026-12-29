#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Open the gallery in Apple's Simulator, using its own Safari and WebDriver."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
import sys
from threading import Event, Thread
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

OUT = Path("_build/safari")


def sim(*args):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True, timeout=180)


def request(path, body=None, method=None):
    data = None if body is None else json.dumps(body).encode()
    req = Request("http://localhost:4444" + path, data, {"Content-Type": "application/json"}, method=method)
    try:
        with urlopen(req, timeout=180) as response:
            return json.load(response)["value"]
    except HTTPError as exc:
        raise RuntimeError(exc.read().decode()[:2000]) from exc


def wait(check, timeout=60):
    end = time.monotonic() + timeout
    last = None
    while time.monotonic() < end:
        try:
            result = check()
            if result:
                return result
        except URLError as error:
            last = error
        time.sleep(1)
    raise TimeoutError(str(last or check))


def openurl(url, udid):
    """If the hosted image rejects WebDriver, let the page report its canvas."""
    script = """
        <script>
          const problem = s => fetch("/issue", {method:"POST", body:String(s)});
          addEventListener("error", e => problem(e.message));
          addEventListener("unhandledrejection", e => problem(e.reason));
          setTimeout(() => problem(document.body.innerText.slice(0, 800)), 60000);
          const ready = setInterval(async () => {
            if (!document.documentElement.classList.contains("started")) return;
            clearInterval(ready);
            await fetch("/home", {method: "POST"});
            document.querySelector('.sample[data-sample="1043"]').click();
            const opened = setInterval(async () => {
              const c = document.querySelector('html.open:not(.waiting) #base');
              if (c && c.clientWidth && c.clientHeight && !document.querySelector('#export').disabled
                  && document.querySelector('#name').textContent === '1043.dng') {
                clearInterval(opened);
                await fetch("/sample", {method: "POST",
                  body: JSON.stringify([navigator.userAgent, c.width, c.height, c.clientWidth, c.clientHeight])});
              }
            }, 300);
          }, 300);
        </script>
    """
    path = Path("_build/site/probe.html")
    path.write_text(path.with_name("index.html").read_text().replace("</body>", script + "</body>"))
    # SpringBoard may tell simctl it timed out even while Safari launches.
    # Never click the sample twice if the first navigation reached the server.
    try:
        sim("openurl", udid, url + "probe.html")
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
        print("First Safari launch", exc)
        if not visited.wait(60):
            sim("io", udid, "screenshot", str(OUT / "launch.png"))
            subprocess.run(["xcrun", "simctl", "launch", udid, "com.apple.mobilesafari"], timeout=180)
            if not visited.wait(15):
                subprocess.run(["xcrun", "simctl", "openurl", udid, url + "probe.html"], timeout=180)
    if not opened.wait(300):
        raise TimeoutError("Safari did not confirm 1043.dng")


opened = Event()
visited = Event()


class Gallery(SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/probe.html":
            visited.set()
        super().do_GET()

    def do_POST(self):
        if self.path == "/issue":
            print("Safari:", self.rfile.read(int(self.headers["Content-Length"])).decode())
            self.send_response(204)
            self.end_headers()
            return
        if self.path not in ("/home", "/sample"):
            return self.send_error(404)
        if self.path == "/sample":
            report = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            print("Opened 1043.dng via simctl", report)
        sim("io", self.server.udid, "screenshot", str(OUT / (self.path[1:] + ".png")))
        self.send_response(204)
        self.end_headers()
        if self.path == "/sample":
            opened.set()


def check(url, udid, driver):
    caps = {"browserName": "Safari", "platformName": "iOS",
            "safari:useSimulator": True, "safari:deviceUDID": udid}
    try:
        def status():
            if driver.poll() is not None:
                raise RuntimeError(f"safaridriver exited with {driver.returncode}")
            return request("/status")
        print("WebDriver status", wait(status, 90))
        session = request("/session", {"capabilities": {"alwaysMatch": caps}})
    except (RuntimeError, OSError) as error:
        print("WebDriver unavailable, trying simctl", error)
        return openurl(url, udid)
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
        wait(lambda: js("return document.documentElement.classList.contains('started')"), 180)
        screenshot("home")
        js("document.querySelector('.sample[data-sample=\"1043\"]').click()")
        result = wait(lambda: js("""
          const c = document.querySelector('html.open:not(.waiting) #base')
          if (c && c.clientWidth && c.clientHeight && !document.querySelector('#export').disabled
              && document.querySelector('#name').textContent === '1043.dng')
            return [c.width, c.height, c.clientWidth, c.clientHeight]
        """), 180)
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
    handler = partial(Gallery, directory="_build/site")
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        server.udid = udid
        Thread(target=server.serve_forever, daemon=True).start()
        driver = subprocess.Popen(["safaridriver", "-p", "4444"])
        try:
            check(f"http://localhost:{server.server_port}/", udid, driver)
        except Exception:
            sim("io", udid, "screenshot", str(OUT / "error.png"))
            raise
        finally:
            server.shutdown()
            driver.terminate()
            try:
                driver.wait(timeout=10)
            except subprocess.TimeoutExpired:
                driver.kill()
                driver.wait()
            subprocess.run(["xcrun", "simctl", "shutdown", udid], timeout=120, check=False)


if __name__ == "__main__":
    main()
