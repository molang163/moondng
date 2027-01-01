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
            self.log_message("DROPPED GET %s", self.path)
            self.close_connection = True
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


def imported(nodes):
    # iOS 26.2 marks every tile as invisible in XCUITest, even when its
    # enclosing grid is visible. Use the dated tile's own frame in that grid.
    grid = find(nodes, "photos_sectioned_layout")
    if grid is not None:
        photos = [n for n in grid.iter("XCUIElementTypeImage")
                  if n.get("label", "").startswith("Photo, December 29, 2020,")]
        if len(photos) == 1:
            return photos[0]


def downloads(data):
    # Safari creates a new subdirectory for each download. A .download
    # package can contain a JPEG while the transfer is still in progress.
    files = {}
    for folder in data.rglob("Downloads"):
        for path in folder.rglob("*"):
            if path.suffix.lower() not in (".jpeg", ".jpg") or any(
                    part.endswith(".download") for part in path.parts):
                continue
            try:
                if path.is_file() and not path.is_symlink():
                    stat = path.stat()
                    files[path] = (stat.st_ino, stat.st_mtime_ns, stat.st_size)
            except FileNotFoundError:
                continue  # Safari moved it during the scan.
    return files


def check_download(data, before, case):
    # The page can stop reporting after Safari's native confirmation. Read
    # the saved file independently, even if the output POST never arrives.
    expected = (SITE.parent / "expected.jpg").read_bytes()
    assert expected.startswith(b"\xff\xd8") and expected.endswith(b"\xff\xd9") and len(expected) > 100000
    print("CLI", case, len(expected), sha256(expected).hexdigest())
    end = monotonic() + 120
    while True:
        for path, stamp in downloads(data).items():
            if before.get(path) == stamp:
                continue
            try:
                content = path.read_bytes()
            except FileNotFoundError:
                continue
            print("DOWNLOAD", case, path.relative_to(data), len(content), sha256(content).hexdigest())
            if content == expected:
                (OUT / f"{case}.jpg").write_bytes(content)
                print("RESULT", case, "new download byte-identical to native CLI")
                return
            before[path] = stamp
        if monotonic() >= end:
            raise TimeoutError(f"{case}: no new JPEG matching the CLI in Downloads")
        sleep(3)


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

    def wait_picker(step, choose, *, stop_on_input=False):
        # Both system sheets can be present for tens of seconds before their
        # controls appear in XCUITest. Do not tap through a loading overlay.
        end = monotonic() + 135
        while True:
            nodes = tree(step)
            if stop_on_input and (case, "input") in server.events:
                return None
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
        # Files may briefly expose only the underlying page after a tap.
        # Some pickers finish without a confirmation button.
        confirm = r"(?:Add|Open|Done|Choose|Select|Confirm)(?: \(?1\)?(?: Photo| Item)?)?"
        accept = wait_picker("selection", lambda nodes: find(nodes, confirm, "Button"),
                             stop_on_input=True)
        shot("selection")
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
    adjusted = event("adjusted", 60)
    check_files = host == "Safari" and route == "Files"
    if check_files:
        assert adjusted["ev"] == 1 and adjusted["sum"] > adjusted["first"], adjusted
    shot("adjusted")
    tap(find(tree("adjusted"), r"Export(?: \(Ctrl\+E\))?", "Button"))
    dialog = tree("dialog")
    for setting in ["JPEG", "Full size", "Standard"]:
        assert find(dialog, setting, "Switch").get("value") == "1"
    assert float(find(dialog, "Quality", "Slider").get("value")) == 92
    data = Path.home() / "Library/Developer/CoreSimulator/Devices" / udid / "data"

    def images():
        return {f: f.stat().st_mtime_ns for f in data.rglob("*")
                if f.suffix.lower() in (".jpeg", ".jpg") and f.is_file()}

    # Another route may have downloaded a byte-identical file.
    before = downloads(data) if check_files else images()
    tap(find(reversed(dialog), "Export", "Button"))
    if host == "Safari":
        # Safari pauses the page (including its measurement POST) while
        # the native View / Download sheet is waiting for an answer.
        download = wait_picker("confirm", lambda nodes: find(nodes, "Download"))
        shot("confirm")
        tap(download)
        if check_files:
            check_download(data, before, case)
            shot("after")
            print("PAGE output received by disk check:", (case, "output") in server.events)
            return
    exported = event("output", 220)["file"]
    assert exported["header"].startswith("ffd8") and exported["size"] > 100000
    sleep(1)
    tree("export")
    shot("export")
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
               "-scheme", "WebDriverAgentRunner", "-destination", "platform=iOS Simulator,id=" + udid,
               "-destination-timeout", "180",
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
                    if os.getenv("SAFARI_FILES_ONLY") == "true" and (host, route) != ("Safari", "Files"):
                        continue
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
