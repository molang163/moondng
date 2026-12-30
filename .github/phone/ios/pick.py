"""Select the same ProRAW in two native iOS pickers in Safari and plain WKWebView."""
from functools import partial
from hashlib import sha256
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from time import monotonic, sleep
from xml.etree import ElementTree
import json
import os
import re
import subprocess
import traceback

from test_safari import OUT, connect, sim, webdriver  # Pinned next/ios-safari runner.

HERE = Path(__file__).parent
SITE = Path("_build/site")
APP = "test.moondng.phone"


class Site(SimpleHTTPRequestHandler):
    """Only local measurement POSTs stay available after disconnecting the site."""
    def do_GET(self):
        if self.server.offline:
            self.send_error(503)
        elif self.path == "/network":
            self.send_response(204)
            self.end_headers()
        else:
            super().do_GET()

    def do_POST(self):
        assert self.path.startswith("/report?")
        case = self.path.split("?")[1]
        event = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        print("PAGE", case, event)
        self.server.events[case, event["step"]] = event
        self.send_response(204)
        self.end_headers()


def inject(folder):
    # The index is also cached by the site's own service worker. Use an inline,
    # read-only probe so an offline reopen doesn't need a new script request.
    index = folder / "index.html"
    page = index.read_text()
    script = (HERE.parent / "observe.js").read_text() + (HERE / "report.js").read_text()
    assert page.count("</body>") == 1 and "phoneProbe" not in page
    index.write_text(page.replace("</body>", "<script>" + script + "</script></body>"))


def find(nodes, pattern, kind=None):
    for node in nodes:
        # The application and its folder in Files are both named PhoneRaw.
        if node.tag in ("XCUIElementTypeApplication", "XCUIElementTypeNavigationBar"):
            continue
        if node.get("enabled") == "false" or node.get("visible") == "false":
            continue
        if kind and node.tag != "XCUIElementType" + kind:
            continue
        if any(re.fullmatch(pattern, node.get(k, ""), re.I) for k in ["label", "name"]):
            return node
    return None


def test(udid, root, server, host, route):
    case = host + "-" + route
    url = f"http://localhost:{server.server_port}/?{case}"
    offline = route == "Offline"
    server.offline = offline

    def event(step, timeout=60):
        end = monotonic() + timeout
        while (case, step) not in server.events:
            if (case, "error") in server.events:
                raise RuntimeError(server.events[case, "error"])
            if monotonic() >= end:
                raise TimeoutError(f"{case}: {step}")
            sleep(.3)
        return server.events[case, step]

    def tree(step):
        src = webdriver(8100, root + "/source")
        (OUT / f"{case}-{step}.xml").write_text(src)
        nodes = list(ElementTree.fromstring(src).iter())
        labels = [n.get("label") or n.get("name") for n in nodes if n.get("visible") == "true"]
        print("UI", case, step, list(dict.fromkeys(filter(None, labels)))[-32:])
        return nodes

    def wait_picker(step, choose):
        # Both system sheets can be present for tens of seconds before their
        # controls appear in XCUITest. Do not tap through a loading overlay.
        end = monotonic() + 135
        while True:
            nodes = tree(step)
            target = choose(nodes)
            if target is not None:
                return target
            if monotonic() >= end:
                raise TimeoutError(f"{case}: no selectable item in {step}")
            sleep(3)

    def shot(step):
        sim("io", udid, "screenshot", str(OUT / f"{case}-{step}.png"))

    def tap(node, fraction=.5):
        assert node is not None, "control missing"
        x = float(node.get("x")) + fraction * float(node.get("width"))
        y = float(node.get("y")) + .5 * float(node.get("height"))
        print("TAP", case, node.get("label"), node.get("name"), x, y)
        webdriver(8100, root + "/wda/tap", {"x": x, "y": y})
        sleep(1.6)

    if host == "Safari":
        sim("openurl", udid, url)
    else:
        sim("launch", "--terminate-running-process", udid, APP, url)
    try:
        opened = event("open", 35 if offline else 160)
    except TimeoutError:
        if not offline:
            raise
        shot("no-page")
        print("RESULT", case, "no offline reopen")
        return
    assert event("network")["online"] != offline
    if offline:
        assert opened.get("controller")
        shot("opened")
        print("RESULT", case, "new page controlled by SW with origin unavailable")
        return
    sleep(2)
    nodes = tree("opened")
    tap(find(nodes, "Choose photos", "Button"))
    menu = tree("menu")
    # Safari's one-time hint can consume the very first tap.
    if find(menu, "Photo Library|Photos|Choose Files?|Browse") is None:
        choose = find(menu, "Choose photos", "Button")
        if choose is not None:
            tap(choose)
            menu = tree("menu-again")
    shot("menu")
    if route == "Photos":
        option = find(menu, "Photo Library|Photos")
        if option is None and find(menu, "Choose Files?") is not None:
            print("RESULT", case, "no Photo Library option")
            return
        tap(option)

        def imported(nodes):
            # This iOS 26.2 simulator has six older stock photos. XCUITest
            # sometimes exposes only the photo frames, without their dates.
            match = find(nodes, r".*(?:2020|4264[.]dng|IMG_0007).*")
            if match is not None:
                return match
            tiles = [n for n in nodes if n.get("visible") == "true" and
                     n.tag.endswith(("Cell", "Image")) and 128 <= int(n.get("width")) <= 135
                     and 128 <= int(n.get("height")) <= 135]
            if len({(n.get("x"), n.get("y")) for n in tiles}) == 7:
                return min(tiles, key=lambda n: (int(n.get("y")), int(n.get("x"))))

        photo = wait_picker("photos", imported)
        shot("photos")
        tap(photo)
    else:
        tap(find(menu, "Choose Files?|Browse"))

        def next_item(nodes):
            for label in [r"4264(?:[.]dng)?", "PhoneRaw", "On My iPhone", "Browse", "Locations"]:
                item = find(nodes, label + r"(?:,.*)?")
                if item is not None:
                    return item

        for i in range(7):
            item = wait_picker("files-" + str(i), next_item)
            if find([item], r"4264(?:[.]dng)?(?:,.*)?") is not None:
                shot("files")
                tap(item)
                break
            tap(item)
        else:
            raise RuntimeError("Files never showed 4264.dng")
    if (case, "input") not in server.events:
        selected = tree("selection")
        shot("selection")
        accept = find(selected, r"(?:Add|Open|Done|Choose|Select|Confirm)(?: \(?1\)?(?: Photo| Item)?)?", "Button")
        if accept is not None and (case, "input") not in server.events:
            tap(accept)
    received = event("input")["file"]
    original = received["sha256"] == sha256((SITE / "samples/4264.dng").read_bytes()).hexdigest()
    print("SELECTED", case, received, "original", original)
    if not received["name"].lower().endswith((".dng", ".tif", ".tiff")):
        shot("skipped")
        assert route == "Photos" and (received["header"].startswith("ffd8") or
                                     "66747970" in received["header"]), received
        print("RESULT", case, "converted by picker, skipped by app")
        return
    assert route == "Photos" or original
    event("ready", 180)
    shot("ready")
    tap(find(tree("ready"), "Exposure", "Slider"), .6)
    event("adjusted", 60)
    shot("adjusted")
    tap(find(tree("adjusted"), r"Export(?: \(Ctrl\+E\))?", "Button"))
    dialog = tree("dialog")
    assert find(dialog, "JPEG", "Button") is not None
    data = Path.home() / "Library/Developer/CoreSimulator/Devices" / udid / "data"

    def images():
        return {f: f.stat().st_mtime_ns for f in data.rglob("*")
                if f.suffix.lower() in (".jpeg", ".jpg") and f.is_file()}

    # Another route may have downloaded a byte-identical file.
    before = images()
    tap(find(reversed(dialog), "Export", "Button"))
    exported = event("output", 220)["file"]
    assert exported["header"].startswith("ffd8") and exported["size"] > 100000
    sleep(1)
    nodes = tree("export")
    shot("export")
    download = find(nodes, "Download", "Button")
    if download is not None:
        tap(download)
    sleep(4)
    shot("after")
    saved = [str(f.relative_to(data)) for f, stamp in images().items()
             if before.get(f) != stamp and f.stat().st_size == exported["size"]
             and sha256(f.read_bytes()).hexdigest() == exported["sha256"]]
    print("RESULT", case, "original", original, "edited, JPEG generated, saved copies", saved)


def main():
    assert os.getenv("RUNNER_ENVIRONMENT") == "github-hosted"
    udid = json.loads((OUT / "device.json").read_text())["udid"]
    inject(SITE)
    command = ["xcodebuild", "-project", "_build/wda/WebDriverAgent.xcodeproj",
               "-scheme", "WebDriverAgentRunner", "-destination", "id=" + udid,
               "-derivedDataPath", "_build/wda-output", "-parallel-testing-enabled", "NO",
               "COMPILER_INDEX_STORE_ENABLE=NO", "test"]
    with (OUT / "wda.log").open("w") as log:
        driver = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT,
                                  env={**os.environ, "TEST_RUNNER_USE_IP": "127.0.0.1",
                                       "TEST_RUNNER_USE_PORT": "8100"})
    try:
        root = connect(driver, 8100, {"appium:shouldWaitForQuiescence": False, "appium:waitForIdleTimeout": 0}, 1100)
        failures = []
        with ThreadingHTTPServer(("127.0.0.1", 0), partial(Site, directory=SITE)) as server:
            server.events = {}
            Thread(target=server.serve_forever, daemon=True).start()
            for host in ["Safari", "WebView"]:
                for route in ["Photos", "Files", "Offline"]:
                    if route == "Photos" and (OUT / "addmedia-failed.txt").exists():
                        failures.append((host, "simctl addmedia"))
                        continue
                    try:
                        test(udid, root, server, host, route)
                    except Exception:
                        traceback.print_exc()
                        failures.append((host, route))
                        sim("io", udid, "screenshot", str(OUT / f"{host}-{route}-failure.png"))
                        bundle = "com.apple.mobilesafari" if host == "Safari" else APP
                        subprocess.run(["xcrun", "simctl", "terminate", udid, bundle], timeout=90)
            server.shutdown()
        assert not failures, failures
    finally:
        driver.terminate()
        try:
            driver.wait(timeout=30)
        except subprocess.TimeoutExpired:
            driver.kill()
            driver.wait()
        print((OUT / "wda.log").read_text()[-1200:])


if __name__ == "__main__":
    main()
