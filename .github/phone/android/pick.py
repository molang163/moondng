"""Use the device's real Photo Picker and DocumentsUI, never set_input_files."""
from hashlib import sha256
from pathlib import Path
from time import sleep
from urllib.request import urlopen
import json
import traceback

import check  # Pinned next/android-chrome helpers. Guarded, disposable AVD only.

HOST = "test.moondng.phone"
SITE = check.URL + "moondng/"
OBSERVER = (Path(__file__).parents[1] / "observe.js").read_text()
# Native CLI reference for the same release, LG G4 +0.8 EV, Q92 full size.
# https://github.com/molang163/moondng/actions/runs/52606832265
JPEG = "b84e568ecd6a5ac20ba58f9b01e46609e8f94805814c63d5b4296e07379cf6ce"
PROBE = """async () => {
  try { return (await fetch('/?network', {cache:'no-store'})).ok }
  catch { return false }
}"""


def webview(pw):
    print(check.shell("am", "start", "-W", "-n", HOST + "/.MainActivity"))
    pid = check.shell("pidof", HOST)
    assert pid.isdecimal()
    check.adb("forward", "tcp:9223", "localabstract:webview_devtools_remote_" + pid)
    sleep(4)
    version = json.load(urlopen("http://127.0.0.1:9223/json/version", timeout=15))
    print("WEBVIEW", version)
    browser = pw.chromium.connect_over_cdp("ws://127.0.0.1:9223/devtools/browser",
                                           timeout=30000, no_defaults=True)
    page, = browser.contexts[0].pages
    assert "; wv)" in page.evaluate("navigator.userAgent")
    return page


def target(nodes, photos):
    if photos:
        # The freshly booted emulator contains exactly one media item.
        matches = [n.get("content-desc") for n in nodes
                   if n.get("package", "").endswith(".providers.media.module")
                   and n.get("content-desc", "").startswith("Photo taken on ")]
    else:
        matches = [n.get("content-desc") or n.get("text") for n in nodes
                   if n.get("package", "").endswith(".documentsui")
                   and (n.get("content-desc") or n.get("text") or "").split(",")[0] == "1043.dng"]
    assert len(matches) == 1, matches
    return matches[0]


def select(page, label, chrome, photos):
    def tree(name):
        name = label + "-" + name
        nodes = check.ui(name)
        check.shot(name)
        return nodes

    check.tap(page, page.locator("#choose"))
    sleep(2)
    if not chrome:
        assert check.choose(tree("host"), ["Photos" if photos else "Files"])
    if chrome and not photos:
        assert check.choose(tree("photos"), ["More options"])
        assert check.choose(tree("menu"), ["Browse…", "Browse..."])
    nodes = tree("picker")
    assert check.choose(nodes, [target(nodes, photos)])
    if photos and chrome and not page.evaluate("!!phoneProbe.input"):
        nodes = tree("selection")
        check.choose(nodes, ["Add (1)", "Add", "Done", "Select"])
    check.until(page, "!!(phoneProbe.input || phoneProbe.error)")
    file = page.evaluate("phoneProbe")
    print("INPUT", label, file)
    return file["input"]["sha256"] == sha256(Path("site/samples/1043.dng").read_bytes()).hexdigest()


def export(page, label, chrome):
    check.ready(page, "20161227_150823.dng")
    check.edit(page)
    check.shot(label + "-edit")
    check.tap(page, page.locator("#export"))
    saver = page.locator("#saver")
    for name in ["JPEG", "Standard", "Full size"]:
        check.tap(page, saver.get_by_role("button", name=name, exact=True))
    button = saver.get_by_role("button", name="Export", exact=True)
    filename = "/sdcard/Download/20161227_150823.jpg"
    if chrome:
        saved = check.download(page, button, ".jpg", save_as=label)
        assert sha256(saved.read_bytes()).hexdigest() == JPEG
        # Keep the host copy. Don't offer the new JPEG in the next photo picker.
        check.shell("rm", filename)
        print("SAVED", label, filename, JPEG)
    else:
        check.tap(page, button)
        saver.wait_for(state="hidden", timeout=160000)
        page.wait_for_timeout(7000)  # The app revokes the blob URL after 5 s.
        check.ui(label + "-save")
        locations = check.shell("ls -lR /sdcard/Download /sdcard/DCIM /sdcard/Pictures")
        print("WEBVIEW STORAGE", label, locations)
        assert ".jpg" not in locations.lower(), "WebView now saves a file, check its bytes"
    check.shot(label + "-result")
    check.until(page, "!!(phoneProbe.output || phoneProbe.error)")
    result = page.evaluate("phoneProbe")
    print("OUTPUT", label, result, page.locator("#notice").inner_text())
    assert result["output"]["sha256"] == JPEG
    print("RESULT", label, "adjusted, JPEG identical,",
          "saved in Download" if chrome else "no system download")


def exercise(page, chrome):
    host = "Chrome" if chrome else "WebView"
    response = page.goto(SITE)
    assert response.ok and response.body() == Path("site/index.html").read_bytes()
    page.locator("html.started").wait_for()
    print("OPEN", host, page.evaluate("[location.href, navigator.userAgent, innerWidth, innerHeight]"))
    page.evaluate(OBSERVER)
    photos = select(page, host + "-Photos", chrome, True)
    export(page, host + "-Photos", chrome)
    assert page.evaluate(PROBE)
    print("WORKER", host, page.evaluate("navigator.serviceWorker?.controller?.scriptURL"))
    page.goto("about:blank")
    check.adb("reverse", "--remove", "tcp:8765")
    try:
        try:
            state = check.open_site(page)
            assert state["cached"] and not page.evaluate(PROBE)
            print("OFFLINE", host, "fresh navigation from service worker, server unreachable")
            offline = True
        except Exception:
            traceback.print_exc()
            check.shot(host + "-offline-failure")
            check.adb("reverse", "tcp:8765", "tcp:8765")
            offline = False
            page.goto(SITE)
            page.locator("html.started").wait_for()
        page.evaluate(OBSERVER)
        files = select(page, host + "-Files", chrome, False)
        export(page, host + "-Files", chrome)
    finally:
        check.adb("reverse", "tcp:8765", "tcp:8765")
    print("CHECK", host, "photos original", photos, "files original", files, "offline", offline)
    assert photos and files and offline


def run(pw, page):
    check.stage_input()
    failures = []
    for host in ["WebView", "Chrome"]:
        try:
            exercise(webview(pw) if host == "WebView" else page, host == "Chrome")
        except Exception:
            traceback.print_exc()
            failures.append(host)
            check.shot(host + "-failure")
        finally:
            if host == "WebView":
                check.shell("am", "force-stop", HOST)
                check.shell("am", "start", "-W", "-a", "android.intent.action.VIEW",
                            "-d", check.URL, "-p", check.CHROME)
                page = check.attach(pw)
    assert not failures, failures


if __name__ == "__main__":
    check.main(run)
