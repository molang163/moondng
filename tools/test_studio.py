#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Drive the offline studio through its controls and decode the actual downloads."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

import imagecodecs
import numpy as np
from PIL import Image
from playwright.sync_api import expect, sync_playwright
import tifffile

from test_cli import RECIPE, fixture
from verify_multicolor import bayer, write as write_cfa
from verify_opcodes import write as write_linear
from verify_render import read_ppm16

ROOT = Path(__file__).resolve().parents[1]
SAMPLE = ROOT / "examples/7280.dng"


def browser_arguments(parser):
    parser.add_argument("--engine", choices=("chromium", "webkit", "firefox"), default="chromium")
    parser.add_argument("--browser", help="executable for the selected Playwright engine")


def browser_options(args, *, limit_memory=False):
    executable = args.browser
    flags = []
    if args.engine == "chromium":
        executable = executable or shutil.which("google-chrome-stable")
        flags = ["--disable-gpu", "--disable-background-networking"]
        if limit_memory:
            # 32 x 64 KiB is just under the size of the bundled DNG.
            flags.append("--js-flags=--wasm-max-mem-pages=32")
    return dict(executable_path=executable, args=flags)


def viewport_options(engine, mobile):
    size = (363, 690) if mobile else (1366, 836)
    # Firefox can emulate a coarse pointer, but has no mobile viewport mode.
    return dict(has_touch=mobile, is_mobile=mobile and engine != "firefox",
                device_scale_factor=3.5 if mobile else 1,
                viewport=dict(zip(("width", "height"), size)))


def new_page(browser, errors, *, mobile=False):
    ctx = browser.new_context(offline=True, locale="en-US", **viewport_options(browser.browser_type.name, mobile))
    page = ctx.new_page()
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.on("console", lambda e: errors.append(e.text) if e.type == "error" else None)
    page.on("request", lambda r: errors.append(r.url) if r.url.startswith(("http:", "https:")) else None)
    return page


def open_page(browser, path, errors, *, mobile=False):
    page = new_page(browser, errors, mobile=mobile)
    page.goto(path.resolve().as_uri())
    page.locator("html.started").wait_for()
    return page


def ready(page):
    page.locator("html.open:not(.waiting) #base:visible").wait_for()
    expect(page.locator("#export")).to_be_enabled()


def drag(page, start, end, held=None):
    page.mouse.move(*start)
    page.mouse.down()
    page.mouse.move(*end, steps=9)
    if held:
        held()
    page.mouse.up()


def expose(page, panel, amount):
    track = page.locator(panel).get_by_role("slider", name="Exposure", exact=True)
    track.scroll_into_view_if_needed()
    box = track.bounding_box()
    y = box["y"] + box["height"] / 2
    center = box["x"] + 0.5 * box["width"]
    drag(page, (center, y), (center + amount / 10 * box["width"], y))
    value = float(track.get_attribute("aria-valuenow"))
    if abs(value - amount) > 0.06:
        raise ValueError(f"exposure did not follow the pointer: {value} vs {amount}")


def download(page, format_name=None, bits=None, *, option=None):
    page.locator("#export").click()
    box = page.locator("#saver")
    if format_name:
        box.get_by_role("button", name=format_name, exact=True).click()
    if option:
        box.get_by_role("button", name=option, exact=True).click()
    if bits:
        box.get_by_role("button", name=f"{bits}-bit", exact=True).click()
    with page.expect_download(timeout=60000) as dl:
        box.get_by_role("button", name="Export", exact=True).click()
    expect(page.locator("#notice")).to_contain_text(dl.value.suggested_filename)
    expect(page.locator("#notice button")).to_have_count(0)
    return dl.value.path()


def full_size(page, rgb, raw):
    """Check the unedited Sigma photograph before cropping or moving any sliders."""
    height, width, _ = rgb.shape
    for bits in (8, 16):
        ppm = download(page, "PPM", bits)
        with Image.open(ppm) as image:
            if (image.format, image.mode, image.size) != ("PPM", "RGB", (width, height)):
                raise ValueError(f"PPM{bits}: got {image.format} {image.mode} {image.size}")
            image.load()
            # Pillow reduces 16-bit RGB to eight bits. Read the full big-endian
            # samples too, and reject a 16-bit payload when we requested eight.
            if bits == 8 and ppm.stat().st_size != len(f"P6\n{width} {height}\n255\n") + rgb.size:
                raise ValueError("expected an 8-bit PPM payload")
            pixels = np.asarray(image) if bits == 8 else read_ppm16(ppm, width, height)
        # The native AHD reference and Wasm scene round at most one RGB16
        # code apart. RGB8 quantization can contribute another 128 codes.
        delta = np.abs(pixels.astype(np.int32) * (257 if bits == 8 else 1) - rgb).max()
        if delta > (129 if bits == 8 else 1):
            raise ValueError(f"PPM{bits}: max RGB16 difference from native AHD is {delta}")
        png = imagecodecs.png_decode(download(page, "PNG", bits).read_bytes())
        if png.dtype != (np.uint8 if bits == 8 else np.uint16) or png.shape != rgb.shape:
            raise ValueError(f"PNG{bits}: got {png.dtype} {png.shape}")
        np.testing.assert_array_equal(png, pixels, err_msg=f"PNG{bits} differs from PPM{bits}")

    if download(page, "Data").read_bytes() != raw:
        raise ValueError("RAW download differs from native sensor samples")

    # JPEG is lossy. Compare the RGB means of 24 x 15 patches across #7280.
    def patches(values):
        return values.reshape(15, 72, 24, 80, 3).mean(axis=(1, 3))

    with Image.open(download(page, "JPEG")) as image:
        if (image.format, image.mode, image.size) != ("JPEG", "RGB", (width, height)):
            raise ValueError(f"JPEG: got {image.format} {image.mode} {image.size}")
        delta = np.abs(patches(np.asarray(image)) - patches(rgb) / 257).max()
        if delta > 3:
            raise ValueError(f"JPEG: max RGB patch difference from native AHD is {delta:.2f}")
    print(f"PPM/PNG 8/16-bit RGB {width}x{height}, JPEG max patch error {delta:.2f}, RAW {len(raw)} bytes")


def jpeg(page, format_name=None):
    with Image.open(download(page, format_name)) as image:
        if image.format != "JPEG" or image.size != (1080, 1080):
            raise ValueError(f"wrong format or crop: {image.format} {image.size}")
        return np.array(image.convert("RGB"), dtype=np.int16)


def open_with_preview(page, photo):
    """Keep the real preview on screen for at least one animation frame."""
    page.evaluate("""() => {
        const post = Worker.prototype.postMessage, pending = [];
        Worker.prototype.postMessage = function(...args) {
            if (args[0].kind === "open") pending.push(() => post.apply(this, args));
            else post.apply(this, args);
        };
        window.resumeOpen = () => {
            Worker.prototype.postMessage = post;
            pending.forEach(send => send());
        };
    }""")
    page.locator("#file").set_input_files(photo)
    page.locator("html.waiting #base:visible").evaluate("""canvas => {
        const frames = window.previewFrames = [];
        function measure() {
            const {x, y, width, height} = canvas.getBoundingClientRect();
            frames.push([x, y, width, height]);
            if (document.documentElement.classList.contains("waiting")) requestAnimationFrame(measure);
        }
        measure();
        requestAnimationFrame(resumeOpen);
    }""", timeout=5000)
    ready(page)
    frames = page.evaluate("() => new Promise(done => requestAnimationFrame(() => done(previewFrames)))")
    if len(frames) < 2 or any(box != frames[0] for box in frames):
        raise ValueError(f"photo moved between preview and render: {set(map(tuple, frames))}")


def unedited_dng(page, source, expected):
    page.locator("#home").click()
    page.locator("#file").set_input_files(source)
    ready(page)
    if download(page, "DNG", option="Smaller").read_bytes() != expected:
        raise ValueError("the unedited DNG preview differs from native convert")


def studio_files(page, html, cli):
    """Exercise the full HDR and editable DNG downloads through the export dialog."""
    picker = page.locator("#file")
    picker.set_input_files(SAMPLE)
    ready(page)
    smaller = download(page, "DNG", option="Smaller").read_bytes()
    notice = page.locator("#notice")
    expect(notice).to_contain_text("20240229_191021-moondng.dng")
    expect(notice).to_contain_text("Lossless came out smaller for this photo, so it was saved that way.")
    if download(page, "DNG", option="Lossless").read_bytes() != smaller:
        raise ValueError("Smaller did not use the lossless DNG for the Sigma sample")
    expect(notice).not_to_contain_text("Lossless came out smaller")
    original = download(page, "JPEG").read_bytes()
    expose(page, "#adjust", 0.8)
    edited = download(page, "JPEG").read_bytes()
    if original == edited:
        raise ValueError("exposure did not change the JPEG")
    hdr = download(page, "JPEG", option="HDR").read_bytes()
    # Decode the two JPEGs independently so that a missing or grayscale
    # gain map cannot pass just because an SDR viewer shows the base.
    boundary = hdr.rfind(b"\xff\xd9\xff\xd8")
    if boundary < 0 or b"hdrgm:GainMapMax" not in hdr:
        raise ValueError("missing Ultra HDR gain map")
    with Image.open(BytesIO(edited)) as plain, Image.open(BytesIO(hdr)) as base:
        np.testing.assert_array_equal(np.asarray(base), np.asarray(plain), err_msg="HDR changed the base JPEG")
    with Image.open(BytesIO(hdr[boundary + 2:])) as gain:
        gain.load()
        if gain.mode != "RGB" or gain.size != (480, 270):
            raise ValueError(f"unexpected gain map {gain.mode} {gain.size}")

    with tempfile.TemporaryDirectory() as folder:
        photo = Path(folder) / "copy.dng"
        shutil.copyfile(download(page, "DNG", option="Include"), photo)
        open_with_preview(page, photo)
        if download(page, "JPEG", option="Standard").read_bytes() != edited:
            raise ValueError("opening the saved DNG changed its edited JPEG")
        clean = Path(folder) / "clean.dng"
        shutil.copyfile(download(page, "DNG", option="Leave out"), clean)
        # With no camera preview, the writer generates one. Its settings
        # digest and JPEG restart interval must not depend on the viewport.
        source, converted = Path(folder) / "bare.dng", Path(folder) / "converted.dng"
        ramp = np.arange(384 * 320, dtype="<u2")
        source.write_bytes(fixture(width=384, height=320, samples=ramp.tobytes()))
        subprocess.run([cli, "convert", source, converted, "--lossy"], check=True)
        expected = converted.read_bytes()
        # This photograph uses a different overview step on a desktop.
        # A portable edit must carry its original sampling for equal output.
        errors = []
        desktop = open_page(page.context.browser, html, errors)
        try:
            # Fit a 16:9 picture to a non-integral height, below the
            # resolution of the phone's saved overview.
            desktop.set_viewport_size({"width": 1137, "height": 735})
            open_with_preview(desktop, photo)
            if download(desktop, "JPEG").read_bytes() != edited or errors:
                raise ValueError(f"mobile DNG did not reproduce the JPEG on desktop: {errors}")
            desktop.get_by_role("button", name="Crop", exact=True).click()
            crop = desktop.locator("#crop")
            crop.get_by_role("button", name="1:1", exact=True).click()
            crop.get_by_role("button", name="Done", exact=True).click()
            desktop.locator("#home").click()
            open_with_preview(desktop, photo)
            box = desktop.locator("#base").bounding_box()
            if box["width"] != box["height"] or errors:
                raise ValueError(f"reopened preview lost its square crop: {box}, {errors}")
            unedited_dng(desktop, source, expected)
            if errors:
                raise ValueError(f"desktop DNG export: {errors}")
        finally:
            desktop.context.close()
        page.locator("#reset").click()
        page.reload()
        page.locator("html.started").wait_for()
        picker.set_input_files(photo)
        ready(page)
        if download(page, "JPEG").read_bytes() != original:
            raise ValueError("the embedded recipe overrode a reset saved by this browser")
        picker.set_input_files(clean)
        ready(page)
        if download(page, "JPEG").read_bytes() != original:
            raise ValueError("leaving out edits kept the original DNG recipe")
        # A valid local reset wins, but a truncated record must not turn
        # into another reset and silently strip the embedded recipe.
        page.evaluate("""() => {
            const key = Object.keys(localStorage).find(k => k.startsWith('moondng-edits:copy.dng:'));
            if (!key) throw Error("missing saved reset");
            localStorage.setItem(key, "{");
        }""")
        page.reload()
        page.locator("html.started").wait_for()
        picker.set_input_files(photo)
        ready(page)
        if download(page, "JPEG").read_bytes() != edited:
            raise ValueError("a damaged local record masked the embedded recipe")
        restored = Path(folder) / "restored.dng"
        shutil.copyfile(download(page, "DNG", option="Include"), restored)
        picker.set_input_files(restored)
        ready(page)
        if download(page, "JPEG").read_bytes() != edited:
            raise ValueError("a damaged local record stripped edits from the exported DNG")
        unedited_dng(page, source, expected)


def merge_pair(page, reference):
    # The native CLI merges the entire raster at once. The darkroom builds
    # a DNG in strips and opens that file as a new photograph.
    with tempfile.TemporaryDirectory() as folder:
        other = Path(folder) / "other-camera.dng"
        other.write_bytes(fixture(camera=True))
        # Let the filmstrip finish loading after the failed attempt. The
        # strip worker may be replaced while the merge owns its slot.
        page.evaluate("""() => {
            const post = Worker.prototype.postMessage;
            let pending;
            Worker.prototype.postMessage = function(m, ...args) {
                if (m.kind === 'peek' && m.edge === 200) {
                    pending = () => post.call(this, m, ...args);
                    return;
                }
                return post.call(this, m, ...args);
            };
            window.releaseStrip = () => {
                Worker.prototype.postMessage = post;
                pending?.();
            };
        }""")
        page.locator("#file").set_input_files([SAMPLE, SAMPLE, other])
        ready(page)
        page.locator("#merge-open").tap()
        for photo in page.locator("#merge-photos .pick").all():
            if photo.get_attribute("aria-pressed") != "true":
                photo.tap()
        page.locator("#merge-start").tap()
        expect(page.locator("#merge-status")).to_contain_text("same camera", timeout=30000)
        painted = """() => {
            const c = document.querySelectorAll('#merge-photos .pick canvas')[1];
            return c.getContext('2d').getImageData(c.width >> 1, c.height >> 1, 1, 1).data[3];
        }"""
        assert not page.evaluate(painted)
        page.evaluate("releaseStrip()")
        page.wait_for_function(painted)
        assert "same camera" in page.locator("#merge-status").inner_text()
        # After a failed attempt the picker must stay usable, and a retry
        # must start with just the two compatible frames.
        page.locator('#merge-photos .pick[title="other-camera.dng"]').tap()
        page.locator("#merge-start").tap()
    expect(page.locator("#merge")).to_be_hidden(timeout=30000)
    ready(page)
    expect(page.locator("#name")).to_contain_text("-merged.dng")
    if download(page, "Data").read_bytes() != reference:
        raise ValueError("merged DNG samples differ from the native burst")


def mirror_and_exif(page):
    # A centered square in a 129 × 64 photograph starts halfway between
    # two columns. Mirroring must reverse the same 64 columns.
    y, x = np.indices((129, 64))
    samples = ((y**2 + 3*x) % 227 * 173 + 1000).astype("<u2")
    data = fixture(width=64, height=129, camera=True, samples=samples.tobytes(),
                   extra_tags=[(34855, 3, 1, 65535), (34864, 3, 1, 2), (34866, 4, 1, 102400)])
    page.locator("#file").set_input_files({"name": "odd.dng", "mimeType": "image/x-adobe-dng", "buffer": data})
    ready(page)

    def crop(action):
        page.get_by_role("button", name="Crop", exact=True).click()
        panel = page.locator("#crop")
        panel.get_by_role("button", name=action, exact=True).click()
        panel.get_by_role("button", name="Done", exact=True).click()
        with Image.open(download(page, "PNG")) as image:
            if image.format != "PNG" or image.size != (64, 64):
                raise ValueError(f"wrong crop: {image.format} {image.size}")
            return np.array(image)

    square = crop("1:1")
    if np.array_equal(square, square[:, ::-1]) or not np.array_equal(crop("Mirror"), square[:, ::-1]):
        raise ValueError("mirroring changed the columns selected by the crop")
    with Image.open(download(page, "JPEG")) as image:
        exif = image.getexif().get_ifd(0x8769)
        if (exif.get(34855), exif.get(34864), exif.get(34866)) != (65535, 2, 102400):
            raise ValueError("JPEG lost the original recommended exposure index")


def crop_history(page):
    """Escape gives up a drag, and undo brings back the shape together with the crop."""
    crop, frame, undo = page.locator("#crop"), page.locator("#overlay .border"), page.locator("#undo")

    def size():
        box = frame.bounding_box()
        return round(box["width"]), round(box["height"])

    def pull(distance, escape=False):
        box = frame.bounding_box()
        x, y = box["x"] + box["width"] - 2, box["y"] + box["height"] / 2
        page.mouse.move(x, y)
        page.mouse.down()
        page.mouse.move(x - distance, y, steps=9)
        if escape:
            page.keyboard.press("Escape")
        page.mouse.up()

    whole = size()
    pull(100, escape=True)
    expect(undo).to_be_disabled()
    expect(crop).to_be_visible()
    if size() != whole:
        raise ValueError(f"Escape kept the crop: {size()} vs {whole}")
    for shape in ("1:1", "16:9"):
        crop.get_by_role("button", name=shape, exact=True).click()
    undo.click()
    expect(crop.get_by_role("button", name="1:1", exact=True)).to_have_attribute("aria-pressed", "true")
    square = size()
    pull(35)
    if size()[0] >= square[0] or abs(size()[0] - size()[1]) > 1:
        raise ValueError(f"the square crop changed its shape: {square} to {size()}")
    undo.click()
    undo.click()
    expect(undo).to_be_disabled()


def pending_adjustment(page, path, neutral):
    hold_worker_starts(page, path)
    page.locator("#file").set_input_files(SAMPLE)
    page.evaluate("startOne()")
    ready(page)
    auto = page.locator("#section-light").get_by_role("button", name="Auto", exact=True)
    # Confirm in the same turn, before the actual Worker can answer.
    confirm = """(button, zoom) => {
        if (zoom) {
            // Queue a 1:1 repaint behind a still running overview.
            document.querySelector("#base").getContext("2d").clearRect(0, 0, 1, 1);
            document.querySelector("#fit").click();
            document.querySelector("#full").click();
        }
        button.click();
        document.querySelector("#export").click();
        if (zoom === false) {
            document.querySelector("#saver [role=slider][aria-label=Quality]")
                .dispatchEvent(new KeyboardEvent("keydown", {key: "ArrowLeft"}));
        }
        document.querySelector("#saver .primary").click();
        return document.querySelector("#saver .settings").inert;
    }"""
    with page.expect_download() as first:
        auto.evaluate(confirm, False)
    expect(page.locator("#saver")).to_be_hidden()
    quality = page.locator("#saver [role=slider][aria-label=Quality]")
    expect(quality).to_have_attribute("aria-valuenow", "91")
    expect(page.locator("#undo")).to_be_enabled()
    result = first.value.path().read_bytes()
    if download(page).read_bytes() != result:
        raise ValueError("the first JPEG missed the pending Auto adjustment")
    page.locator("#undo").click()
    original = download(page).read_bytes()
    if result == original:
        raise ValueError("Auto did not change the exported photo")

    # Hold one request until after cancellation, then let the same Worker
    # finish it before the next export. Its late answer must be ignored.
    page.evaluate("""() => {
        const post = Worker.prototype.postMessage;
        Worker.prototype.postMessage = function(...args) {
            if (args[0].kind !== "suggest") return post.apply(this, args);
            Worker.prototype.postMessage = post;
            window.resumeAuto = () => post.apply(this, args);
        };
    }""")
    auto.evaluate(confirm, True)
    page.wait_for_function("""() => document.querySelector("#base").getContext("2d")
        .getImageData(0, 0, 1, 1).data[3]""")
    # Finish joining while export is still waiting for Auto. Cancellation
    # must now clear the marker that the last worker normally clears.
    page.evaluate("resumeStartup()")
    page.wait_for_function("() => scenes.size === 8")
    if not page.evaluate("sessionStorage.getItem('moondng-processing')"):
        raise ValueError("expected a processing marker while the export was pending")
    page.keyboard.press("Escape")
    expect(page.locator("#saver")).to_be_hidden()
    if page.evaluate("sessionStorage.getItem('moondng-processing')"):
        raise ValueError("canceling Auto left a processing marker after all workers joined")
    page.evaluate("resumeAuto()")
    expect(page.locator("#detail")).to_be_visible()
    if download(page).read_bytes() != original:
        raise ValueError("a canceled adjustment changed the next export")
    expect(page.locator("#redo")).to_be_enabled()

    # The camera preview matches the default rendering. Applying it removes
    # the last edited photo from the batch, so no export will resume drawing.
    page.locator("#home").click()
    page.locator("#file").set_input_files([neutral, SAMPLE])
    ready(page)
    page.evaluate("""() => {
        const layers = ["#base", "#histogram", "#strip .frame.on canvas"]
            .map(s => document.querySelector(s));
        const pixels = c => c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
        const original = layers.map(pixels);
        window.matchesOriginal = same => layers.every((c, i) => {
            // WebKit can round the resampled thumbnail one level differently.
            const now = pixels(c), tolerance = i === 2 ? 1 : 0;
            return now.length === original[i].length &&
                now.every((v, j) => Math.abs(v - original[i][j]) <= tolerance) === same;
        });
    }""")
    field = page.locator('#adjust input[aria-label="Exposure"]')
    field.fill("2")
    field.press("Enter")
    page.wait_for_function("() => matchesOriginal(false)", polling=150)
    page.locator("#export").click()
    box = page.locator("#saver")
    box.get_by_role("button", name="Edited", exact=True).click()
    box.get_by_role("button", name="Cancel", exact=True).click()
    if not page.locator(".presets button:has(canvas)").evaluate(confirm):
        raise ValueError("export did not wait for the camera look")
    expect(page.locator("#export-status")).to_have_text("No edited photos yet.", timeout=15000)
    expect(box.locator(".primary")).to_be_disabled()
    expect(field).to_have_value("0.00")
    page.wait_for_function("() => matchesOriginal(true)", polling=150)
    if page.evaluate("sessionStorage.getItem('moondng-processing')"):
        raise ValueError("an empty batch left a processing marker")


def undo_auto(page):
    light = page.locator("#section-light")
    brightness = light.get_by_role("slider", name="Brightness", exact=True)
    brightness.press("Shift+ArrowRight")
    expect(brightness).to_have_attribute("aria-valuenow", "10")
    # Undo in the same turn, before the real worker can return the suggestion.
    light.get_by_role("button", name="Auto", exact=True).evaluate(
        "button => { button.click(); document.querySelector('#undo').click() }")
    # The export runs after Auto on the same worker.
    result = jpeg(page)
    expect(brightness).to_have_attribute("aria-valuenow", "0")
    expect(page.locator("#redo")).to_be_enabled()
    return result


def undo_pick(page, before):
    pick = page.get_by_role("button", name="Pick gray", exact=True)
    white = page.locator("#section-white .back")
    area = page.locator("#base").bounding_box()
    center = (area["x"] + area["width"] / 2, area["y"] + area["height"] / 2)
    # Make sure the sample is a usable gray point before racing its reply.
    pick.click()
    page.mouse.click(*center)
    expect(white).to_be_visible()
    page.locator("#undo").click()
    expect(white).to_be_hidden()

    page.locator("#section-light").get_by_role("slider", name="Brightness", exact=True).press("Shift+ArrowRight")
    pick.click()
    # The stage asks for white balance on pointerdown. Undo in that same turn.
    page.locator("#stage").evaluate("""stage => stage.addEventListener('pointerdown',
        () => document.querySelector('#undo').click(), {once: true})""")
    page.mouse.click(*center)
    # Wait for the same worker to export before inspecting the history.
    if not np.array_equal(jpeg(page), before):
        raise ValueError("a pending gray pick changed the photo after undo")
    expect(white).to_be_hidden()
    expect(page.locator("#redo")).to_be_enabled()


def hold_worker_starts(page, path=None):
    # Exercise WebKit's startup path on all engines, releasing workers in
    # a controlled order even when the machine running the test is fast.
    page.add_init_script("""{
        Object.defineProperty(navigator, "hardwareConcurrency", {value: 10, configurable: true});
        Object.defineProperty(navigator, "vendor", {value: "Apple Computer, Inc.", configurable: true});
        const post = Worker.prototype.postMessage;
        const pending = window.starts = [];
        const scenes = window.scenes = new Set();
        const painters = window.painters = new Set();
        const encoders = window.encoders = new Set();
        const openings = window.openings = [];
        let bytes = true, hold = true;
        Worker.prototype.postMessage = function(...args) {
            const m = args[0];
            if (m.kind === "open") openings.push(sessionStorage.getItem("moondng-processing"));
            if (m.kind === "render" && m.histogram) painters.add(this);
            if (m.kind === "strip" && "raw_x" in JSON.parse(m.request)) encoders.add(this);
            if (m.kind === "start") {
                this.addEventListener("message", ({data}) => {
                    // The first worker keeps its own overview. Others receive a copy.
                    if (!data.error && (data.kind === "scene" || data.histogram)) scenes.add(this);
                });
                if (hold) {
                    bytes &&= m.module instanceof ArrayBuffer;
                    pending.push(() => post.apply(this, args));
                    return;
                }
            }
            return post.apply(this, args);
        };
        window.startOne = () => {
            const initial = pending.length;
            pending.pop()();
            return [initial, bytes];
        };
        window.resumeStartup = () => {
            delete navigator.vendor;
            hold = false;
            for (const start of pending.splice(0)) start();
        };
    }""")
    if path is None:
        page.reload()
    else:
        page.goto(path.resolve().as_uri())
    page.wait_for_function("() => starts.length > 0")


def reopen_during_startup(page):
    # Let the second worker finish first, then hold the others until the
    # photo is editable.
    hold_worker_starts(page)
    with page.expect_file_chooser() as chosen:
        page.locator("#choose").click()
    chosen.value.set_files(SAMPLE)
    expect(page.locator("html.started")).to_have_count(0)
    initial, bytes_only = page.evaluate("window.startOne()")
    if initial != 2:
        raise ValueError(f"expected two simultaneous worker starts, got {initial}")
    if not bytes_only:
        raise ValueError("WebKit workers must receive Wasm bytes to compile independently")
    ready(page)
    expect(page.locator("html.started")).to_have_count(1)
    if page.evaluate("painters.size") != 1:
        raise ValueError("expected a single worker to render the first photo")
    early = download(page, "JPEG").read_bytes()
    page.evaluate("window.resumeStartup()")
    page.wait_for_function("() => scenes.size === 8")
    if page.evaluate("openings.length !== 8 || openings.some(size => !size)"):
        raise ValueError("a late worker opened the photo without a recovery marker")
    if page.evaluate("sessionStorage.getItem('moondng-processing')"):
        raise ValueError("a worker left a recovery marker after joining")
    if len(page.workers) != 8:
        raise ValueError(f"expected eight workers after startup, got {len(page.workers)}")
    page.evaluate("painters.clear()")
    page.locator("#adjust").get_by_role("slider", name="Brightness", exact=True).press("ArrowRight")
    page.wait_for_function("() => painters.size === 8")
    page.locator("#undo").click()
    if download(page).read_bytes() != early:
        raise ValueError("late workers changed the export")


def unfinished_control(page):
    picker = page.locator("#file")
    picker.set_input_files(SAMPLE)
    ready(page)
    track = page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)
    frames = page.locator("#strip .frame")
    undo = page.locator("#undo")
    with tempfile.TemporaryDirectory() as folder:
        other = Path(folder) / "second.dng"
        shutil.copyfile(SAMPLE, other)
        # Add a photo while the number field still has focus, as on drop.
        page.locator("#adjust input[aria-label=Exposure]").fill("1.9")
        picker.set_input_files(other)
        ready(page)
        expect(track).to_have_attribute("aria-valuenow", "0")
        frames.first.click()
        ready(page)
        expect(track).to_have_attribute("aria-valuenow", "1.9")
        undo.click()
        expect(track).to_have_attribute("aria-valuenow", "0")

        # Keep holding the mouse across a keyboard switch.
        track.scroll_into_view_if_needed()
        box = track.bounding_box()
        y = box["y"] + box["height"] / 2
        page.mouse.move(box["x"] + box["width"] * .5, y)
        page.mouse.down()
        page.mouse.move(box["x"] + box["width"] * .7, y, steps=6)
        held = track.get_attribute("aria-valuenow")
        if abs(float(held) - 2) > .06:
            raise ValueError(f"unexpected exposure while dragging: {held}")
        page.keyboard.press("PageDown")
        ready(page)
        page.mouse.move(box["x"] + box["width"] * .78, y)
        page.mouse.up()
        expect(track).to_have_attribute("aria-valuenow", "0")
        expect(undo).to_be_disabled()
        frames.first.click()
        ready(page)
        expect(track).to_have_attribute("aria-valuenow", held)
        expect(undo).to_be_enabled()
        page.reload()
        page.locator("html.started").wait_for()
        picker.set_input_files([SAMPLE, other])
        ready(page)
        expect(track).to_have_attribute("aria-valuenow", held)
        frames.last.click()
        ready(page)
        expect(track).to_have_attribute("aria-valuenow", "0")

        # Confirm export before releasing the slider, then undo the drag.
        page.mouse.move(box["x"] + box["width"] * .5, y)
        page.mouse.down()
        page.mouse.move(box["x"] + box["width"] * .7, y)
        expect(track).to_have_attribute("aria-valuenow", held)
        page.keyboard.press("Control+e")
        with page.expect_download():
            page.locator("#saver .primary").press("Enter")
        expect(page.locator("#saver")).to_be_hidden()
        page.mouse.up()
        expect(undo).to_be_enabled()
        undo.click()
        expect(track).to_have_attribute("aria-valuenow", "0")


def unfinished_tools(page):
    """Keep the drag on the first photo, even if the mouse comes up on the next one."""
    picker = page.locator("#file")
    with tempfile.TemporaryDirectory() as folder:
        for tool in ("curve", "grade", "crop", "Linear", "Radial", "Brush"):
            first = Path(folder) / (tool + ".dng")
            shutil.copyfile(SAMPLE, first)
            picker.set_input_files([first, SAMPLE])
            ready(page)
            if tool in ("curve", "grade"):
                page.locator(f"#section-{tool} .head").click()
                control = page.locator("canvas.curve" if tool == "curve" else ".wheel .disc").first
            elif tool == "crop":
                page.keyboard.press("c")
                control = page.locator("#overlay .border")
            else:
                page.keyboard.press("m")
                page.locator(".add").get_by_role("button", name=tool, exact=True).click()
                control = page.locator("#base")
            control.scroll_into_view_if_needed()
            box = control.bounding_box()

            def point(x, y):
                return box["x"] + x * box["width"], box["y"] + y * box["height"]

            if tool == "curve":
                # The point being dragged will not exist on the second photo.
                page.mouse.click(*point(.3, .35))
            page.mouse.move(*point(.997 if tool == "crop" else .5, .5))
            page.mouse.down()
            page.mouse.move(*point(.79, .32), steps=5)
            page.keyboard.press("PageDown")
            ready(page)
            page.mouse.move(*point(.73, .22))
            page.mouse.up()
            expect(page.locator("#undo")).to_be_disabled()
            expect(page.locator("#reset")).to_be_disabled()
            page.keyboard.press("PageUp")
            ready(page)
            expect(page.locator("#undo")).to_be_enabled()
            page.reload()
            page.locator("html.started").wait_for()
            picker.set_input_files(first)
            ready(page)
            page.locator("#export").click()
            with page.expect_download() as event:
                page.locator("#saver").get_by_role("button", name="Save recipe", exact=True).click()
            edits = json.loads(event.value.path().read_bytes())["edits"]
            page.keyboard.press("Escape")
            if tool == "curve":
                assert len(edits["curve"]) == 4
            elif tool == "grade":
                assert edits["shadow_tint"]["strength"] > 0
            elif tool == "crop":
                assert 0.5 < edits["geometry"]["width"] < .95
            else:
                shape = edits["locals"][0]["shape"]
                assert shape["kind"] == tool.lower()
                if tool == "Brush":
                    assert len(shape["strokes"][0]["points"]) > 1


def zoom_presets(page):
    """Going to 100% while an edited overview is settling must not freeze the looks."""
    page.locator("#file").set_input_files(SAMPLE)
    ready(page)
    page.wait_for_function("""() => [...document.querySelectorAll('.presets i')]
        .every(i => i.style.backgroundImage.startsWith('url('))""")
    # Keep the detail render busy beyond the thumbnail debounce interval.
    page.evaluate("""() => {
        const post = Worker.prototype.postMessage;
        Worker.prototype.postMessage = function(m, ...args) {
            if (m.kind === 'render' && JSON.parse(m.request).slot === 1)
                setTimeout(() => post.call(this, m, ...args), 250);
            else post.call(this, m, ...args);
        };
        window.beforeZoom = [...document.querySelectorAll('.presets i')].map(i => i.style.backgroundImage);
    }""")
    number = page.locator("#adjust input[aria-label=Exposure]")
    number.fill("1.6")
    number.press("Enter")
    page.keyboard.press("1")
    expect(page.locator("#detail")).to_be_visible()
    page.wait_for_function("""() => [...document.querySelectorAll('.presets i')].every((i, j) =>
        i.style.backgroundImage.startsWith('url(') && i.style.backgroundImage !== beforeZoom[j])""", timeout=5000)


def switch_large(page, path):
    # Desktop loads a whole input in each decoder. Cross the working-set
    # limit with padding, without needing two 40 MP files on the CI runner.
    trace_switches(page, path)
    with tempfile.TemporaryDirectory() as folder:
        first = Path(folder) / 'first.dng'
        shutil.copyfile(SAMPLE, first)
        with first.open('ab') as f:
            f.truncate(26 * 1024**2)
        second = Path(folder) / 'second.dng'
        shutil.copyfile(first, second)
        page.locator('#file').set_input_files(first)
        ready(page)
        expose(page, '#adjust', .8)
        before = download(page).read_bytes()
        page.locator('#file').set_input_files(second)
        ready(page)
        if not page.evaluate("sources.length === 2 && stopped.has(sources[0]) && !stopped.has(sources[1])"):
            raise ValueError("desktop retained both large inputs in the same worker pool")
        downloads = []
        page.on("download", downloads.append)
        page.locator("#export").click()
        box = page.locator("#saver")
        box.get_by_role("button", name="All", exact=True).click()
        box.locator(".primary").click()
        expect(box).to_be_hidden(timeout=30000)
        ready(page)
        expect(page.locator(".frame.on")).to_have_attribute("title", "second.dng")
        if not page.evaluate("sources.length === 4 && stopped.has(sources[1]) && stopped.has(sources[2])"):
            raise ValueError("a large batch reused the previous photo's worker")
        images = {f.suggested_filename: f.path().read_bytes() for f in downloads}
        if images.get("first.jpg") != before or images.get("second.jpg") in (None, before):
            raise ValueError("switching during a batch lost a download or its edits")
        # Select the previous photo while a measurement is pending on the source.
        page.locator("#section-light").get_by_role("button", name="Auto", exact=True).evaluate(
            "button => { button.click(); document.querySelector('.frame').click() }")
        ready(page)
        if not page.evaluate("sources.length === 5 && sources[3] === sources[4]"):
            raise ValueError("a change of photo interrupted an active measurement")
        if download(page, option="This one").read_bytes() != before:
            raise ValueError("switching large photos changed the original edits or pixels")
        page.locator("#undo").click()
        expect(page.locator("#redo")).to_be_enabled()
        if download(page).read_bytes() == before:
            raise ValueError("undo after switching large photos did not change the image")

        # All replacements fail once. The batch must report the second
        # photo and reopen the selection, not wait for a worker forever.
        page.evaluate("window.failStarts = 8")
        page.locator("#export").click()
        box.get_by_role("button", name="All", exact=True).click()
        box.locator(".primary").click()
        expect(box).to_be_hidden(timeout=15000)
        ready(page)
        expect(page.locator("#notice")).to_contain_text("second.dng")
        expect(page.locator("#notice")).to_contain_text("failed to start replacement")
        expect(page.locator(".frame.on")).to_have_attribute("title", "first.dng")
        expect(page.locator("#redo")).to_be_enabled()

        # A failed manual switch must clear the crash marker and allow
        # "Choose another photo" to restart the workers.
        page.wait_for_function("() => !sessionStorage.getItem('moondng-processing')")
        page.evaluate("window.failStarts = 8")
        page.locator(".frame").nth(1).click()
        expect(page.locator("#load-error")).to_be_visible(timeout=10000)
        marker = page.evaluate("sessionStorage.getItem('moondng-processing')")
        with page.expect_file_chooser() as choice:
            page.locator("#retry").click()
        choice.value.set_files(SAMPLE)
        expect(page.locator("#load-error")).to_be_hidden(timeout=8000)
        ready(page)
        expect(page.locator(".frame.on")).to_have_attribute("title", "20240229_191021.dng")
        if marker:
            raise ValueError("startup failure left interrupted photo marker")


def trace_switches(page, path):
    page.add_init_script("""{
        Object.defineProperty(navigator, 'hardwareConcurrency', {value: 10});
        const post = Worker.prototype.postMessage;
        const end = Worker.prototype.terminate;
        window.sources = [];
        const stopped = window.stopped = new WeakSet();
        Worker.prototype.terminate = function () {
            stopped.add(this);
            return end.call(this);
        };
        Worker.prototype.postMessage = function (m, ...args) {
            if (m.kind === 'start' && window.failStarts > 0) {
                window.failStarts--;
                queueMicrotask(() => this.onmessage({data: {id: m.id, error: 'failed to start replacement'}}));
                return;
            }
            if (m.kind === 'open' && m.pixels) {
                sources.push(this);
                if (window.failOpen) {
                    window.failOpen = false;
                    queueMicrotask(() => this.onmessage({data: {id: m.id, error: 'read failed'}}));
                    return;
                }
            }
            return post.call(this, m, ...args);
        };
    }""")
    page.goto(path.resolve().as_uri())
    page.locator("html.started").wait_for()


def late_bayer_export(page, path):
    # Enough rows for eight independent JPEG strips, unlike the bundled
    # single-block sample. Start with two workers and add six after opening.
    hold_worker_starts(page, path)
    page.evaluate("startOne(); startOne()")
    page.wait_for_function("() => starts.length === 2")
    samples, tags, _ = bayer(1, [0, 1, 2])
    samples = np.tile(samples, (80, 4))
    tags[50829] = ("I", (1, 3, *samples.shape))
    tags[50720] = ("I", (112, 2048))
    with tempfile.TemporaryDirectory() as folder:
        photo = Path(folder) / "strips.dng"
        write_cfa(photo, samples, tags)
        page.locator("#file").set_input_files(photo)
        ready(page)
        early = download(page, "JPEG").read_bytes()
        if page.evaluate("encoders.size") != 2:
            raise ValueError("expected two workers to encode the first JPEG")
        page.evaluate("encoders.clear(); resumeStartup()")
        page.wait_for_function("() => scenes.size === 8")
        if download(page).read_bytes() != early:
            raise ValueError("late Bayer replicas changed the JPEG")
        count = page.evaluate("encoders.size")
        if count != 8:
            raise ValueError(f"expected eight workers to encode Bayer strips after startup, got {count}")
    page.context.close()


def invalid_white_balance(page):
    # Both values fit the sliders but together do not describe a physical white point.
    white = page.locator("#section-white")
    if not white.locator("input").first.is_visible():
        white.locator(".head").click()
    for label, value in [("Temperature", "2000"), ("Tint", "150")]:
        field = white.get_by_role("textbox", name=label, exact=True)
        field.fill(value)
        field.press("Enter")
    expect(page.locator("#notice")).to_contain_text("white")
    return white


def full_storage(page):
    page.evaluate("""() => {
        const save = Storage.prototype.setItem;
        Storage.prototype.setItem = function (key, value) {
            if (key.startsWith("moondng-edits:")) throw new DOMException("full", "QuotaExceededError");
            return save.call(this, key, value);
        };
        window.restoreStorage = () => { Storage.prototype.setItem = save; };
    }""")
    notice = page.locator("#notice")
    field = page.locator("#adjust input[aria-label=Exposure]")
    field.fill("1.75")
    field.press("Enter")
    expect(notice).to_have_text("This browser is out of storage. These edits last only until you leave. Save the recipe first.")
    page.locator("#language").click()
    page.locator("#undo").click()
    expect(notice).to_have_text("浏览器存不下了，这次调整只在当前页面有效，请先导出配方")
    page.locator("#language").click()
    page.locator("#redo").click()
    page.locator("#export").click()
    with page.expect_download() as event:
        page.locator("#saver").get_by_role("button", name="Save recipe", exact=True).click()
    saved = json.loads(event.value.path().read_bytes())
    if abs(saved["edits"]["exposure"] - 1.75) > .001:
        raise ValueError("the recipe lost the adjustment that did not fit in local storage")
    page.keyboard.press("Escape")
    page.evaluate("restoreStorage()")


def desktop(page, rgb, raw):
    # The scrollable gallery and the photo share the same wheel listener.
    size = page.viewport_size
    page.set_viewport_size({"width": 900, "height": 560})
    page.locator("#welcome").hover()
    page.mouse.wheel(0, 1200)
    page.wait_for_function("""() => {
        const gallery = document.querySelector("#welcome");
        const bottom = gallery.scrollHeight - gallery.clientHeight;
        return gallery.scrollTop > 0 && bottom - gallery.scrollTop <= 1;
    }""", timeout=5000)
    expect(page.locator(".sample").last).to_be_in_viewport(ratio=1)
    page.set_viewport_size(size)

    # A sparse local file exercises the size check before any worker reads it.
    with tempfile.TemporaryDirectory() as directory:
        large = Path(directory) / "oversize.dng"
        with large.open("wb") as stream:
            stream.truncate(256 * 1024 * 1024 + 1)
        page.locator("#file").set_input_files(large)
        expect(page.locator(".frame")).to_have_count(0)
        expect(page.locator("#notice")).to_contain_text("256 MiB")
        expect(page.locator("#choose")).to_be_visible()
    with page.expect_file_chooser() as chosen:
        page.locator("#choose").click()
    chosen.value.set_files(SAMPLE)
    ready(page)
    expect(page.locator("#name")).to_have_text("20240229_191021.dng")
    zoom = page.locator("#zoom")
    fitted = zoom.inner_text()
    page.locator("#stage").hover()
    page.mouse.wheel(0, -240)
    expect(zoom).not_to_have_text(fitted)
    page.locator("#fit").click()
    expect(zoom).to_have_text(fitted)
    full_size(page, rgb, raw)
    drag_preview(page, "#base")
    page.get_by_role("button", name="Crop", exact=True).click()
    crop_history(page)
    page.locator("#crop").get_by_role("button", name="1:1", exact=True).click()
    page.locator("#crop").get_by_role("button", name="Done", exact=True).click()
    before = undo_auto(page)
    undo_pick(page, before)
    # Every look shows its own version of this photograph.
    expect(page.locator(".presets i")).to_have_count(9)
    expect(page.locator(".presets canvas")).to_have_count(1)
    page.wait_for_function("""() => new Set([...document.querySelectorAll(".presets i")]
        .map(e => e.style.backgroundImage).filter(u => u.startsWith("url("))).size === 9""")
    expose(page, "#adjust", 0.8)
    light = page.locator("#section-light")
    light.get_by_role("button", name="Reset light", exact=True).click()
    expect(light.get_by_role("slider", name="Exposure", exact=True)).to_have_attribute("aria-valuenow", "0")
    expect(light.locator(".back")).to_be_hidden()
    page.locator("#undo").click()
    exposed = jpeg(page)
    brightness = page.locator("#adjust").get_by_role("slider", name="Brightness", exact=True)
    brightness.press("Shift+ArrowRight")
    brightness.press("Shift+ArrowRight")
    expect(brightness).to_have_attribute("aria-valuenow", "20")
    brighter = jpeg(page)
    if (brighter - exposed).mean() < 1:
        raise ValueError("brightness had no effect on the JPEG")
    page.locator("#tabs").get_by_role("button", name="Local", exact=True).click()
    page.locator(".add").get_by_role("button", name="Radial", exact=True).click()
    area = page.locator("#base").bounding_box()
    middle = tuple(area[pos] + area[size] / 2 for pos, size in (("x", "width"), ("y", "height")))
    drag(page, middle, (middle[0] + area["width"] * .25, middle[1] + area["height"] * .25))
    expose(page, "#masks", -1.7)
    masked = jpeg(page)
    gain = (exposed - before).mean()
    center = (brighter - masked)[510:570, 510:570].mean()
    edge = np.abs(brighter[:100] - masked[:100]).max()
    if gain < 4 or center < 10 or edge > 1:
        raise ValueError(f"exported RGB change: exposure {gain:.1f}, radial {center:.1f}, outside {edge}")
    print(f"JPEG 1080x1080, exposure +{gain:.1f}, radial -{center:.1f}, outside max {edge}")
    page.locator("#reset").click()
    expect(page.locator("#about")).to_contain_text("1920 × 1080")
    page.locator("#undo").click()
    expect(page.locator("#about")).to_contain_text("1080 × 1080")
    reopen_during_startup(page)
    expect(page.locator("#about")).to_contain_text("1080 × 1080")
    expect(brightness).to_have_attribute("aria-valuenow", "20")
    if not np.array_equal(jpeg(page), masked):
        raise ValueError("edits changed when reopening the file")
    page.locator("#shortcuts").click()
    page.keyboard.press("c")
    page.keyboard.press("Escape")
    expect(page.locator("#adjust")).to_be_visible()
    # With two workers a failed preview can replace the export error before
    # the next animation frame. Exercise that path even on large CI runners.
    page.evaluate('Object.defineProperty(navigator, "hardwareConcurrency", {value: 2})')
    page.locator("#home").click()
    expect(page.locator("#choose")).to_be_visible()
    expect(page.locator(".frame")).to_have_count(0)
    page.locator("#file").set_input_files({"name": "broken.dng", "mimeType": "image/x-adobe-dng",
                                           "buffer": b"II*\0"})
    problem = page.locator("#load-error")
    expect(problem).to_be_visible()
    expect(problem).to_contain_text("broken.dng")
    expect(problem).to_contain_text("incomplete")
    page.locator("#language").click()
    expect(problem).to_contain_text("不完整")
    page.locator("#language").click()
    expect(page.locator("#export")).to_be_disabled()
    expect(page.locator("#base")).to_be_hidden()
    for name, data, english, chinese in [
        ("unknown.dng", b"not a raw file", "Unrecognized file format", "无法识别文件格式"),
        ("big.dng", b"MM\0+\0\x08\0\0", "incomplete", "文件不完整"),
        ("bad-offset.dng", b"II*\0\xff\xff\xff\x7f", "invalid DNG", "这份 DNG 的数据有误"),
    ]:
        with page.expect_file_chooser() as picker:
            page.locator("#retry").click()
        picker.value.set_files({"name": name, "mimeType": "image/x-adobe-dng", "buffer": data})
        expect(problem).to_contain_text(name)
        expect(problem).to_contain_text(english)
        page.locator("#language").click()
        expect(problem).to_contain_text(chinese)
        page.locator("#language").click()
        expect(problem).to_contain_text(english)
        expect(page.locator("#export")).to_be_disabled()
    with page.expect_file_chooser() as picker:
        page.locator("#retry").click()
    picker.value.set_files(SAMPLE)
    ready(page)
    expect(problem).to_be_hidden()
    expect(page.locator("#strip")).to_be_visible()
    expect(page.locator("#copy")).to_be_visible()
    if not np.array_equal(jpeg(page), masked):
        raise ValueError("edits changed after returning home and opening another file")

    white = invalid_white_balance(page)
    notice = page.locator("#notice")
    downloads = []
    page.on("download", lambda file: downloads.append(file.suggested_filename))
    page.locator("#export").click()
    page.locator("#saver .primary").click()
    expect(page.locator("#saver")).to_be_hidden()
    # Don't accept a message that appeared and vanished within a single frame.
    page.evaluate("() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))")
    expect(notice).to_contain_text("20240229_191021.dng")
    expect(notice).to_contain_text("white")
    if download(page, "Data").read_bytes() != raw:
        raise ValueError("invalid white balance changed the native sensor samples")
    if downloads != ["20240229_191021.u16le"]:
        raise ValueError(f"unexpected downloads with invalid white balance: {downloads}")
    page.keyboard.press("Control+z")
    tint = white.get_by_role("slider", name="Tint", exact=True)
    expect(tint).not_to_have_attribute("aria-valuenow", "150")
    if download(page).read_bytes() != raw:
        raise ValueError("white balance changed the decoded sensor samples")
    page.locator("#redo").click()
    expect(tint).to_have_attribute("aria-valuenow", "150")
    expect(notice).to_contain_text("white")
    white.locator(".back").click()
    if not np.array_equal(jpeg(page, "JPEG"), masked):
        raise ValueError("resetting the invalid white balance changed the other edits")
    full_storage(page)
    page.locator("#home").click()
    mirror_and_exif(page)
    page.context.close()


def swipe(page, start, end, *, held=None):
    # Playwright exposes native multi-touch via CDP only. On the other
    # engines, send touch pointers to the element under each starting point.
    if page.context.browser.browser_type.name == "chromium":
        cdp = page.context.new_cdp_session(page)

        def send(kind, points):
            cdp.send("Input.dispatchTouchEvent", {"type": kind, "touchPoints": [
                {"x": x, "y": y, "id": i + 1} for i, (x, y) in enumerate(points)]})
        send("touchStart", start)
        for k in range(1, 9):
            send("touchMove", [(x + (u - x) * k / 8, y + (v - y) * k / 8)
                               for (x, y), (u, v) in zip(start, end)])
        if held:
            held()
        send("touchEnd", [])
        cdp.detach()
        return
    release = page.evaluate_handle("""([start, end]) => {
        const targets = start.map(([x, y]) => document.elementFromPoint(x, y));
        function send(type, t) {
            start.forEach(([x, y], i) => {
                const [u, v] = end[i];
                targets[i].dispatchEvent(new PointerEvent(type, {
                    bubbles: true, cancelable: true, pointerType: 'touch', pointerId: i + 1,
                    isPrimary: i === 0, buttons: type === 'pointerup' ? 0 : 1,
                    clientX: x + (u - x) * t, clientY: y + (v - y) * t
                }));
            });
        }
        send('pointerdown', 0);
        for (let i = 1; i <= 8; i++) send('pointermove', i / 8);
        return () => send('pointerup', 1);
    }""", [start, end])
    if held:
        held()
    release.evaluate("finish => finish()")
    release.dispose()


def drag_preview(page, canvas, *, touch=False):
    track = page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)
    box = track.bounding_box()
    x, y = box["x"] + box["width"] / 2, box["y"] + box["height"] / 2
    image = page.locator(canvas)
    expect(image).to_be_visible()
    width, height = image.evaluate("c => [c.width, c.height]")
    # Keep the pixels in the browser. Check that Undo also restores the
    # photo along with the slider and canvas dimensions.
    original = image.evaluate_handle("""c => {
        const pixels = () => new Uint32Array(c.getContext("2d").getImageData(0, 0, c.width, c.height).data.buffer);
        const before = pixels();
        return () => {
            const now = pixels();
            return now.length === before.length && before.every((p, i) => p === now[i]);
        };
    }""")

    def draft():
        page.wait_for_function("""([id, w, h]) => {
            const c = document.querySelector(id);
            return [2, 3, 4, 5, 6].some(d => Math.abs(c.width * d - w) < d && Math.abs(c.height * d - h) < d);
        }""", arg=[canvas, width, height], timeout=3000)

    # Reassigning the document language invalidates styles across the page.
    words = page.evaluate_handle("""() => {
        let changes = 0;
        const watch = new MutationObserver(rows => changes += rows.length);
        watch.observe(document.documentElement, {attributeFilter: ["lang"]});
        watch.observe(document.querySelector("#lead"), {childList: true});
        return () => { watch.disconnect(); return changes; };
    }""")
    end = x + box["width"] * .12, y
    if touch:
        swipe(page, [(x, y)], [end], held=draft)
    else:
        drag(page, (x, y), end, held=draft)
    expect(image).to_have_js_property("width", width)
    expect(image).to_have_js_property("height", height)
    if float(track.get_attribute("aria-valuenow")) < 1 or original.evaluate("matches => matches()"):
        raise ValueError("dragging did not change exposure")
    if words.evaluate("count => count()"):
        raise ValueError("dragging rewrote the document language or home page")
    words.dispose()
    undo = page.locator("#undo")
    if canvas == "#detail":
        # Check the instant of undo, before a new worker reply could hide a
        # flash of the lower-resolution overview at 1:1.
        image.evaluate("""c => window.addEventListener("click", () => {
            c.keptDetail = c.getClientRects().length > 0
        }, {once: true})""")
    if touch:
        undo.tap()
    else:
        undo.click()
    expect(track).to_have_attribute("aria-valuenow", "0")
    if canvas == "#detail":
        expect(image).to_have_js_property("keptDetail", True)
    page.wait_for_function("matches => matches()", arg=original, timeout=5000)
    if touch and canvas == "#base":
        # A trackpad can stay over the preset while a finger touches the photo.
        look = page.locator(".presets").get_by_role("button", name="Clear", exact=True)
        look.dispatch_event("pointerenter", {"pointerType": "mouse"})
        page.wait_for_function("matches => !matches()", arg=original, timeout=5000)
        image.tap()
        page.wait_for_function("matches => matches()", arg=original, timeout=5000)
        expect(undo).to_be_disabled()
    original.dispose()


def edited_batch(page):
    """An unopened DNG can carry edits even if the filmstrip is disabled."""
    picker = page.locator("#file")
    track = page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)
    picker.set_input_files(SAMPLE)
    ready(page)
    expose(page, "#adjust", 0.8)
    embedded = track.get_attribute("aria-valuenow")
    with tempfile.TemporaryDirectory() as folder:
        photo = Path(folder) / "other.dng"
        shutil.copyfile(download(page, "DNG", option="Include"), photo)
        page.add_init_script("sessionStorage.setItem('moondng-processing', '1024')")
        page.reload()
        page.locator("html.started").wait_for()
        expect(page.locator("#notice")).to_contain_text("memory")
        picker.set_input_files([SAMPLE, photo])
        ready(page)
        download(page, "DNG", option="Leave out")
        page.locator("#reset").click()
        box = page.locator("#saver")
        page.locator("#export").click()
        box.get_by_role("button", name="All", exact=True).click()
        include = box.get_by_role("button", name="Include", exact=True)
        expect(include).to_be_visible()
        include.click()
        box.get_by_role("button", name="Cancel").click()
        expose(page, "#adjust", 1.2)
        first = track.get_attribute("aria-valuenow")
        page.locator("#export").click()
        box.get_by_role("button", name="Edited", exact=True).click()
        expect(page.locator("#export-status")).to_contain_text("2 photos")
        files = []
        page.on("download", files.append)
        box.locator(".primary").click()
        expect(box).to_be_hidden(timeout=60000)
        ready(page)
        if len(files) != 2:
            raise ValueError(f"expected two edited DNGs, got {len(files)}")
        for index, (file, exposure) in enumerate(zip(files, (first, embedded))):
            copy = Path(folder) / f"check-{index}.dng"
            file.save_as(copy)
            picker.set_input_files(copy)
            ready(page)
            expect(track).to_have_attribute("aria-valuenow", exposure)


def dng_options(page):
    """The second file has never been selected, even when the strip is disabled."""
    page.add_init_script("sessionStorage.setItem('moondng-processing', '1024')")
    page.reload()
    page.locator("html.started").wait_for()
    expect(page.locator("#notice")).to_contain_text("memory")
    photos = []
    for label, fmt in (("wide", 1), ("float", 3)):
        data = fixture(width=128, height=96, bits=32, sample_format=fmt,
                       samples=bytes(128 * 96 * 4), camera=True)
        photos.append(dict(name=label + ".dng", mimeType="image/x-adobe-dng", buffer=data))
    page.locator("#file").set_input_files(photos)
    ready(page)
    page.locator("#export").click()
    box = page.locator("#saver")
    status = page.locator("#export-status")

    def choose(name):
        box.get_by_role("button", name=name, exact=True).click()

    choose("DNG")
    choose("Smaller")
    expect(status).to_contain_text("compressed without loss")
    expect(status).not_to_contain_text("Apple Photos")
    choose("All")
    expect(status).to_contain_text("2 photos")
    expect(status).not_to_contain_text("Apple Photos")
    choose("Lossless")
    expect(status).to_contain_text("Apple Photos")
    choose("This one")
    expect(status).not_to_contain_text("Apple Photos")


def batch_export(page):
    """A truncated DNG must not prevent either neighbor from downloading."""
    def save_all(label="All"):
        page.locator("#export").click()
        box = page.locator("#saver")
        box.get_by_role("button", name=label, exact=True).click()
        box.locator(".primary").click()
        expect(box).to_be_hidden(timeout=30000)

    ramp = np.broadcast_to(np.arange(128, dtype="<u2") * 400, (96, 128))
    good = [dict(name=name, mimeType="image/x-adobe-dng",
                 buffer=fixture(width=128, height=96, samples=pixels.tobytes()))
            for name, pixels in (("a.dng", ramp), ("b.dng", ramp[:, ::-1]))]
    edited = dict(name="edited.dng", mimeType="image/x-adobe-dng", buffer=SAMPLE.read_bytes())
    cut = dict(name="cut.dng", mimeType="image/x-adobe-dng", buffer=edited["buffer"][:512])
    downloads = []
    page.on("download", downloads.append)
    # Returning to the selected photo shows its preview error again.
    # The batch result must still be visible once the preview has finished.
    page.locator("#file").set_input_files([edited, cut])
    ready(page)
    invalid_white_balance(page)
    save_all()
    page.locator("html.open:not(.waiting)").wait_for()
    expect(page.locator("#notice")).to_contain_text("None of the 2 photos could be exported: edited.dng")
    expect(page.locator("#notice")).to_contain_text("cut.dng")
    expect(page.locator("#export")).to_be_enabled()
    if downloads:
        raise ValueError("a failed export produced a download")

    for index in range(3):
        page.reload()
        page.locator("html.started").wait_for()
        downloads.clear()
        files = good.copy()
        files.insert(index, cut)
        page.locator("#file").set_input_files(files)
        if index == 0:
            expect(page.locator("#load-error")).to_be_visible()
            page.locator('.frame[title="a.dng"]').click()
        ready(page)
        if index == 2:
            page.locator("#language").click()
        save_all("全部" if index == 2 else "All")
        message = (r"已导出 2 张，用时 \d+\.\d 秒。1 张没能导出：cut\.dng（这份 DNG 的数据有误）"
                   if index == 2 else r"Exported 2 in \d+\.\d s\. 1 could not be exported: "
                   r"cut\.dng \(invalid DNG: truncated TIFF directory\)")
        expect(page.locator("#notice")).to_have_text(re.compile("^" + message + "$"))
        ready(page)
        expect(page.locator(".frame.on")).to_have_attribute("title", "a.dng")
        names = sorted(file.suggested_filename for file in downloads)
        if names != ["a.jpg", "b.jpg"]:
            raise ValueError(f"cut.dng at {index}: got {names}")
        for file in downloads:
            with Image.open(file.path()) as image:
                image.load()
                if image.size != (96, 128):
                    raise ValueError(f"wrong size for {file.suggested_filename}: {image.size}")
                # Orientation 6 rotates the two opposite ramps onto the vertical axis.
                pixels = np.asarray(image)
                if (pixels[:16].mean() < pixels[-16:].mean()) != (file.suggested_filename == "a.jpg"):
                    raise ValueError(f"wrong photograph in {file.suggested_filename}")
    page.locator("#language").click()
    page.reload()
    page.locator("html.started").wait_for()
    edited_batch(page)
    page.context.close()


def resume_steps(page):
    """Return from another app with the current and pinned stages intact or lost."""
    page.locator("#raw-compare").tap()
    expect(page.locator("#raw-reference")).to_be_visible()
    page.locator("#raw-stage-2").tap()
    expect(page.locator("#raw-png")).to_be_enabled(timeout=30000)
    expect(page.locator("#raw-loupe")).to_be_visible()
    # Coalesced foreground events on an intact page must not render again.
    calls = page.evaluate("""async () => {
        const send = Worker.prototype.postMessage, renders = [];
        Worker.prototype.postMessage = function(msg, ...args) {
            if (msg.kind === "render" || msg.kind === "inspectRender") renders.push(msg.kind);
            return send.call(this, msg, ...args);
        };
        window.dispatchEvent(new Event("pageshow"));
        document.dispatchEvent(new Event("visibilitychange"));
        await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)));
        Worker.prototype.postMessage = send;
        return renders;
    }""")
    if calls:
        raise ValueError(f"resuming an intact photo rendered it again: {calls}")
    with page.expect_download() as before:
        page.locator("#raw-png").tap()
    expected = before.value.path().read_bytes()
    page.evaluate("""() => {
        const layers = ["photo", "reference", "loupe", "histogram"].map(id => document.getElementById("raw-" + id));
        const read = c => c === layers[3] ? c.toDataURL() :
            c.getContext("2d").getImageData(c.width >> 1, c.height >> 1, 5, 1).data.toString();
        const before = layers.map(read);
        if (before[0] === before[1]) throw Error("the two sides of the split must be different");
        window.splitRestored = () => layers.every((c, i) => read(c) === before[i]);
        for (const c of layers) c.width = c.width;
        window.dispatchEvent(new Event("pageshow"));
    }""")
    page.wait_for_function("() => window.splitRestored()", timeout=30000)
    expect(page.locator("#raw-stage-2")).to_have_attribute("aria-pressed", "true")
    with page.expect_download() as after:
        page.locator("#raw-png").tap()
    if after.value.path().read_bytes() != expected:
        raise ValueError("resuming a split changed the exported PNG")


def phone_export(page):
    # Stand in only for the OS share sheet. Use a real picker File and verify
    # the file handed off on a fresh tap against the actual JPEG download.
    page.evaluate("""() => {
        navigator.canShare = data => data.files?.[0]?.type === 'image/jpeg';
        navigator.share = async ({files: [image]}) => {
            window.sharedFile = image;
            window.shared = {active: navigator.userActivation.isActive, name: image.name,
                             size: image.size, type: image.type};
        };
    }""")
    # The second file has no embedded image. Its left-to-right ramp becomes
    # top-to-bottom with TIFF orientation 6, even before selecting that frame.
    ramp = np.broadcast_to(np.arange(512, dtype="<u2") * 120, (384, 512))
    portrait = fixture(width=512, height=384, samples=ramp.tobytes())
    page.locator("#file").set_input_files([
        {"name": name, "mimeType": "image/x-adobe-dng", "buffer": data}
        for name, data in [("17822.dng", SAMPLE.read_bytes()), ("DSC_0024.dng", portrait),
                           ("17823.DNG", SAMPLE.read_bytes())]
    ])
    ready(page)
    expect(page.locator(".frame .file")).to_have_text(
        ["02-29 19:10", "DSC_0024.dng", "02-29 19:10"])
    expect(page.locator(".frame").last).to_have_attribute("title", "20240229_191021.DNG")
    page.wait_for_function("""() => {
        const [, c, last] = document.querySelectorAll(".frame canvas");
        const pixel = y => c.getContext("2d").getImageData(c.width / 2, c.height * y, 1, 1).data;
        const top = pixel(.1), bottom = pixel(.9);
        return c.width < c.height && top[3] === 255 && bottom[3] === 255 && bottom[1] > top[1] + 60 &&
            last.getContext("2d").getImageData(last.width >> 1, last.height >> 1, 1, 1).data[3] === 255;
    }""", timeout=10000)
    expect(page.locator(".frame.on")).to_have_attribute("title", "20240229_191021.dng")

    # A 16:9 image fills 228 pixels. Painting 227.56 instead leaves the last
    # column translucent in WebKit. Allow one level of resampling error.
    def check_thumb_edge():
        alpha = page.locator(".frame.on canvas").evaluate("""c => {
            const edge = c.getContext("2d").getImageData(c.width - 1, 0, 1, c.height).data;
            return Math.min(...edge.filter((_, i) => i % 4 === 3));
        }""")
        if alpha < 254:
            raise ValueError(f"translucent thumbnail edge, minimum alpha {alpha}")

    check_thumb_edge()
    page.locator("#full").tap()
    expect(page.locator("#detail")).to_be_visible()
    # iOS Safari can discard the canvas bitmaps during export without
    # dispatching contextlost. Discard them at the actual download handoff.
    page.evaluate("""() => {
        const click = HTMLAnchorElement.prototype.click;
        HTMLAnchorElement.prototype.click = function() {
            HTMLAnchorElement.prototype.click = click;
            const pixel = c => c.getContext("2d").getImageData(c.width >> 1, c.height >> 1, 1, 1).data;
            const canvases = Array.from(document.querySelectorAll("#base, #detail, .frame canvas"));
            const before = canvases.map(pixel);
            window.restored = () => before.every((p, i) => p[3] === 255 &&
                p.toString() === pixel(canvases[i]).toString());
            for (const c of canvases) c.width = c.width;
            return click.call(this);
        };
    }""")
    page.locator("#export").tap()
    dialog = page.locator("#saver")
    quality = dialog.get_by_role("slider", name="Quality")
    track = quality.bounding_box()
    bar = quality.locator("i").bounding_box()
    if bar["x"] < track["x"] - .1 or bar["x"] + bar["width"] > track["x"] + track["width"] + .1:
        raise ValueError("quality fill extends outside the track")
    quality.press("ArrowLeft")
    expect(quality).to_have_attribute("aria-valuenow", "91")
    quality.press("Home")
    expect(quality).to_have_attribute("aria-valuenow", "92")
    with page.expect_download() as download:
        dialog.get_by_role("button", name="Export", exact=True).tap()
    name = download.value.suggested_filename
    if name != "20240229_191021.jpg":
        raise ValueError(f"unexpected download name {name}")
    notice = page.locator("#notice")
    expect(notice).to_contain_text("Saved to Downloads")
    expect(notice).to_contain_text(name)
    size = download.value.path().stat().st_size
    expect(notice).to_contain_text(f"{size / 1024:.1f} KiB" if size < 1048576 else f"{size / 1048576:.1f} MiB")
    page.wait_for_function("() => window.restored()", timeout=10000)
    expect(page.locator("#detail")).to_be_visible()
    page.evaluate("""() => {
        for (const c of document.querySelectorAll("#detail, .frame canvas")) c.width = c.width;
        document.dispatchEvent(new Event("visibilitychange"));
    }""")
    page.wait_for_function("() => window.restored()", timeout=10000)
    check_thumb_edge()
    # Sharing belongs to the download even after moving to the next frame.
    page.locator(".frame").nth(1).tap()
    ready(page)
    expect(page.locator(".frame.on")).to_have_attribute("title", "DSC_0024.dng")
    notice.get_by_role("button", name="Share").tap()
    if page.evaluate("window.shared") != {"active": True, "name": name, "size": size, "type": "image/jpeg"}:
        raise ValueError("Share did not pass the exported file on a user tap")
    shared = page.evaluate("""async () => Array.from(new Uint8Array(
        await crypto.subtle.digest('SHA-256', await window.sharedFile.arrayBuffer())))""")
    if bytes(shared) != sha256(download.value.path().read_bytes()).digest():
        raise ValueError("Share passed different bytes than the JPEG download")
    page.locator(".frame").first.tap()
    ready(page)
    page.locator("#tabs button").last.tap()
    page.locator("#inspect").tap()
    expect(page.locator("#raw-title")).to_have_text("Development steps")
    expect(page.locator("#raw-png")).to_be_enabled(timeout=30000)
    descriptions = set()
    for i in range(4):
        button = page.locator(f"#raw-stage-{i}")
        expect(button).to_be_in_viewport(ratio=1)
        button.tap()
        expect(button).to_have_attribute("aria-pressed", "true")
        expect(page.locator("#raw-png")).to_be_enabled(timeout=30000)
        descriptions.add(page.locator("#raw-step").inner_text())
    if "" in descriptions or len(descriptions) != 4:
        raise ValueError("each development stage should have its own explanation")
    resume_steps(page)
    page.locator("#raw-close").tap()
    expect(page.locator("#details")).to_be_visible()
    # Adding a photo should bring its thumbnail into the narrow filmstrip.
    page.locator("#file").set_input_files(SAMPLE)
    ready(page)
    expect(page.locator(".frame")).to_have_count(4)
    selected = page.locator(".frame.on canvas")
    expect(selected).to_be_in_viewport(ratio=1)
    thumb = selected.bounding_box()
    strip = page.locator("#strip").bounding_box()
    if thumb["x"] + thumb["width"] + 2 > strip["x"] + strip["width"]:
        raise ValueError("filmstrip clips the selected photo outline")
    page.context.close()


def hold(page):
    """A resting finger shows the original. A moving one does not."""
    page.locator(".presets button").last.tap()
    area = page.locator("#stage").bounding_box()
    x, y = area["x"] + area["width"] * .4, area["y"] + area["height"] * .5
    original = page.locator("#original")
    swipe(page, [(x, y)], [(x, y)], held=lambda: expect(original).to_be_visible())
    expect(original).to_be_hidden()
    swipe(page, [(x, y)], [(x + 60, y)], held=lambda: page.wait_for_timeout(500) or expect(original).to_be_hidden())
    page.locator("#undo").tap()
    expect(page.locator("#undo")).to_be_disabled()


def rotate_over_slider(page):
    """A queued move still belongs to the portrait track after a resize."""
    track = page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)
    size, box = page.viewport_size, track.bounding_box()

    def touch(event, fraction):
        track.dispatch_event(event, dict(pointerType="touch", pointerId=7, isPrimary=True,
                                         buttons=0 if event == "pointerup" else 1,
                                         clientX=box["x"] + box["width"] * fraction,
                                         clientY=box["y"] + box["height"] / 2))

    touch("pointerdown", .50)
    touch("pointermove", .59)
    page.set_viewport_size({"width": size["height"], "height": size["width"]})
    assert abs(track.bounding_box()["width"] - box["width"]) > 25
    touch("pointermove", .70)
    touch("pointerup", .70)
    value = float(track.get_attribute("aria-valuenow"))
    if abs(value - 2) > .05:
        raise ValueError(f"exposure jumped to {value} after rotation")
    page.set_viewport_size(size)
    page.locator("#undo").tap()
    expect(track).to_have_attribute("aria-valuenow", "0")


def scroll_over_slider(page):
    temperature = page.locator("#adjust").get_by_role("slider", name="Temperature")
    temperature.scroll_into_view_if_needed()
    box = temperature.bounding_box()
    x, y = box["x"] + box["width"] / 4, box["y"] + box["height"] / 2
    original = temperature.get_attribute("aria-valuenow")
    # A tap while kinetic scrolling is still active stops the scroll.
    # Wait for the panel to settle before selecting the next tool.
    panel = page.locator("#adjust")
    top = panel.evaluate("panel => panel.scrollTop")
    panel.evaluate("""panel => {
        const top = panel.scrollTop;
        panel.addEventListener("scrollend", () => { panel.scrolled = panel.scrollTop - top > 25; });
    }""")
    swipe(page, [(x, y)], [(x + 2, y - 150)])
    expect(panel).to_have_js_property("scrolled", True)
    if panel.evaluate("panel => panel.scrollTop") - top < 25:
        raise ValueError("vertical drag over a slider did not scroll the panel")
    expect(temperature).to_have_attribute("aria-valuenow", original)


def phone(page, rgb, raw):
    page.locator(".sample").tap()
    ready(page)
    expect(page.locator("#notice")).to_contain_text("Hold to see the original")
    expect(page.locator("#strip")).to_be_hidden()
    expect(page.locator("#copy")).to_be_hidden()
    for button in page.locator("header button:visible").all():
        expect(button).to_be_in_viewport(ratio=1)
    expect(page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)).to_be_in_viewport(ratio=1)
    full_size(page, rgb, raw)
    drag_preview(page, "#base", touch=True)
    rotate_over_slider(page)
    hold(page)
    page.locator("#full").tap()
    drag_preview(page, "#detail", touch=True)
    page.locator("#fit").tap()
    if page.context.browser.browser_type.name == "chromium":
        scroll_over_slider(page)
    else:
        print("SKIP native swipe scrolling (requires Chromium CDP)", flush=True)
    page.locator("#tabs").get_by_role("button", name="Local", exact=True).tap()
    page.locator(".add").get_by_role("button", name="Radial", exact=True).tap()
    before = page.locator("#zoom").inner_text()
    # Start on the photo, clear of the floating zoom buttons.
    photo = page.locator("#base").bounding_box()
    y = photo["y"] + photo["height"] / 2
    x = photo["x"] + photo["width"] / 2
    swipe(page, [(x - 55, y), (x + 55, y)], [(x - 130, y), (x + 130, y)])
    expect(page.locator("#zoom")).not_to_have_text(before)
    expect(page.locator(".local")).to_have_count(0)
    expect(page.locator("#undo")).to_be_disabled()
    page.locator("#fit").tap()
    page.locator("#home").tap()
    page.locator("#language").tap()
    expect(page.locator("#choose")).to_contain_text("选择照片")
    page.locator(".sample").tap()
    ready(page)
    expect(page.locator("#export")).to_have_text("导出")
    page.set_viewport_size({"width": 390, "height": 844})
    expect(page.locator("#full")).to_be_in_viewport(ratio=1)
    page.set_viewport_size({"width": 667, "height": 375})
    page.evaluate("() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))")
    if page.locator("#base").bounding_box()["height"] <= 140:
        raise ValueError("landscape photo is too short")
    page.context.close()


def unmatched_preview(page):
    # A color DNG with a valid but featureless preview offers Camera until
    # the first tap reveals that the preview cannot guide a color match.
    with tempfile.TemporaryDirectory() as folder:
        photo = Path(folder) / "gray-preview.dng"
        y, x = np.indices((192, 256))
        write_linear(photo, np.stack((x * 250, y * 300, x * y), axis=-1).astype("u2"), {})
        with tifffile.TiffWriter(photo, append=True) as tif:
            tif.write(np.full((96, 128, 3), 128, "u1"), photometric="rgb", metadata=None, subfiletype=1)
        page.locator("#file").set_input_files(photo)
        ready(page)
        camera = page.locator(".presets button:has(canvas)")
        # An iOS GPU restart may clear just the camera swatch in the
        # foreground. The next edit should restore it without a pageshow.
        page.wait_for_function("""() => [...document.querySelectorAll('.presets i')]
            .every(i => i.style.backgroundImage.startsWith('url('))""")
        camera.locator("canvas").evaluate("""c => {
            const pixels = c.toDataURL();
            c.width = c.width;
            if (pixels === c.toDataURL()) throw Error("Camera was already blank");
            window.cameraRestored = () => c.toDataURL() === pixels;
        }""")
        expose(page, "#adjust", 1.2)
        page.wait_for_function("() => cameraRestored()", timeout=5000)
        page.locator("#undo").tap()
        expect(camera).to_have_css("opacity", "1")
        camera.tap()
        warning = page.locator("#notice").filter(
            has_text="Nothing brought the photo closer to the camera's picture. It is unchanged."
        )
        expect(warning).to_be_visible()
        expect(camera).to_have_css("opacity", "0.4")
        expect(camera).to_have_attribute("title", "This photo cannot match the picture the camera made")
        expect(camera).to_have_attribute("aria-pressed", "false")
        expect(page.locator("#undo")).to_be_disabled()
    page.locator("#file").set_input_files(SAMPLE)
    ready(page)
    expect(camera).to_be_hidden()
    if warning.is_visible():
        raise ValueError("the previous photo's camera warning survived the switch")


def brush_recipe(page, html):
    """Paint on a phone, then drop its saved recipe on a fresh desktop copy."""
    # Mobile and desktop use different JPEG restart intervals. Compare pixels.
    def pixels(p):
        with Image.open(download(p, "JPEG")) as image:
            return np.asarray(image, dtype=np.int16)

    page.locator("#file").set_input_files(SAMPLE)
    ready(page)
    original = pixels(page)
    page.locator("#tabs").get_by_role("button", name="Local", exact=True).tap()
    page.locator(".add").get_by_role("button", name="Brush", exact=True).tap()
    box = page.locator("#base").bounding_box()
    y = box["y"] + box["height"] / 2
    x = box["x"] + box["width"] / 2
    page.touchscreen.tap(x - .3 * box["width"], y)
    swipe(page, [(x - .1 * box["width"], y)], [(x + .2 * box["width"], y)])
    expose(page, "#masks", -1.7)
    painted = pixels(page)
    delta = original - painted
    # The tap and the middle of the stroke should both be darker.
    for col in (384, 960):
        if delta[520:560, col - 20:col + 20].mean() < 10:
            raise ValueError(f"missing brush mark at {col},540")
    if delta[:100].any():
        raise ValueError("brush changed the top of the photograph")
    page.locator("#export").tap()
    box = page.locator("#saver")
    save = box.get_by_role("button", name="Save recipe", exact=True)
    with page.expect_download() as event:
        save.tap()
    recipe = event.value
    if recipe.suggested_filename != "20240229_191021.moondng.json":
        raise ValueError(f"unexpected recipe name: {recipe.suggested_filename}")
    expect(box.locator("#export-status")).to_contain_text(recipe.suggested_filename)
    payload = dict(name=recipe.suggested_filename, mimeType="application/json", buffer=recipe.path().read_bytes())
    browser = page.context.browser
    page.context.close()

    errors = []
    desktop = open_page(browser, html, errors)
    desktop.locator("#file").set_input_files(SAMPLE)
    ready(desktop)
    desktop.locator("#stage").drop({"files": payload})
    expect(desktop.locator("#notice")).to_contain_text("Recipe applied")
    np.testing.assert_array_equal(pixels(desktop), painted, err_msg="dropping the recipe changed the brush marks")
    desktop.locator("#undo").click()
    np.testing.assert_array_equal(pixels(desktop), original, err_msg="undo did not restore the original")
    # Windows editors can save the same JSON with either UTF-16 byte order.
    exposure = desktop.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)
    for encoding in ("utf-8", "utf-16-le", "utf-16-be"):
        data = ("\ufeff" + RECIPE.read_text()).encode(encoding)
        desktop.locator("#stage").drop({"files": dict(payload, buffer=data)})
        expect(exposure, encoding).to_have_attribute("aria-valuenow", "0.8")
        desktop.locator("#undo").click()
        expect(exposure).to_have_attribute("aria-valuenow", "0")
    desktop.locator("#stage").drop({"files": dict(payload, buffer=b"\xfe\xff\x00{")})
    expect(desktop.locator("#notice")).to_contain_text("not a recipe")
    expect(desktop.locator("#undo")).to_be_disabled()
    desktop.context.close()
    if errors:
        raise ValueError(errors)


def unavailable_engine(page, path):
    # With WebAssembly turned off, WebKit still hands bytes to a real worker.
    # The worker must reply, even when WebAssembly.RuntimeError is absent.
    page.add_init_script("""{
        Object.defineProperty(navigator, "vendor", {value: "Apple Computer, Inc."});
        const url = URL.createObjectURL;
        URL.createObjectURL = blob => url(blob.type === "text/javascript"
            ? new Blob(["self.WebAssembly = undefined;\\n", blob], {type: blob.type}) : blob);
    }""")
    page.goto(path.resolve().as_uri())
    expect(page.locator("#notice")).to_contain_text("This browser cannot run the engine")
    page.locator("#file").set_input_files(SAMPLE)
    expect(page.locator("#choose-wait")).to_be_hidden()
    expect(page.locator("#notice")).to_be_visible()
    page.context.close()


def interrupted_open(page):
    def color_noise_jpeg():
        # Cross several strip boundaries without denoising the whole image in CI.
        page.locator("#file").set_input_files({
            "name": "noise.moondng.json", "mimeType": "application/json",
            "buffer": b'{"color_noise":39,"geometry":{"width":0.25,"height":0.5}}',
        })
        expect(page.locator("#notice")).to_contain_text("Recipe applied")
        ready(page)
        return download(page, "JPEG", option="Standard").read_bytes()

    # Hold the decode after the real file header. The browser writes the
    # marker itself, just as it would before an unexpected termination.
    page.locator("#file").set_input_files(SAMPLE)
    ready(page)
    original = download(page, "JPEG").read_bytes()
    original_hdr = download(page, "JPEG", option="HDR").read_bytes()
    if b"hdrgm:GainMapMax" not in original_hdr:
        raise ValueError("expected a gain map in the reference JPEG")
    denoised = color_noise_jpeg()
    with Image.open(BytesIO(denoised)) as image:
        if image.size != (480, 540):
            raise ValueError(f"wrong reference crop for noise reduction: {image.size}")
    # Reload restores the last edits. Keep the plain SDR and HDR controls first.
    page.locator("#undo").click()
    expect(page.locator("#undo")).to_be_disabled()
    page.add_init_script("""{
        const post = Worker.prototype.postMessage;
        window.bands = [];
        addEventListener("pagehide", e => {
            if (window.killed) e.stopImmediatePropagation();
        });
        Worker.prototype.postMessage = function(...args) {
            const m = args[0];
            if (m.kind === "open" && window.holdOpen) return;
            if (m.kind === "strip") bands.push(JSON.parse(m.request).height);
            return post.apply(this, args);
        };
    }""")
    marker = "sessionStorage.getItem('moondng-processing')"
    if page.evaluate(marker):
        raise ValueError("successful export left a recovery marker")

    def reload_and_start_decode():
        page.reload()
        page.locator("html.started").wait_for()
        if page.evaluate(marker) or "uses less memory" in page.locator("#notice").text_content():
            raise ValueError("a normal reload triggered crash recovery")
        page.evaluate("window.holdOpen = true")
        page.locator("#file").set_input_files(SAMPLE)
        page.wait_for_function(f"() => {marker} === '1920×1080'", timeout=5000)

    reload_and_start_decode()
    reload_and_start_decode()  # Refresh while the previous decode is pending.
    # A cached page can resume its decode on Back, unlike a fresh load.
    page.evaluate("dispatchEvent(new PageTransitionEvent('pagehide', {persisted:true}))")
    if page.evaluate(marker):
        raise ValueError("a suspended page left a marker for the next page")
    page.evaluate("dispatchEvent(new PageTransitionEvent('pageshow', {persisted:true}))")
    if page.evaluate(marker) != "1920×1080":
        raise ValueError("a resumed decode lost its crash marker")
    # A killed renderer gets no pagehide. Suppress that event on this
    # navigation only, without manufacturing the marker in the test.
    page.evaluate("window.killed = true")
    page.reload()
    expect(page.locator("#notice")).to_contain_text("This time it uses less memory")
    expect(page.locator("#notice")).to_be_visible()
    with page.expect_file_chooser() as chosen:
        page.locator("#choose").tap()
    chosen.value.set_files(SAMPLE)
    ready(page)
    if page.evaluate(marker) or len(page.workers) != 1:
        raise ValueError("recovery must finish on one worker and clear the marker")
    if page.locator("#base").evaluate("c => Math.max(c.width, c.height)") > 720:
        raise ValueError("recovery preview is too large")
    for mode, reference in (("Standard", original), ("HDR", original_hdr)):
        page.evaluate("bands.length = 0")
        if download(page, "JPEG", option=mode).read_bytes() != reference:
            raise ValueError(f"recovery changed {mode} JPEG content or restart boundaries")
        if page.evaluate("Math.max(...bands)") != 16 or page.evaluate(marker):
            raise ValueError(f"expected 16-row {mode} recovery bands and a clean finish")
    page.evaluate("bands.length = 0")
    if color_noise_jpeg() != denoised or page.evaluate("Math.max(...bands)") != 16:
        raise ValueError("color noise reduction changed the JPEG in 16-row recovery bands")
    page.reload()
    page.locator("html.started").wait_for()
    expect(page.locator("#notice")).not_to_contain_text("This time it uses less memory")
    page.context.close()


def count_strip_reads(page, path, cores):
    page.add_init_script("""{
        Object.defineProperty(navigator, "hardwareConcurrency", {value: CORES});
        const post = Worker.prototype.postMessage;
        window.rereads = window.localBlocks = window.startedHands = 0;
        Worker.prototype.postMessage = function(...args) {
            const message = args[0];
            if (message.kind === "start") {
                this.addEventListener("message", ({data}) => {
                    if (data.kind === "start" && !data.error) window.startedHands++;
                });
            }
            if (message.kind === "decode") {
                window.rereads++;
                if (message.keep && !message.send) window.localBlocks++;
            }
            return post.apply(this, args);
        };
    }""".replace("CORES", str(cores)))
    page.goto(path.resolve().as_uri())
    page.locator("html.started").wait_for()


def phone_strips(page, path):
    # The second hand has no RAW copy. It can encode a transferred strip
    # while the first renders from its own samples. Check the short end too.
    page.add_init_script("""{
        Object.defineProperty(navigator, "hardwareConcurrency", {value: +sessionStorage.getItem("hands") || 1});
        const post = Worker.prototype.postMessage;
        window.encoders = new Set();
        window.reused = false;
        Worker.prototype.postMessage = function(message, ...args) {
            if (message.kind === "strip") encoders.add(this);
            if (message.kind === "tile" && message.buffer?.byteLength) window.reused = true;
            return post.call(this, message, ...args);
        };
    }""")
    with tempfile.TemporaryDirectory() as folder:
        photo = Path(folder) / "strips.dng"
        y, x = np.indices((1025, 512))
        write_linear(photo, np.stack((x * 127, y * 151, x * y), axis=-1).astype("u2"), {})
        page.goto(path.resolve().as_uri())
        page.locator("html.started").wait_for()
        page.locator("#file").set_input_files(photo)
        ready(page)
        original = download(page, "JPEG").read_bytes()
        page.evaluate('sessionStorage.setItem("hands", "2")')
        page.reload()
        page.locator("html.started").wait_for()
        page.locator("#file").set_input_files(photo)
        ready(page)
        if original != download(page, "JPEG").read_bytes():
            raise ValueError("sharing JPEG strips changed the downloaded file")
        if page.evaluate("encoders.size") != 2:
            raise ValueError("expected both workers to encode JPEG strips")
        if not page.evaluate("reused"):
            raise ValueError("expected the helper to return its strip buffer for reuse")
    page.context.close()


def bayer_strips(page, path):
    # With at most two workers the first one can decode the strips from
    # the file it already read to look for an embedded preview.
    count_strip_reads(page, path, 2)
    samples, tags, _ = bayer(1, [0, 1, 2])
    with tempfile.TemporaryDirectory() as folder:
        photo = Path(folder) / "strips.dng"
        write_cfa(photo, samples, tags)
        page.locator("#file").set_input_files(photo)
        ready(page)
        if download(page, "Data").read_bytes() != samples.astype("<u2").tobytes():
            raise ValueError("Bayer strips changed during import")
        if page.evaluate("window.rereads"):
            raise ValueError("small worker pool reread Bayer strips from the file")
    page.context.close()


def padded_strips(page, path):
    # Word padding after odd-length strips belongs in the same read.
    # A larger hole must still start a separate file read.
    count_strip_reads(page, path, 5)
    page.wait_for_function("() => window.startedHands === 3")
    samples, tags, _ = bayer(1, [0, 1, 2])
    samples = (samples[:, :-1] >> 8).astype("u1")
    tags[50829] = ("I", (1, 3, *samples.shape))
    with tempfile.TemporaryDirectory() as folder:
        photo = Path(folder) / "padded.dng"
        write_cfa(photo, samples, tags)
        source = photo.read_bytes()
        with tifffile.TiffFile(photo, mode="r+") as tif, photo.open("ab") as out:
            image = tif.pages[0]
            offsets = []
            for pos, size, gap in zip(image.dataoffsets, image.databytecounts, (0, 1, 3, 1), strict=True):
                out.write(b"\xff" * gap)
                offsets.append(out.tell())
                out.write(source[pos:pos + size])
            image.tags[273].overwrite(offsets)
        page.locator("#file").set_input_files(photo)
        ready(page)
        if download(page, "Data").read_bytes() != samples.astype("<u2").tobytes():
            raise ValueError("padding entered the decoded Bayer strips")
        reads = page.evaluate("window.rereads")
        if reads != 2:
            raise ValueError(f"expected two padded batches, got {reads} reads")
    page.context.close()


def phone_blocks(page, path):
    # A three-channel image large enough to give each worker its own batch.
    # The worker assembling the sensor can keep what it decodes in place.
    count_strip_reads(page, path, 8)
    page.wait_for_function("() => window.startedHands === 3")
    samples = np.random.default_rng(7751).integers(65536, size=(1031, 1043, 3), dtype="<u2")
    tags = {50721: ("2i", np.eye(3)), 50728: ("2I", [.75, 1, .8])}
    with tempfile.TemporaryDirectory() as folder:
        photo = Path(folder) / "linear.dng"
        write_cfa(photo, samples, tags)
        page.locator("#file").set_input_files(photo)
        ready(page)
        if download(page, "Data").read_bytes() != samples.tobytes():
            raise ValueError("phone lost LinearRaw samples when assembling batches")
        if not page.evaluate("window.localBlocks > 0 && window.rereads > window.localBlocks"):
            raise ValueError("expected both local and transferred LinearRaw batches")
    page.context.close()


def phone_switch(page, path):
    trace_switches(page, path)
    page.locator("#file").set_input_files([SAMPLE, SAMPLE])
    ready(page)
    # Tap one cell three times before its first reply. A failed open,
    # unlike an open still in progress, must allow a retry on the same cell.
    opens = page.locator(".frame").last.evaluate("""frame => {
        const before = sources.length;
        window.failOpen = true;
        for (let i = 0; i < 3; i++) frame.click();
        return sources.length - before;
    }""")
    if opens != 1:
        raise ValueError(f"tapping the same loading photo started {opens} decodes")
    expect(page.locator("#load-error")).to_be_visible()
    page.locator(".frame").last.tap()
    ready(page)
    expect(page.locator(".frame").last).to_have_class(re.compile(r"\bon\b"))
    # Select the previous photo, then change our mind before its open
    # can reply. A single-block decode would otherwise hold up the queue.
    expose(page, "#adjust", .8)
    before = download(page).read_bytes()
    cancelled = page.locator(".frame").evaluate_all("""([first, second]) => {
        first.click();
        const worker = sources.at(-1);
        second.click();
        return stopped.has(worker);
    }""")
    ready(page)
    if not cancelled:
        raise ValueError("a cancelled phone decode still occupied the source worker")
    if download(page).read_bytes() != before:
        raise ValueError("a quick switch changed the selected photo or lost its edits")
    # A phone's linear memories cannot shrink. Keep them for small files,
    # but release the previous high-water mark before another large open.
    page.locator(".frame").first.tap()
    ready(page)
    if not page.evaluate("sources.at(-1) === sources.at(-2)"):
        raise ValueError("switching two small photos unnecessarily restarted the phone workers")
    with tempfile.TemporaryDirectory() as folder:
        large = Path(folder) / "padded.dng"
        shutil.copyfile(SAMPLE, large)
        with large.open("ab") as f:
            f.truncate(64 * 1024**2)
        page.locator("#file").set_input_files(large)
        ready(page)
        if not page.evaluate("stopped.has(sources.at(-2)) && !stopped.has(sources.at(-1))"):
            raise ValueError("the phone reused the same linear memory across a large switch")
        page.locator(".frame").nth(1).tap()
        ready(page)
        if download(page).read_bytes() != before:
            raise ValueError("returning from a large photo lost the earlier edits")
    page.context.close()


def panorama(page, path):
    # With three workers, PPM transfers LinearRaw strips between workers.
    # PNG renders on the worker holding the original samples.
    page.add_init_script('Object.defineProperty(navigator, "hardwareConcurrency", {value: 5})')
    page.goto(path.resolve().as_uri())
    page.locator("html.started").wait_for()
    height = 16
    with tempfile.TemporaryDirectory() as folder:
        for width, turn, bits in ((65501, False, 8), (70000, False, 8), (65536, False, 16), (70000, True, 16)):
            y, x = np.ogrid[:height, :width]
            ramp = ((53 * x + 137 * y) % 65536).astype(np.uint16)
            source = np.rot90(ramp) if turn else ramp
            photo = Path(folder) / f"panorama-{source.shape[1]}x{source.shape[0]}.dng"
            write_linear(photo, source, {})
            page.locator("#file").set_input_files(photo)
            ready(page)
            if turn:
                # A tall source turned in the editor needs a full-height tile.
                page.get_by_role("button", name="Crop", exact=True).click()
                crop = page.locator("#crop")
                crop.get_by_role("button", name="Turn right", exact=True).click()
                crop.get_by_role("button", name="Done", exact=True).click()
            if width == 65501:
                page.locator("#export").click()
                box = page.locator("#saver")
                box.get_by_role("button", name="JPEG", exact=True).click()
                box.get_by_role("button", name="Export", exact=True).click()
                expect(page.locator("#notice")).to_contain_text("65,500")
            png = imagecodecs.png_decode(download(page, "PNG", bits).read_bytes())
            if png.shape != (height, width, 3) or png.dtype != (np.uint8 if bits == 8 else np.uint16):
                raise ValueError(f"panorama PNG{bits}: got {png.shape} {png.dtype}")
            ppm = download(page, "PPM", bits).read_bytes()
            header = f"P6\n{width} {height}\n{2**bits - 1}\n".encode()
            if ppm != header + png.astype(png.dtype.newbyteorder(">"), copy=False).tobytes():
                raise ValueError(f"{photo.name}: PPM{bits} differs from PNG{bits}")
    page.context.close()


def low_memory(page):
    # A real Wasm memory.grow failure on #7280 should not look like a
    # malformed TIFF. The next, smaller file must open in the same tab.
    page.locator("#file").set_input_files(SAMPLE)
    problem = page.locator("#load-error")
    expect(problem).to_contain_text("Not enough memory", timeout=30000)
    expect(page.locator("#export")).to_be_disabled()
    page.locator("#language").click()
    expect(problem).to_contain_text("内存")
    page.locator("#language").click()
    with page.expect_file_chooser() as picker:
        page.locator("#retry").click()
    ramp = np.broadcast_to(np.arange(128, dtype="<u2") * 400, (96, 128))
    small = fixture(width=128, height=96, samples=ramp.tobytes())
    picker.value.set_files({"name": "small.dng", "mimeType": "image/x-adobe-dng", "buffer": small})
    ready(page)
    expect(problem).to_be_hidden()
    with Image.open(download(page, "JPEG")) as image:
        image.load()
        if image.size != (96, 128):
            raise ValueError(f"wrong photo after memory error: {image.size}")
    page.context.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--html", type=Path, help="test an existing standalone build")
    parser.add_argument("--cli", type=Path, help="native moondng executable (built if omitted)")
    browser_arguments(parser)
    sections = (desktop, phone, phone_export, batch_export, dng_options, brush_recipe, unmatched_preview, studio_files, unfinished_control,
                unfinished_tools, zoom_presets,
                merge_pair, low_memory, panorama, phone_strips, bayer_strips, switch_large, late_bayer_export, interrupted_open,
                unavailable_engine, pending_adjustment, padded_strips, phone_blocks, phone_switch)
    parser.add_argument("--section", action="append", choices=[s.__name__ for s in sections],
                        help="run just this section (repeatable, default: all)")
    parser.add_argument("--jobs", type=int, default=1, help="parallel browser sections (default: 1)")
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    if args.section:
        sections = [s for s in sections if s.__name__ in args.section]
    if args.engine != "chromium" and (phone in sections or brush_recipe in sections):
        print(f"{args.engine}: using touch PointerEvents for drag, hold and pinch (no CDP)", flush=True)
    if args.engine != "chromium" and low_memory in sections:
        print(f"{args.engine}: SKIP low_memory (the Wasm page limit uses a V8 flag)", flush=True)
        sections = [s for s in sections if s is not low_memory]
        if not sections:
            parser.error("no runnable sections for this engine")
    with tempfile.TemporaryDirectory() as folder:
        path = args.html or Path(folder) / "studio.html"
        if not args.html:
            subprocess.run([sys.executable, ROOT / "studio/build.py", path], check=True)

        references = {brush_recipe: (path,)}
        cli = args.cli
        if not cli and any(s in sections for s in (desktop, phone, studio_files, merge_pair, pending_adjustment)):
            subprocess.run(["moon", "build", "--release", "--target", "native", "cmd/moondng"], cwd=ROOT, check=True)
            cli = ROOT / "_build/native/release/build/cmd/moondng/moondng.exe"
        references[studio_files] = (path, cli)
        if desktop in sections or phone in sections:
            png, samples = Path(folder) / "sigma.png", Path(folder) / "sigma.raw"
            subprocess.run([cli, "develop", SAMPLE, png, "--algorithm", "ahd", "--bits", "16"], check=True)
            subprocess.run([cli, "raw", SAMPLE, samples], check=True)
            rgb = imagecodecs.png_decode(png.read_bytes())
            if rgb.shape != (1080, 1920, 3) or rgb.dtype != np.uint16:
                raise ValueError(f"expected the Sigma RGB16 reference, got {rgb.shape} {rgb.dtype}")
            references[desktop] = references[phone] = (rgb, samples.read_bytes())
        if merge_pair in sections:
            pair = Path(folder) / "pair.raw"
            subprocess.run([cli, "burst", SAMPLE, SAMPLE, pair], check=True, stdout=subprocess.DEVNULL)
            references[merge_pair] = (pair.read_bytes(),)
        if pending_adjustment in sections:
            recipe = json.loads(RECIPE.read_text())
            recipe["edits"]["exposure"] = 0
            settings, neutral = Path(folder) / "default.json", Path(folder) / "neutral.dng"
            settings.write_text(json.dumps(recipe))
            subprocess.run([cli, "convert", SAMPLE, neutral, "--recipe", settings], check=True)
            references[pending_adjustment] = (neutral,)

        def run_section(section):
            errors = []
            with sync_playwright() as pw:
                options = browser_options(args, limit_memory=section is low_memory)
                browser = getattr(pw, args.engine).launch(**options)
                try:
                    mobile = section in (phone, phone_export, phone_strips, phone_blocks, phone_switch, brush_recipe,
                                         unmatched_preview, interrupted_open, unavailable_engine, studio_files, merge_pair)
                    if section in (panorama, phone_strips, bayer_strips, padded_strips, phone_blocks, phone_switch,
                                   switch_large, late_bayer_export, unavailable_engine, pending_adjustment):
                        # Install the simulated environment before the first navigation.
                        # A throwaway load can leave WebKit starting workers during reload.
                        section(new_page(browser, errors, mobile=mobile), path, *references.get(section, ()))
                    else:
                        section(open_page(browser, path, errors, mobile=mobile), *references.get(section, ()))
                finally:
                    browser.close()
                if errors:
                    raise ValueError(f"{section.__name__}: external requests or page errors: {errors}")
                print(f"{args.engine} {browser.version}: {section.__name__} passed", flush=True)

        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            jobs = [pool.submit(run_section, section) for section in sections]
            for job in jobs:
                job.result()


if __name__ == "__main__":
    main()
