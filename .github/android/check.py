"""Exercise the deployed files with the system Chrome on a disposable Android emulator."""
from functools import partial
from hashlib import sha256
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from time import monotonic, sleep
from urllib.request import urlopen
import json
import os
import re
import subprocess
import xml.etree.ElementTree as ET

from playwright.sync_api import expect, sync_playwright

OUT = Path("evidence")
ROOT = Path("served")
URL = "http://localhost:8765/"
CHROME = "com.android.chrome"


def adb(*args, timeout=20, input=None):
    if os.getenv("GITHUB_ACTIONS") != "true" or os.getenv("ANDROID_SERIAL") != "emulator-5554":
        raise RuntimeError("Needs a disposable Android emulator on GitHub Actions")
    return subprocess.check_output(["adb", "-s", "emulator-5554", *args], timeout=timeout, input=input)


def shell(*args):
    return adb("shell", *args).decode().strip()


def shot(name):
    # Capture from the host, outside the guest graphics mapper.
    before = set(OUT.glob("Screenshot*.png"))
    result = adb("emu", "screenrecord", "screenshot", str(OUT.resolve()))
    files = set(OUT.glob("Screenshot*.png")) - before
    if len(files) == 1:
        files.pop().rename(OUT / f"{name}.png")
    else:
        print("Screenshot", name, result)


def ui(name):
    # Read the foreground Android window, not the DOM of a simulated picker.
    path = f"/data/local/tmp/{name}.xml"
    for _ in range(3):
        result = shell("uiautomator", "dump", "--compressed", path)
        if "dumped to" in result:
            break
        sleep(2)
    else:
        raise RuntimeError(f"No accessibility tree for {name}: {result}")
    xml = adb("exec-out", "cat", path)
    (OUT / f"{name}.xml").write_bytes(xml)
    nodes = list(ET.fromstring(xml).iter("node"))
    print(name, {n.get("package") for n in nodes},
          [n.get("text") or n.get("content-desc") for n in nodes if n.get("text") or n.get("content-desc")][:24])
    return nodes


def choose(nodes, labels):
    for label in labels:
        for n in nodes:
            if label not in (n.get("text"), n.get("content-desc")) or n.get("enabled") == "false":
                continue
            x, y, x2, y2 = map(int, re.findall(r"\d+", n.get("bounds")))
            print("Android tap", label, n.get("bounds"))
            shell("input", "tap", str((x+x2)//2), str((y+y2)//2))
            sleep(1)
            return True
    return False


def start_chrome():
    shell("am", "start", "-a", "android.intent.action.VIEW", "-d", URL, "-p", CHROME)
    sleep(10)
    for i in range(8):
        nodes = ui(f"chrome-{i}")
        shot(f"chrome-{i}")
        if choose(nodes, ["Use without an account", "Continue without an account", "Use without an account and continue",
                          "No thanks", "Not now", "Skip", "Don't allow", "Don’t allow",
                          "Accept & continue", "Got it", "More", "Continue"]):
            continue
        if any(n.get("resource-id", "").endswith(("/url_bar", "/toolbar", "/compositor_view_holder"))
               for n in nodes):
            break
        raise RuntimeError("Unexpected first-run Android screen")
    info = json.load(urlopen("http://127.0.0.1:9222/json/version", timeout=10))
    print("Android CDP", info["Browser"], info["User-Agent"])
    assert "Android" in info["User-Agent"] and info["Browser"].startswith("Chrome/")


class Site(SimpleHTTPRequestHandler):
    def do_GET(self):
        del self.headers["If-Modified-Since"]
        super().do_GET()

    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()


def tap(page, locator):
    locator.scroll_into_view_if_needed()
    box = locator.bounding_box()
    point = {"x": box["x"] + box["width"]/2, "y": box["y"] + box["height"]/2}
    cdp = page.context.new_cdp_session(page)
    try:
        cdp.send("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [point]})
        cdp.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
    finally:
        cdp.detach()


def until(page, expression, arg=None, timeout=35):
    # wait_for_function uses eval in the page, blocked by the deployed CSP.
    end = monotonic()+timeout
    while not page.evaluate(expression, arg):
        if monotonic() > end:
            raise TimeoutError(expression)
        page.wait_for_timeout(200)


def open_site(page, subpath="moondng", folder=Path("site")):
    reply = page.goto(URL + subpath + "/")
    assert reply.ok and reply.body() == (folder / "index.html").read_bytes()
    page.locator("html.started").wait_for()
    until(page, "!!navigator.serviceWorker.controller")
    data = page.evaluate("""() => ({url: location.href, secure:isSecureContext,
        touch:navigator.maxTouchPoints, width: innerWidth, height: innerHeight,
        worker:navigator.serviceWorker.controller.scriptURL, ram:navigator.deviceMemory,
        version:document.querySelector('footer').textContent})""")
    print("OPEN", data, "served by SW", reply.from_service_worker)
    assert data["secure"] and data["touch"] > 0
    data["cached"] = reply.from_service_worker
    return data


def ready(page, name):
    page.locator("html.open:not(.waiting) #base:visible").wait_for(timeout=100000)
    expect(page.locator("#export")).to_be_enabled()
    expect(page.locator("#name")).to_have_text(name)
    state = page.evaluate("""() => {
        const c=document.querySelector('#base'), g=c.getContext('2d');
        const values=[];
        for(let j=1;j<10;j++) for(let i=1;i<10;i++)
          values.push(...g.getImageData(c.width*i/10,c.height*j/10,1,1).data.slice(0,3));
        return [c.width,c.height,Math.min(...values),Math.max(...values),
          sessionStorage.getItem('moondng-processing'),document.querySelector('#notice').innerText];
    }""")
    print("PHOTO", name, state)
    assert state[0] > 1 and state[1] > 1 and state[3]-state[2] > 30


def sample(page, number):
    start = monotonic()
    tap(page, page.locator(f'.sample[data-sample="{number}"]'))
    ready(page, f"{number}.dng")
    print("OPENED", number, round(monotonic()-start, 2), "s")
    shot(f"sample-{number}")


def stage_input():
    # Use the system Downloads collection so the picker can see the new file.
    source = Path("site/samples/1043.dng").read_bytes()
    uri = "content://media/external_primary/downloads"
    print(shell("content", "insert", "--uri", uri, "--bind", "_display_name:s:1043.dng",
                "--bind", "mime_type:s:image/x-adobe-dng", "--bind", "relative_path:s:Download/"))
    rows = shell("content", "query", "--uri", uri, "--projection", "_id:_display_name:relative_path")
    print("DOWNLOADS", rows)
    entry, = [line for line in rows.splitlines() if "1043.dng" in line]
    uri += "/" + re.search(r"_id=(\d+)", entry)[1]
    adb("shell", "-T", "content", "write", "--uri", uri, input=source, timeout=60)
    saved = adb("exec-out", "content", "read", "--uri", uri, timeout=60)
    assert saved == source, (len(saved), len(source))
    print("INPUT", uri, len(saved), sha256(saved).hexdigest(), shell("ls", "-l", "/sdcard/Download"))


def system_file(page):
    tap(page, page.locator("#choose"))
    sleep(2)
    for i in range(7):
        nodes = ui(f"files-{i}")
        shot(f"files-{i}")
        if choose(nodes, ["1043.dng", "1043"]):
            break
        if not choose(nodes, ["Don’t allow", "Don't allow", "Media picker", "Files", "Files by Google", "Browse", "Browse…", "Browse...",
                              "Choose files", "Select files", "Downloads", "Download", "Show roots",
                              "Show internal storage", "More options"]):
            raise RuntimeError("No system file picker target")
    else:
        raise RuntimeError("Did not find 1043.dng")
    nodes = ui("picked")
    if not any(n.get("package") == CHROME for n in nodes):
        choose(nodes, ["Open", "OPEN", "Done", "Select", "Add", "Add (1)"])
    # A numeric filename from Android is labelled with its EXIF capture time.
    ready(page, "20161227_150823.dng")
    shot("from-download")


def run(page):
    data = open_site(page)
    assert "v0.6.0" in data["version"] and data["worker"].endswith("sw.js?mobile")
    shot("home")
    sample(page, "2130")
    page.wait_for_timeout(3000)
    ready(page, "2130.dng")
    print("PASS large photo", os.environ["RAM"], "MiB")
    tap(page, page.locator("#home"))
    page.locator("#choose").wait_for()
    stage_input()
    system_file(page)
    print("PASS system picker")


def main():
    ROOT.mkdir()
    (ROOT / "moondng").symlink_to(Path("site").resolve(), target_is_directory=True)
    (ROOT / "index.html").write_text("<title>Android test</title>Ready")
    with ThreadingHTTPServer(("127.0.0.1", 8765), partial(Site, directory=ROOT)) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            start_chrome()
            with sync_playwright() as pw:
                browser = pw.chromium.connect_over_cdp("http://127.0.0.1:9222", no_defaults=True, timeout=30000)
                ctx = browser.contexts[0]
                print("CDP tabs", [p.url for p in ctx.pages])
                page = next((p for p in ctx.pages if p.url.startswith(URL)), ctx.pages[0])
                page.set_default_timeout(30000)
                page.on("pageerror", lambda e: print("PAGE ERROR", e))
                page.on("crash", lambda p: print("RENDERER CRASH", p.url))
                page.on("console", lambda m: print(m.type, m.text[:300]) if m.type in ("warning", "error") else None)
                try:
                    run(page)
                except Exception:
                    if not page.is_closed():
                        try:
                            print("FAIL state", page.evaluate("""[location.href,document.documentElement.className,
                                ...['#name','#notice','#load-message','#busy'].map(s=>document.querySelector(s)?.innerText)]"""))
                        except Exception as e:
                            print("page unavailable", e)
                    raise
        except Exception:
            shot("failure")
            if (OUT / "chrome-0.xml").exists():
                ui("failure")
            raise
        finally:
            server.shutdown()


if __name__ == "__main__":
    main()
