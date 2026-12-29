"""Exercise the deployed files with the system Chrome on a disposable Android emulator."""
from functools import partial
from hashlib import sha256
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Event, Thread
from time import monotonic, sleep
from urllib.request import urlopen
import json
import os
import re
import subprocess
import traceback
import xml.etree.ElementTree as ET

from playwright.sync_api import expect, sync_playwright

OUT = Path("evidence")
ROOT = Path("served")
URL = "http://localhost:8765/"
CHROME = "com.android.chrome"
landing = Event()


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
    for attempt in range(3):
        try:
            result = shell("uiautomator", "dump", "--compressed", path)
        except subprocess.CalledProcessError as e:
            # Run 52539570734: Android's UiAutomation crashed in a Binder call
            # while the picker closed. Never restart a failed browser.
            if e.returncode != 137 or attempt == 2 or not shell("pidof com.android.chrome || true"):
                raise
            print("UiAutomation exited 137, retrying the same window", name)
            sleep(2)
            continue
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
    shell("am", "start", "-W", "-a", "android.intent.action.VIEW", "-d", URL, "-p", CHROME)
    # FirstRunActivity took 31 s to respond on the slowest runner.
    sleep(45)
    # The accessibility bridge can return a null root at first boot. Use the
    # button centres measured on this exact Pixel 6 image in run 52525164164.
    shot("chrome-0")
    assert shell("wm", "size") == "Physical size: 1080x2400"
    assert "versionName=124.0.6367.219" in shell("dumpsys", "package", CHROME)
    assert "FirstRunActivity" in shell("dumpsys", "activity", "activities")
    shell("input", "tap", "540", "2093")  # Use without an account
    # The second dialog arrives after the first real navigation. The
    # landing page is empty under the dialog and has no tappable controls.
    assert landing.wait(60), "Chrome did not reach localhost"
    sleep(8)
    shot("chrome-1")
    shell("input", "tap", "592", "1749")  # No thanks (notifications)
    sleep(5)
    shot("chrome-2")
    info = json.load(urlopen("http://127.0.0.1:9222/json/version", timeout=10))
    print("Android CDP", info["Browser"], info["User-Agent"])
    assert "Android" in info["User-Agent"] and info["Browser"].startswith("Chrome/")


class Site(SimpleHTTPRequestHandler):
    def do_GET(self):
        del self.headers["If-Modified-Since"]
        super().do_GET()
        if self.path == "/":
            landing.set()

    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()


def tap(page, locator, x=.5, y=.5):
    locator.scroll_into_view_if_needed()
    box = locator.bounding_box()
    point = {"x": box["x"] + box["width"]*x, "y": box["y"] + box["height"]*y}
    cdp = page.context.new_cdp_session(page)
    try:
        cdp.send("Input.dispatchTouchEvent", {"type": "touchStart", "touchPoints": [point]})
        cdp.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
    finally:
        cdp.detach()
    return point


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
    visited = set()
    for i in range(7):
        nodes = ui(f"files-{i}")
        labels = tuple(n.get("text") or n.get("content-desc") for n in nodes)
        if labels in visited:
            raise RuntimeError("Picker did not advance")
        visited.add(labels)
        shot(f"files-{i}")
        # DocumentsUI describes the whole row as "1043.dng, 20.03 MB, …".
        # Tap the named file, not its separate Preview button.
        files = [n.get("content-desc", "") for n in nodes
                 if n.get("content-desc", "").split(",", 1)[0] == "1043.dng"]
        if choose(nodes, ["1043.dng", *files]):
            # DocumentsUI returns a single file directly. Don't attach an
            # accessibility client to the disappearing picker window.
            direct = any(n.get("package") == "com.google.android.documentsui" for n in nodes)
            break
        if not choose(nodes, ["Don’t allow", "Don't allow", "Media picker", "Files", "Files by Google", "Browse", "Browse…", "Browse...",
                              "Choose files", "Select files", "Downloads", "Download", "Show roots",
                              "Show internal storage", "More options"]):
            raise RuntimeError("No system file picker target")
    else:
        raise RuntimeError("Did not find 1043.dng")
    if not direct:
        nodes = ui("picked")
        if any(n.get("package") == CHROME for n in nodes):
            choose(nodes, ["No thanks"])
        else:
            choose(nodes, ["Open", "OPEN", "Done", "Select", "SELECT", "Add", "Add (1)"])
    # A numeric filename from Android is labelled with its EXIF capture time.
    ready(page, "20161227_150823.dng")
    shot("from-download")


def confirm_download(nodes, ext):
    # Chrome 124 asks about the extension on this locally generated DNG.
    if any(n.get("text") == "File might be harmful" for n in nodes):
        message = "Do you want to download 20161227_150823-moondng.dng anyway?"
        assert ext == ".dng" and any(n.get("package") == CHROME and n.get("text") == message for n in nodes)
        assert choose(nodes, ["Download anyway"])
    else:
        choose(nodes, ["No thanks", "Download", "Allow", "Save"])


def download(page, button, ext, step="", *, save_as="1043"):
    # Use Android's Download directory, not Playwright's download interception.
    directory = "/sdcard/Download"
    before = set(shell("ls", "-1", directory).splitlines())
    tap(page, button)
    if ext != ".json":
        page.locator("#saver").wait_for(state="hidden", timeout=160000)
    deadline = monotonic()+65
    prompt = monotonic()+1
    prompts = 0
    while monotonic() < deadline:
        fresh = set(shell("ls", "-1", directory).splitlines()) - before
        names = [name for name in fresh if not name.startswith(".") and not name.endswith(".crdownload")]
        if names:
            assert len(names) == 1, names
            name = names[0]
            local = Path("downloads") / (save_as + ext)
            local.parent.mkdir(exist_ok=True)
            local.unlink(missing_ok=True)
            adb("pull", f"{directory}/{name}", str(local), timeout=60)
            digest = sha256(local.read_bytes()).hexdigest()
            print("DOWNLOAD", name, ext, local.stat().st_size, digest)
            assert name.endswith(ext), name
            if save_as.startswith("camera-"):
                assert name == "7273.jpg", name
                shell("mv", f"{directory}/{name}", f"{directory}/{local.name}")
            if step:
                # Each next export should get the usual extension warning, not
                # an unrelated duplicate-name dialog. Keep every file on disk.
                assert name == {".jpg": "20161227_150823.jpg",
                                ".dng": "20161227_150823-moondng.dng"}[ext]
                subprocess.run(["cmp", local, Path("oracle") / local.name], check=True)
                shell("mv", f"{directory}/{name}", f"{directory}/{step}-{name}")
                print("PASS bytes", step, digest)
            return local
        if monotonic() >= prompt and prompts < 3:
            label = f"{step}download{ext}-{prompts}"
            nodes = ui(label)
            # Do not click any of the page's controls through accessibility.
            native = [n for n in nodes if n.get("resource-id") and
                      n.get("package") in {CHROME, "com.google.android.permissioncontroller",
                                           "com.android.permissioncontroller", "android"}]
            shot(label)
            if step and any(n.get("text") == "File might be harmful" for n in native):
                memory(step + "-prompt")
                # In the original failure this dialog stayed open for several seconds.
                if step in ("dng1", "dng4"):
                    sleep(10)
            confirm_download(native, ext)
            prompts += 1
            prompt = monotonic()+10
        page.wait_for_timeout(750)
    raise TimeoutError((ext, shell("ls", "-al", directory)))


def attach(pw):
    browser = pw.chromium.connect_over_cdp("http://127.0.0.1:9222", no_defaults=True, timeout=30000)
    ctx = browser.contexts[0]
    print("CDP tabs", [p.url for p in ctx.pages])
    page = next((p for p in ctx.pages if p.url.startswith(URL)), ctx.pages[0])
    page.set_default_timeout(30000)
    page.on("pageerror", lambda e: print("PAGE ERROR", e))
    page.on("crash", lambda p: print("RENDERER CRASH", p.url))
    page.on("console", lambda m: print(m.type, m.text[:300]) if m.type in ("warning", "error") else None)
    return page


def foreground(name, package):
    focus = [line.strip() for line in shell("dumpsys", "window", "displays").splitlines()
             if "mCurrentFocus=" in line]
    if not any("Window{" in line for line in focus):
        focus = [line.strip() for line in shell("dumpsys", "activity", "activities").splitlines()
                 if "topResumedActivity=" in line or "mResumedActivity:" in line]
    print(name, focus)
    shot(name)
    assert any(package in line for line in focus)


def resume_and_rotate(pw, page):
    # Playwright enables focus emulation even with no_defaults. Detach the
    # debugging client so Chrome can really go into the background.
    started = page.evaluate("""() => {
        const events = window.rehearsalVisibility = [];
        document.addEventListener('visibilitychange', () =>
            events.push([document.visibilityState, performance.now()]));
        return performance.timeOrigin;
    }""")
    page.context.browser.close()  # Disconnect CDP from the standalone Chrome.
    shell("input", "keyevent", "KEYCODE_HOME")
    sleep(3)
    foreground("background", "launcher")
    away = monotonic()
    sleep(61)
    foreground("background-end", "launcher")
    elapsed = monotonic()-away
    shell("am", "start", "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER",
          "-f", "0x10200000", "-p", CHROME)
    sleep(4)
    foreground("returned", CHROME)
    page = attach(pw)
    assert page.evaluate("performance.timeOrigin") == started
    changes = page.evaluate("window.rehearsalVisibility")
    print("Visibility changes", changes)
    assert not page.evaluate("document.hidden")
    adjusted(page)
    shot("resumed")
    print("PASS background", round(elapsed, 1), "s, same page")
    for rotation, orientation in [("1", "landscape"), ("0", "portrait")]:
        shell("wm", "user-rotation", "lock", rotation)
        until(page, "innerWidth > innerHeight" if rotation == "1" else "innerWidth < innerHeight")
        page.wait_for_timeout(1200)
        adjusted(page)
        shot(orientation)
        print("PASS", orientation, page.evaluate("[innerWidth,innerHeight]"))
    return page


def offline(page):
    until(page, "async () => !!(await caches.match('samples/2130.dng'))")
    # Prove that the same uncached URL works before cutting the host link.
    probe = """async () => {
        try { return (await fetch('/?probe', {cache:'no-store'})).ok }
        catch { return false }
    }"""
    assert page.evaluate(probe)
    print("PASS localhost network probe before disconnect")
    page.goto("about:blank")
    adb("reverse", "--remove", "tcp:8765")
    shell("cmd", "connectivity", "airplane-mode", "enable")
    shell("svc", "wifi", "disable")
    shell("svc", "data", "disable")
    try:
        page.wait_for_timeout(3000)
        state = open_site(page)
        reachable = page.evaluate(probe)
        print("OFFLINE", shell("cmd", "connectivity", "airplane-mode"),
              "network reachable", reachable, "navigator.onLine", page.evaluate("navigator.onLine"))
        assert state["cached"] and not reachable
        sample(page, "2130")
        shot("offline")
        print("PASS offline reopen, cached page and full-size sample")
    finally:
        adb("reverse", "tcp:8765", "tcp:8765")
        assert page.evaluate(probe)


def adjusted(page):
    ready(page, "20161227_150823.dng")
    track = page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)
    expect(track).to_have_attribute("aria-valuenow", "0.8")


def edit(page):
    field = page.locator('#adjust input[aria-label="Exposure"]')
    field.fill("0.8")
    field.press("Enter")
    adjusted(page)
    page.wait_for_timeout(700)
    shot("exposure")


def memory(label):
    # The package-name form of dumpsys meminfo misses isolated renderers.
    # Keep per-PID raw reports, thread names and a simultaneous guest snapshot.
    data = shell(f"log -t MoondngQA {label}; date; cat /proc/uptime /proc/meminfo; "
                 "grep '^oom_kill ' /proc/vmstat; ps -A -o PID,RSS,NAME | grep com.android.chrome; "
                 "ps -A -T -o PID,TID,NAME | grep -E 'CrRendererMain|DedicatedWorker|CrBrowserMain' || true")
    pids = re.findall(r"^\s*(\d+)\s+\d+\s+com\.android\.chrome\b", data, re.M)
    if len(pids) < 2:
        processes = shell("dumpsys activity processes | grep -F ':com.android.chrome' || true")
        data += "\n" + processes
        pids += re.findall(r"\s(\d+):com\.android\.chrome\b", processes)
    available = re.search(r"MemAvailable:\s+(\d+)", data)[1]
    print("MEM", label, "available KiB", available)
    with (OUT / f"mem-{label}.txt").open("w") as f:
        print(data, file=f, flush=True)
        for pid in dict.fromkeys(pids):
            report = shell("dumpsys", "meminfo", pid)
            print(report, file=f, flush=True)
            for line in report.splitlines():
                if "MEMINFO in pid" in line or "TOTAL PSS:" in line:
                    print(line.strip())


def series(page, button):
    start = page.evaluate("performance.timeOrigin")
    oracle = Path("oracle")
    oracle.mkdir()
    for action, ext in [("develop", "jpg"), ("convert", "dng")]:
        subprocess.run(["./cli", action, "site/samples/1043.dng", oracle / ("1043." + ext),
                        "--recipe", "downloads/1043.json"], check=True)
    for step in ("dng1", "jpg1", "dng2", "dng3", "dng4", "jpg2", "dng5", "dng6"):
        if not page.locator("#saver").is_visible():
            tap(page, page.locator("#export"))
        kind = step[:3]
        labels = ["DNG", "Lossless", "Include"] if kind == "dng" else ["JPEG", "Standard", "Full size"]
        for label in labels:
            tap(page, button(label))
        memory(step + "-before")
        download(page, button("Export"), "." + kind, step)
        page.wait_for_timeout(6000)  # Allow the five-second blob URL timer to run.
        memory(step + "-after")
        assert page.evaluate("performance.timeOrigin") == start
        adjusted(page)
    status = shell("cmd connectivity airplane-mode; ip -4 route get 8.8.8.8 2>&1; dumpsys connectivity")
    (OUT / "network-end.txt").write_text(status)
    print("NETWORK end", "navigator.onLine", page.evaluate("navigator.onLine"), status.splitlines()[:3])
    print("PASS same tab, 6 DNG and 2 JPEG")
    shot("after-series")


def export(page):
    saver = page.locator("#saver")

    def button(label):
        return saver.get_by_role("button", name=label, exact=True)

    tap(page, page.locator("#export"))
    for label in ["JPEG", "Standard", "Full size"]:
        tap(page, button(label))
    recipe = json.loads(download(page, button("Save recipe"), ".json").read_bytes())
    print("RECIPE", recipe["edits"]["exposure"], recipe["sampling"], recipe["format"],
          recipe["quality"], recipe["edge"])
    assert recipe["edits"]["exposure"] == 0.8 and recipe["sampling"]["touch"]
    assert (recipe["format"], recipe["quality"], recipe["edge"]) == ("jpg", 92, 0)
    if os.environ.get("PHASE") == "series":
        return series(page, button)
    download(page, button("Export"), ".jpg")
    tap(page, page.locator("#export"))
    for label in ["DNG", "Lossless", "Include"]:
        tap(page, button(label))
    download(page, button("Export"), ".dng")
    adjusted(page)
    shot("after-export")


def hold(page, kind):
    # Delay one real request, preserving its Worker, arguments and reply.
    page.evaluate("""kind => {
        const post = Worker.prototype.postMessage;
        Worker.prototype.postMessage = function(...args) {
            if (args[0].kind !== kind) return post.apply(this, args);
            Worker.prototype.postMessage = post;
            window.resumeRequest = () => {
                delete window.resumeRequest;
                post.apply(this, args);
            };
        };
    }""", kind)


def camera_export(page):
    camera = page.locator(".presets button:has(canvas)")
    expect(camera).to_be_enabled()
    expect(camera).to_have_attribute("aria-pressed", "false")
    hold(page, "cameraLook")
    tap(page, camera)
    expect(camera).to_have_class(re.compile(r"\bbusy\b"))
    tap(page, page.locator("#export"))
    quality = page.locator("#saver [role=slider][aria-label=Quality]")
    before = int(quality.get_attribute("aria-valuenow"))
    swipe(page, quality, .8, -.35, 0)
    after = int(quality.get_attribute("aria-valuenow"))
    assert before > after and page.evaluate("typeof resumeRequest === 'function'")
    pending = page.locator("#saver .heading button").is_disabled()
    save = page.locator("#saver .primary")
    save.evaluate("""el => el.addEventListener('click', () => {
        window.waited = el.disabled && !!document.querySelector('#saver .settings.running');
        resumeRequest();
    }, {once:true})""")
    first = download(page, save, ".jpg", save_as="camera-first")
    waited = page.evaluate("window.waited")
    print("CAMERA quality", before, "->", after, "pending after drag", pending, "running", waited)
    if not pending and camera.get_attribute("aria-pressed") != "true":
        # Negative control: get a stable reference even if the drag lost Camera.
        tap(page, camera)
    expect(camera).to_have_attribute("aria-pressed", "true", timeout=30000)
    tap(page, page.locator("#export"))
    expect(quality).to_have_attribute("aria-valuenow", str(after))
    second = download(page, save, ".jpg", save_as="camera-again")
    assert first.read_bytes() == second.read_bytes(), "first JPEG missed Camera"
    assert pending and waited, "export did not wait for Camera"
    print("PASS immediate Camera and second JPEG identical", first.stat().st_size,
          sha256(first.read_bytes()).hexdigest())
    shot("camera")


def cancel_auto(page):
    hold(page, "suggest")
    auto = page.locator("#section-light").get_by_role("button", name="Auto", exact=True)
    # Mark a single preview pixel to observe the next overview repaint. The
    # 1:1 detail has to resume itself once the waiting export is canceled.
    auto.evaluate("""button => {
        document.querySelector('#base').getContext('2d').clearRect(0,0,1,1);
        for (const id of ['#fit', '#full']) document.querySelector(id).click();
        button.click();
        document.querySelector('#export').click();
        document.querySelector('#saver .primary').click();
    }""")
    assert page.evaluate("typeof resumeRequest === 'function'")
    until(page, "document.querySelector('#base').getContext('2d').getImageData(0,0,1,1).data[3]")
    saver = page.locator("#saver")
    detail = page.locator("#detail")
    assert saver.locator(".settings.running").count() and not detail.is_visible()
    tap(page, saver.get_by_role("button", name="Cancel", exact=True))
    expect(saver).to_be_hidden()
    page.evaluate("resumeRequest()")
    expect(detail).to_be_visible(timeout=20000)
    state = detail.evaluate("""c => {
        const p=c.getContext('2d').getImageData((c.width-32)/2,(c.height-32)/2,32,32).data;
        const rgb=p.filter((v,i)=>i%4!==3);
        return [c.width,c.height,Math.min(...rgb),Math.max(...rgb),p[3]];
    }""")
    assert state[0] > 32 and state[1] > 32 and state[2] < state[3] and state[4] == 255, state
    expect(page.locator("#undo")).to_be_disabled()
    print("PASS 1:1 detail restored after canceling Auto export", state)
    shot("cancel-detail")


def gray(page):
    source = Path("4169.dng")
    assert source.is_file(), "verified #4169 unavailable"
    (ROOT / source).symlink_to(source.resolve())
    tap(page, page.locator("#language"))
    page.evaluate("""async () => {
        const data = new DataTransfer();
        const file = await fetch('/4169.dng');
        if (!file.ok) throw Error('missing #4169');
        data.items.add(new File([await file.blob()], '4169.dng', {type:'image/x-adobe-dng'}));
        document.documentElement.dispatchEvent(new DragEvent('drop', {dataTransfer:data}));
    }""")
    ready(page, "4169.dng")
    panel = page.locator("#section-white")
    picker = panel.get_by_role("button", name="吸管取灰")
    values = panel.get_by_role("slider")
    read = "els => els.map(el => el.getAttribute('aria-valuenow'))"
    before = values.evaluate_all(read)
    tap(page, picker)
    expect(picker).to_have_attribute("aria-pressed", "true")
    point = tap(page, page.locator("#base"), 932/4056, 2284/3040)
    notice = page.locator("#notice")
    expect(notice).to_contain_text("这里没法当作灰色", timeout=12000)
    expect(page.locator("#undo")).to_be_disabled()
    assert len(before) >= 2 and values.evaluate_all(read) == before
    print("PASS #4169", point, notice.text_content(), "white balance unchanged", before)
    shot("gray")


def swipe(page, track, start, dx, dy):
    # Send native touch input through Chrome. The browser arbitrates between
    # a slider drag and scrolling the panel, including pointercancel.
    track.scroll_into_view_if_needed()
    box = track.bounding_box()
    x = box["x"] + box["width"] * start
    y = box["y"] + box["height"] / 2
    cdp = page.context.new_cdp_session(page)
    try:
        for i in range(11):
            point = {"x": x + box["width"] * dx * i / 10, "y": y + dy * i / 10}
            cdp.send("Input.dispatchTouchEvent", {
                "type": "touchMove" if i else "touchStart", "touchPoints": [point]})
            page.wait_for_timeout(35)
        cdp.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})
    finally:
        cdp.detach()
    page.wait_for_timeout(450)


def touch_edits(page):
    track = page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)
    field = page.locator('#adjust input[aria-label="Exposure"]')
    track.scroll_into_view_if_needed()
    swipe(page, track, .5, .2, 0)
    value = track.get_attribute("aria-valuenow")
    assert abs(float(value)-2) < .08, value
    print("PASS touch exposure", value)
    top = track.bounding_box()["y"]
    swipe(page, track, .23, 0, -95)
    moved = top - track.bounding_box()["y"]
    expect(track).to_have_attribute("aria-valuenow", value)
    assert moved > 12, moved
    print("PASS vertical scroll", moved, "px, exposure unchanged", value)
    shot("scrolled")

    # Add a second photo without blurring the field first, as on file drop.
    field.fill("1.9")
    expect(field).to_be_focused()
    page.evaluate("""async () => {
        const data = new DataTransfer();
        const blob = await (await fetch("samples/1043.dng")).blob();
        data.items.add(new File([blob], "second.dng", {type:"image/x-adobe-dng"}));
        document.documentElement.dispatchEvent(new DragEvent("drop", {dataTransfer:data}));
    }""")
    ready(page, "second.dng")
    expect(track).to_have_attribute("aria-valuenow", "0")
    frames = page.locator("#strip .frame")
    expect(frames).to_have_count(2)
    tap(page, frames.first)
    ready(page, "7273.dng")
    expect(track).to_have_attribute("aria-valuenow", "1.9")
    print("PASS unsubmitted number on original after adding a photo")
    # Then switch with a finger, without Enter or an explicit blur.
    import number
    page.evaluate(number.LISTEN)
    assert number.trial(page, "8e33a0680-android-1", "android")
    hits = page.evaluate("""records.filter(e => e.trusted && e.photo === 'second.dng' &&
        (e.event === 'pointerdown' || e.event === 'click')).map(e => e.event)""")
    assert hits == ["pointerdown", "click"], hits
    print("PASS number 1.4 stayed on 7273 across touch switches, second stayed at 0")
    shot("switched")


def upgrade(page):
    # Keep the origin, tab, storage and service worker scope across deployments.
    old, new = Path("old"), Path("site")
    current = ROOT / "upgrade"

    def deploy(build):
        staging = ROOT / "staging"
        staging.symlink_to(build.resolve(), target_is_directory=True)
        staging.replace(current)

    def verify(build, tag):
        state = open_site(page, "upgrade", build)
        version = "v0.5.2" if build == old else "v0.6.0"
        assert version in state["version"]
        # The running code must match the document, even with a warm script cache.
        marker = page.evaluate("Function.prototype.toString.call(inspectionCanvas)")
        other = old if build == new else new
        assert marker in (build / "app.js").read_text() and marker not in (other / "app.js").read_text()
        labels = set(page.locator("#saver-body button").all_text_contents())
        assert labels & {"RAW data", "Standard", "DNG"} == ({"RAW data"} if build == old else {"Standard", "DNG"})
        sample(page, "1043")
        shot(tag)
        print("PASS", tag, version, "script", sha256(marker.encode()).hexdigest()[:16])

    def leave():
        until(page, "async () => (await navigator.serviceWorker.ready).waiting?.state === 'installed'")
        page.goto(URL)
        until(page, """async () => {
            const r = await navigator.serviceWorker.getRegistration('/upgrade/');
            return r.active?.state === 'activated' && !r.installing && !r.waiting;
        }""")

    deploy(old)
    verify(old, "previous")
    deploy(new)
    page.evaluate("async () => { await (await navigator.serviceWorker.ready).update() }")
    leave()
    verify(new, "upgraded")
    # The first new worker has both engines. Allow the mobile one to activate.
    leave()
    verify(new, "mobile")
    deploy(old)
    page.evaluate("async () => { await (await navigator.serviceWorker.ready).update() }")
    leave()
    verify(old, "rollback")


def open_and_export(pw, page):
    data = open_site(page)
    print("NETWORK start", "navigator.onLine", page.evaluate("navigator.onLine"))
    assert "v0.6.0" in data["version"] and data["worker"].endswith("sw.js?mobile")
    shot("home")
    sample(page, "2130")
    page.wait_for_timeout(3000)
    ready(page, "2130.dng")
    print("PASS large photo", os.environ["RAM"], "MiB")
    (OUT / "large-memory.txt").write_text(shell("dumpsys", "meminfo", CHROME))
    tap(page, page.locator("#home"))
    page.locator("#choose").wait_for()
    stage_input()
    system_file(page)
    print("PASS system picker")
    if os.environ["RAM"] == "4096":
        edit(page)
        if os.environ.get("PHASE") != "lifecycle":
            export(page)
        if os.environ.get("PHASE") == "series":
            return
        if os.environ.get("PHASE") != "release":
            page = resume_and_rotate(pw, page)
        offline(page)
    return page


def run(pw, page):
    if os.environ.get("PHASE") == "release":
        # A failed gesture must not prevent testing the deployment cycle.
        failures = []
        for check in (open_and_export, upgrade, cancel_auto, camera_export, touch_edits, gray):
            print("TEST", check.__name__)
            try:
                if check is open_and_export:
                    check(pw, page)
                    continue
                if check is not upgrade:
                    open_site(page)
                    if check is not gray:
                        sample(page, "7273")
                check(page)
            except Exception:
                traceback.print_exc()
                failures.append(check.__name__)
                shot("failure-" + check.__name__)
        assert not failures, failures
    else:
        page = open_and_export(pw, page)
        if not page or os.environ["RAM"] != "4096":
            return
        upgrade(page)
    status = shell("cmd connectivity airplane-mode; ip -4 route get 8.8.8.8 2>&1; dumpsys connectivity")
    (OUT / "network-end.txt").write_text(status)
    print("NETWORK end", status.splitlines()[:3])
    assert status.splitlines()[0].strip() == "enabled"


def main(run=run):
    ROOT.mkdir()
    (ROOT / "moondng").symlink_to(Path("site").resolve(), target_is_directory=True)
    (ROOT / "index.html").write_text("<title>Android test</title>Ready")
    with ThreadingHTTPServer(("127.0.0.1", 8765), partial(Site, directory=ROOT)) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            start_chrome()
            with sync_playwright() as pw:
                page = attach(pw)
                try:
                    run(pw, page)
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
            raise
        finally:
            server.shutdown()


if __name__ == "__main__":
    main()
