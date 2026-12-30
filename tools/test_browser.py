#!/usr/bin/env python3
"""Exercise the local HTML with Playwright and compare downloads with the native CLI."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zlib

import imagecodecs
import numpy as np
from playwright.sync_api import expect, sync_playwright

from test_cli import RECIPE, fixture
from verify_raw import read_samples, sample_file


ROOT = Path(__file__).resolve().parents[1]


def display_samples(element):
    # Decode a downloaded PNG in the browser's own color-managed image viewer.
    return element.evaluate("""async source => {
        if (source.decode) await source.decode();
        const canvas = document.createElement("canvas");
        canvas.width = source.naturalWidth || source.width;
        canvas.height = source.naturalHeight || source.height;
        const ctx = canvas.getContext("2d");
        ctx.drawImage(source, 0, 0);
        // WebKit can leave the first draw transparent just after img.decode().
        // The exported RGB PNG is opaque. Redraw only an unpainted image.
        if (source.decode && ctx.getImageData(0, 0, 1, 1).data[3] === 0) {
            await new Promise(requestAnimationFrame);
            ctx.drawImage(source, 0, 0);
        }
        const pixels = ctx.getImageData(0, 0, canvas.width, canvas.height).data;
        const samples = [];
        for (let y = canvas.height <= 40 ? 0 : 40; y < canvas.height; y += canvas.height <= 40 ? 1 : 96) {
            for (let x = canvas.width <= 40 ? 0 : 40; x < canvas.width; x += canvas.width <= 40 ? 1 : 96) {
                const i = (y * canvas.width + x) * 4;
                if (source.decode && pixels[i + 3] !== 255) throw new Error("PNG sample is not opaque");
                samples.push(pixels[i], pixels[i + 1], pixels[i + 2]);
            }
        }
        return [canvas.width, canvas.height, samples];
    }""")


def compare_display(path, preview, viewer, linear):
    # Read the actual PNG samples, independent of the browser's color pipeline.
    image = imagecodecs.png_decode(path.read_bytes())
    y, x = (slice(None) if side <= 40 else slice(40, None, 96) for side in image.shape[:2])
    raw = image[y, x].ravel()

    def display(channel):
        v = channel / np.iinfo(channel.dtype).max
        if linear:
            v = np.where(v <= .0031308, v * 12.92, 1.055 * v ** (1 / 2.4) - .055)
        return np.rint(v * 255).astype(int)

    reference = display(raw)
    error = abs(reference - preview).max()
    if error != 0:
        raise ValueError(f"preview differs from the PNG samples by {error} display codes")
    full = abs(reference - viewer).max()
    # Chromium 159 reads the high byte before applying gAMA to linear RGB16.
    # Require a match to one of the two pipelines for the entire set of sites.
    if full > 1:
        if not linear or raw.dtype != np.uint16:
            raise ValueError(f"reopened PNG off by {full} codes")
        reduced = abs(display((raw >> 8).astype(np.uint8)) - viewer).max()
        if reduced > 1:
            raise ValueError(f"reopened PNG off by {full} full-depth / {reduced} high-byte codes")
        print(f"  viewer uses high-byte linear conversion, max difference {reduced} (full {full})")
    return error


def detail(page, name):
    return page.locator("#details dt").filter(has_text=re.compile(f"^{re.escape(name)}$")).locator("xpath=following-sibling::dd[1]")


def version(page, number, notices=0):
    expect(detail(page, "DNG")).to_have_text(number)
    header = page.locator("#details h3").filter(has_text="兼容性")
    expect(header).to_have_text("兼容性" + (f" · {notices} 项提示" if notices else ""))


def details(page):
    expect(page.locator("#export")).to_be_enabled(timeout=60000)
    page.locator("html.open:not(.waiting) #base:visible").wait_for()
    if not page.locator("#details").is_visible():
        page.locator("#tabs button").nth(3).click()
    expect(page.locator("#inspect")).to_be_visible(timeout=30000)


def inspect_photo(page):
    details(page)
    page.locator("#inspect").click()
    expect(page.locator("#raw-title")).to_have_text("显影过程")
    expect(page.locator("#raw-stage button")).to_have_count(4)
    expect(page.locator("#raw-exposure, #raw-brightness, #raw-saturation, #raw-temperature, #raw-tint")).to_have_count(0)
    expect(page.locator("#raw-png")).to_be_enabled(timeout=60000)
    expect(page.locator("#raw-photo")).to_be_visible()
    expect(page.locator("#raw-status")).to_be_hidden()
    # The view starts with the sensor. Most checks here need the last step.
    final = page.locator("#raw-stage-3")
    expect(final).to_have_attribute("aria-pressed", "false")
    final.click()
    expect(page.locator("#raw-png")).to_be_enabled(timeout=60000)


def check_split_history(page):
    """A half turn changes sensor coordinates without changing canvas size."""
    def control(name):
        return page.locator("#raw-" + name)

    control("stage-0").click()
    expect(control("png")).to_be_enabled()
    control("orientation").select_option("3")
    expect(control("png")).to_be_enabled()
    for action, expected in (("undo", "0"), ("redo", "3"), ("reset", "0")):
        control("compare").click()
        expect(control("reference")).to_be_visible()
        control(action).click()
        expect(control("png")).to_be_enabled()
        expect(control("orientation")).to_have_value(expected)
        expect(control("reference")).to_be_hidden()
        expect(control("divider")).to_be_hidden()


def check_magnifier(page):
    """Squares have the color of the filter that the readout names."""
    page.locator("#raw-stage-0").click()
    expect(page.locator("#raw-png")).to_be_enabled(timeout=60000)
    seen = set()
    box = page.locator("#raw-photo").bounding_box()
    for i in range(6):
        page.locator("#raw-surface").dispatch_event("pointermove", {
            "clientX": box["x"] + box["width"] * (.3 + .0131 * i), "clientY": box["y"] + box["height"] * (.4 + .0077 * i)})
        name = re.search(r" · ([RGB]) · ", page.locator("#raw-point").inner_text())[1]
        middle = page.locator("#raw-loupe").evaluate("""c => [...c.getContext("2d")
            .getImageData(c.width / 2, c.height / 2, 1, 1).data].slice(0, 3)""")
        if "RGB"[int(np.argmax(middle))] != name:
            raise ValueError(f"magnifier shows {middle} for a {name} photosite")
        seen.add(name)
    if len(seen) < 2:
        raise ValueError("the magnifier did not follow the pointer")
    page.locator("#raw-stage-3").click()
    expect(page.locator("#raw-png")).to_be_enabled(timeout=60000)


def open_photo(page, source, *, drop=False):
    if drop:
        area = "#raw-viewport" if page.locator("#inspector").is_visible() else "#stage"
        page.locator(area).drop({"files": source})
    else:
        page.locator("#file").set_input_files(source)
    inspect_photo(page)


def home(page):
    if page.locator("#inspector").is_visible():
        page.locator("#raw-close").click()
    page.locator("#home").click()
    expect(page.locator("#welcome")).to_be_visible()
    expect(page.locator("#export")).to_be_disabled()


def check_color_panel(page, *, monochrome):
    page.locator("#raw-close").click()
    page.locator("#tabs button").first.click()
    adjust = page.locator("#adjust")
    expect(adjust.get_by_role("slider", name="曝光", exact=True)).to_be_visible()
    colors = [adjust.locator("#section-" + key) for key in ("white", "mixer", "grade")]
    colors += [adjust.get_by_text(name, exact=True) for name in ("胶片", "金色时刻", "冷夜")]
    for element in colors:
        if monochrome:
            expect(element).to_be_hidden()
        else:
            expect(element).to_be_visible()


def failed_load(page, error):
    expect(page.locator("#load-error")).to_be_visible(timeout=30000)
    expect(page.locator("#load-error")).to_contain_text(error)
    expect(page.locator("#inspector")).to_be_hidden()
    expect(page.locator("#base")).to_be_hidden()
    expect(page.locator("#export")).to_be_disabled()
    expect(page.locator("#inspect")).to_be_hidden()


def touch_zoom(page):
    """Pinch off center, then pan and fit again."""
    photo = page.locator("#raw-photo")
    start = photo.bounding_box()
    cx, cy = start["x"] + start["width"] * .43, start["y"] + start["height"] * .5
    session = page.context.new_cdp_session(page)

    def send(kind, *xs):
        session.send("Input.dispatchTouchEvent", {"type": kind, "touchPoints": [
            {"x": x, "y": cy, "id": i + 1} for i, x in enumerate(xs)]})

    send("touchStart", cx - 45, cx + 45)
    send("touchMove", cx - 90, cx + 90)
    send("touchEnd")
    enlarged = photo.bounding_box()
    if (abs(enlarged["width"] - 2 * start["width"]) > 2 or
            abs(enlarged["x"] + enlarged["width"] * .43 - cx) > 2):
        raise ValueError(f"pinch lost its focus or scale: {start} -> {enlarged}")
    send("touchStart", cx)
    send("touchMove", cx + 40)
    send("touchEnd")
    if abs(photo.bounding_box()["x"] - enlarged["x"] - 40) > 2:
        raise ValueError("single-finger pan did not resume after pinch")
    send("touchStart", cx - 90, cx + 90)
    send("touchMove", cx - 30, cx + 30)
    send("touchEnd")
    session.detach()
    if abs(photo.bounding_box()["width"] - start["width"]) > 2:
        raise ValueError("pinch did not return to fit")
    expect(page.locator("#raw-undo")).to_be_disabled()


def check_warnings(page, folder):
    """Test the composed screen, including CSS effects invisible to getImageData."""
    path = folder / "endpoints.dng"
    # Orientation 6 turns the four horizontal bands into columns. The codes
    # become 0, 1, 254 and 255 in the 8-bit sensor view.
    bands = np.repeat(np.array([65535, 64955, 20, 0], dtype="<u2"), 32 * 128)
    path.write_bytes(fixture(width=128, height=128, samples=bands.tobytes()))
    open_photo(page, path)
    expect(page.locator("#raw-png")).to_be_enabled()
    page.keyboard.press("1")
    page.locator("#raw-tone").select_option("1")
    expect(page.locator("#raw-png")).to_be_enabled()
    expect(page.locator("#raw-lights")).to_have_text("纯白 25.0%")
    expect(page.locator("#raw-shadows")).to_have_text("纯黑 25.0%")

    def check(left, right):
        photo = page.locator("#raw-photo")
        image = imagecodecs.png_decode(photo.screenshot())
        actual = image[64, 16::32, :3].astype(int)
        expected = [left, [1] * 3, [254] * 3, right]
        if np.max(np.abs(actual - expected)) > 1 or not np.array_equal(actual[1:3], expected[1:3]):
            raise ValueError(f"unexpected display warnings {actual.tolist()}")

    black, white = [0] * 3, [255] * 3
    blue, red = [26, 166, 255], [255, 33, 69]
    check(black, white)
    page.locator("#raw-shadows").click()
    check(blue, white)
    page.locator("#raw-lights").click()
    check(blue, red)
    page.keyboard.press("j")
    check(black, white)
    page.keyboard.press("j")
    check(blue, red)
    return path


def open_planes(page, folder):
    import tifffile

    from verify_auxiliary import auxiliary_pages, write_auxiliary

    path = folder / "planes.dng"
    images = write_auxiliary(path, big=True)
    # The broken semantic plane is not needed by the main profile.
    with tifffile.TiffFile(path, mode="r+") as tif:
        auxiliary_pages(tif, images)["person_b"].tags[262].overwrite(4)
    open_photo(page, path)
    return path


def check_layers(page, cli, folder, source):
    """Start on #4264's main image, then exercise real and generated layers."""

    def control(name):
        return page.locator("#raw-" + name)

    def ready():
        expect(control("png")).to_be_enabled(timeout=60000)
        expect(control("status")).to_be_hidden()

    def export(kind, image, index, *args):
        dest = folder / ("layer." + kind)
        if index is None:
            op = [cli, "develop", image, dest]
        else:
            op = [cli, "extract", image, str(index), dest]
        subprocess.run([*op, *args], check=True)
        with page.expect_download(timeout=60000) as save:
            control("samples" if kind == "raw" else kind).click()
        download = save.value
        suffix = "-mask-1" if index is None else f"-layer-{index}"
        stem = Path(page.locator("#details h2").text_content()).stem
        if download.suggested_filename != stem + suffix + "." + kind:
            raise ValueError(f"unexpected layer filename {download.suggested_filename}")
        if download.path().read_bytes() != dest.read_bytes():
            raise ValueError(f"browser {kind} differs from native {op} {args}")
        dest.unlink()

    version(page, "1.4.0.0", 2)
    expect(page.locator("#details")).to_contain_text("ProfileGainTableMap")
    expect(page.locator("#details")).to_contain_text("semantic mask")
    expect(detail(page, "实际最低版本")).to_have_text("1.0.0.0")
    expect(control("mask")).to_be_visible()
    control("mask").select_option("1")
    ready()
    expect(control("process")).to_be_visible()
    expect(control("tools")).to_contain_text("透明度")
    export("png", source, None, "--mask", "1", "--bits", "16")
    control("layer").select_option("1")
    ready()
    expect(control("size")).to_have_text("1512 × 2016")
    expect(page.locator("#details .warning").first).to_be_visible()
    version(page, "1.4.0.0", 2)
    expect(control("process")).to_be_hidden()
    expect(control("undo")).to_be_disabled()
    control("align").check()
    ready()
    expect(control("size")).to_have_text("3024 × 4032")
    control("photo").hover()
    expect(control("point")).to_contain_text("对齐值")
    export("png", source, 1, "--align")
    expect(control("tools")).to_contain_text("semanticskymatte")
    export("raw", source, 1)
    control("layer").select_option("-1")
    ready()
    expect(control("mask")).to_have_value("1")
    expect(control("bits")).to_have_value("16")
    control("undo").click()
    ready()
    expect(control("mask")).to_have_value("-1")
    expect(control("stage-3")).to_have_attribute("aria-pressed", "true")

    path = open_planes(page, folder)
    expect(control("mask")).to_have_value("-1")
    expect(control("bits")).to_have_value("8")
    page.set_viewport_size({"width": 320, "height": 568})
    version(page, "1.7.1.0", 1)
    expect(page.locator("#details")).to_contain_text("附图的颜色类型与用途不符")
    expect(page.locator("#details")).to_contain_text("52527 in image 8")
    if page.locator("#details").evaluate("e => e.scrollWidth > e.clientWidth"):
        raise ValueError("auxiliary diagnostics overflow at 320px")
    for i in [0, 1, 2, 6]:
        control("layer").select_option(str(i))
        ready()
        if i == 2:
            control("mask").select_option("3")
            ready()
            control("background").select_option("2")
            ready()
            expect(control("tools")).to_contain_text("合成")
        else:
            export("png", path, i)
        control("layer").scroll_into_view_if_needed()
        if page.locator("#inspector").evaluate("node => node.scrollWidth > node.clientWidth"):
            raise ValueError("layer selection overflows the mobile panel")
    control("photo").hover()
    expect(control("point")).to_contain_text(" m")
    control("layer").select_option("8")
    expect(control("status")).to_contain_text("无法读取")
    expect(control("png")).to_be_disabled()
    expect(control("samples")).to_be_hidden()
    expect(control("photo")).to_be_hidden()
    control("layer").select_option("-1")
    ready()
    expect(control("mask")).to_have_value("-1")
    expect(control("process")).to_be_visible()
    page.set_viewport_size({"width": 1366, "height": 836})
    print("Sky PNG16, aligned sky, layer samples, preview, enhanced, depth, per-layer history and recovery matched")


def check_file_tools(page, source, folder, site):
    """Use real Exif/XMP, then a damaged copy and an independent four-fork packet."""
    import tifffile
    from verify_digests import PARTS, damage, write_packet_file

    panel = page.locator("#details")
    verify_button = panel.get_by_role("button", name="校验原片")
    result = verify_button.locator("xpath=following-sibling::p[1]")

    def open_info(path):
        page.locator("#file").set_input_files(path)
        details(page)

    def verify(expected):
        verify_button.click()
        expect(result).to_have_text(expected, timeout=45000)
        expect(page.locator("#export")).to_be_enabled()

    def download(name):
        if name == "PNG":
            inspect_photo(page)
            button = page.locator("#raw-png")
        else:
            button = panel.get_by_role("button", name="下载 " + name)
        with page.expect_download(timeout=45000) as event:
            button.click()
        if name == "PNG":
            page.locator("#raw-close").click()
        return event.value.suggested_filename, event.value.path().read_bytes()


    page.goto((site / "moondng.html").as_uri())
    bad = folder / "bad-digest.dng"
    damage(source, bad, 50972)
    # Scanners #3215 and #4272 use UNDEFINED. Accepting the type must not skip verification.
    with tifffile.TiffFile(bad, mode="r+") as tif:
        tag = tif.pages[0].tags[50972]
        tag.overwrite(tag.value, dtype=7)
    open_info(bad)
    expect(page.locator("#details")).to_contain_text("摘要类型不标准，已按 16 字节读取")
    expect(page.locator("#details")).to_contain_text("RawImageDigest · expected BYTE")
    verify("摘要不符 · 50972")
    open_info(source)
    expect(verify_button).to_contain_text("1 项摘要")
    expect(result).to_be_empty()
    expect(detail(page, "拍摄参数")).to_contain_text("ISO 100")
    expect(detail(page, "拍摄参数")).to_contain_text("1/53 s")
    version(page, "1.3.0.0")
    expect(detail(page, "兼容版本")).to_have_text("1.1.0.0")
    expect(detail(page, "实际最低版本")).to_have_text("1.0.0.0")
    expect(panel.locator(".warning")).to_have_count(0)
    before = download("PNG")
    verify("1 项摘要一致")
    with tifffile.TiffFile(source) as tif:
        xmp = tif.pages[0].tags[700].value
    stem = Path(panel.locator("h2").text_content()).stem
    if download("XMP") != (stem + ".xmp", xmp) or download("PNG") != before:
        raise ValueError("XMP extraction or unchanged render after verification failed")

    viewport = page.viewport_size
    page.set_viewport_size({"width": 320, "height": 640})
    archive = folder / "packed.tiff"
    write_packet_file(archive, big=True, order=">")
    broken = folder / "broken.dng"
    damage(archive, broken, 50828)
    open_info(broken)
    verify("摘要不符 · 50973")
    original = panel.get_by_role("button", name="下载 内嵌原件")
    original.click()
    warning = original.locator("xpath=following-sibling::p[1]")
    expect(warning).to_contain_text("OriginalRawFileDigest mismatch")
    expect(warning).to_be_visible()
    open_info(archive)
    expect(detail(page, "拍摄参数")).to_contain_text("102400")
    expect(detail(page, "拍摄序列")).to_contain_text("Burst")
    if page.locator("#details").evaluate("e => e.scrollWidth > e.clientWidth"):
        raise ValueError("metadata overflows the narrow panel")
    inspect_photo(page)
    page.locator("#raw-layer").select_option("0")
    expect(page.locator("#raw-png")).to_be_enabled(timeout=45000)
    page.locator("#raw-close").click()
    verify("3 项摘要一致")
    if download("内嵌原件") != ("packed-original.raw", PARTS["raw"]):
        raise ValueError("attachment name or embedded original differs on a preview")
    home(page)
    plain = folder / "plain.dng"
    plain.write_bytes(fixture())
    open_info(plain)
    expect(verify_button).to_be_hidden()
    expect(panel.get_by_role("button", name="下载 ")).to_have_count(0)
    expect(detail(page, "拍摄参数")).to_be_hidden()
    expect(panel).to_contain_text("未写入")
    version(page, "1.4.0.0", 1)
    expect(detail(page, "实际最低版本")).to_have_text("1.0.0.0")
    expect(page.locator("#details")).to_contain_text("UniqueCameraModel")
    expect(detail(page, "兼容版本")).to_have_text("1.4.0.0（默认）")
    declared = folder / "early-reader.dng"
    declared.write_bytes(fixture(camera=True, bits=32, compression=8, samples=zlib.compress(bytes(48)),
                                 backward=(1, 1, 0, 0)))
    padded = folder / "padded.dng"
    shutil.copyfile(declared, padded)
    with tifffile.TiffFile(padded, mode="r+") as tif:
        for number in (50706, 50707):
            tag = tif.pages[0].tags[number]
            tag.overwrite(bytes(tag.value) + b"\x00")
    open_info(padded)
    version(page, "1.4.0.0", 3)
    for notice in ("DNGVersion · extra version", "DNGBackwardVersion · extra version",
                   "版本号含多余字节", "声明的最低版本偏低"):
        expect(page.locator("#details")).to_contain_text(notice)
    open_info(declared)
    version(page, "1.4.0.0", 1)
    expect(detail(page, "实际最低版本")).to_have_text("1.4.0.0")
    expect(detail(page, "Deflate")).to_be_visible()
    expect(page.locator("#details")).to_contain_text("DNGBackwardVersion")
    expect(page.locator("#details")).not_to_contain_text("UniqueCameraModel")
    if page.locator("#details").evaluate("e => e.scrollWidth > e.clientWidth"):
        raise ValueError("compatibility diagnostics overflow at 320px")
    open_info(source)
    version(page, "1.3.0.0")
    expect(panel.locator(".warning")).to_have_count(0)
    expect(detail(page, "Deflate")).to_be_hidden()
    home(page)
    page.set_viewport_size(viewport)
    print("Compatibility, Exif, XMP, damaged digest, archive recovery, layer selection and metadata reset passed")


def inspector(page, cli, folder, *, full=True):
    def control(name):
        return page.locator("#raw-" + name)

    def ready():
        expect(control("png")).to_be_enabled(timeout=45000)
        expect(control("photo")).to_be_visible()
        expect(control("status")).to_be_hidden()

    def export(kind, source, *options):
        expected = folder / ("native." + kind)
        command = "raw" if kind == "raw" else "develop"
        subprocess.run([cli, command, source, expected, *options], check=True)
        with page.expect_download(timeout=45000) as save:
            control("samples" if kind == "raw" else kind).click()
        actual = save.value.path()
        if actual.read_bytes() != expected.read_bytes():
            raise ValueError(f"browser {kind} does not match native {options}")
        if kind == "png":
            width, height, preview = display_samples(control("photo"))
            viewer = page.context.new_page()
            download = folder / "download.png"
            save.value.save_as(download)
            if full:
                viewer.goto(download.as_uri())
            else:
                # WebKit treats a second file:// image as cross-origin when
                # reading a canvas. Reopen the same download via a local picker.
                viewer.set_content('<input type="file"><img>')
                viewer.locator("input").set_input_files(download)
                viewer.evaluate("""() => {
                    const file = document.querySelector("input").files[0];
                    document.querySelector("img").src = URL.createObjectURL(file);
                }""")
            png_width, png_height, saved = display_samples(viewer.locator("img"))
            viewer.close()
            if (width, height) != (png_width, png_height) or not preview:
                raise ValueError("PNG and preview sizes differ")
            error = compare_display(download, preview, saved, "linear" in options)
            download.unlink()
            print(f"{source.name} {options}: {len(saved) // 3} preview pixels, max RGB error {error}")
        expected.unlink()

    def fit():
        if page.locator("body").evaluate("body => body.scrollWidth > innerWidth"):
            raise ValueError("page overflows the viewport")

    def pick(expected):
        box = control("photo").bounding_box()
        control("surface").dispatch_event("pointermove", {"clientX": box["x"] + .02,
                                                        "clientY": box["y"] + .02})
        expect(control("point")).to_contain_text(expected)

    return control, ready, export, fit, pick


def check_sof1(page, source, control, export):
    open_photo(page, source, drop=True)
    expect(detail(page, "压缩")).to_have_text("有损 JPEG SOF1 · 12 位 CFA")
    expect(control("tools")).to_contain_text("0–4095")
    expect(control("samples")).to_contain_text("导出解码 RAW")
    control("photo").hover()
    expect(control("point")).to_contain_text("解码值")
    export("raw", source)
    export("png", source)


def check_other_engines(page, cli, files, folder, site):
    control, ready, export, _, _ = inspector(page, cli, folder, full=False)
    check_file_tools(page, files["2649"], folder, site)
    # No Chromium-only touch emulation. WebKit cannot read a File
    # transferred directly from file:// to a Blob worker.
    page.goto((site / "moondng.html").as_uri())
    for key, size in (("2649", "1904 × 1064"), ("4264", "3024 × 4032")):
        open_photo(page, files[key])
        expect(control("size")).to_have_text(size)
        control("compare").click()
        control("stage-2").click()
        ready()
        expect(control("reference")).to_be_visible()
        expect(control("step")).to_contain_text("偏色")
        export("png", files[key], "--stage", "balanced")
    # Reopen after comparison so the mask export starts at the final stage.
    page.reload()
    open_photo(page, files["4264"])
    control("bits").select_option("16")
    ready()
    check_layers(page, cli, folder, files["4264"])
    check_sof1(page, files["7317"], control, export)


def check_edits(page, cli, files, folder, site):
    control, ready, export, fit, _ = inspector(page, cli, folder)
    check_file_tools(page, files["2649"], folder, site)
    page.goto((site / "moondng-example.html").as_uri())
    page.locator("#shortcuts").click()
    page.locator("#licenses-title").click()
    expect(page.locator("#guide pre")).to_be_visible()
    credits = page.locator("#guide pre").text_content()
    for source in (ROOT / "NOTICE", ROOT / "LICENSE", ROOT / "internal/jxl/LICENSE-MIT"):
        if source.is_file() and source.read_text(encoding="utf-8").strip() not in credits:
            raise ValueError(f"offline credits omit {source.name}")
    page.locator("#guide-close").click()
    expect(page.locator("#guide")).to_be_hidden()
    page.locator("#samples .sample").click()
    inspect_photo(page)
    expect(control("size")).to_have_text("1920 × 1080")
    export("png", files["7280"])
    check_split_history(page)
    home(page)
    open_photo(page, files["5098"])
    expect(detail(page, "解码耗时")).to_contain_text(" ms")
    page.keyboard.press("?")
    expect(page.locator("#process-guide")).to_contain_text("分屏对比")
    page.keyboard.press("Escape")
    expect(page.locator("#guide")).to_be_hidden()
    expect(control("size")).to_have_text("2816 × 2112")
    control("photo").hover()
    expect(control("point")).to_contain_text(" · 原值 ")
    check_magnifier(page)
    control("full").click()
    expect(control("scale")).to_have_text("100%")
    start = control("surface").bounding_box()
    page.mouse.move(410, 350)
    page.mouse.down()
    page.mouse.move(470, 390, steps=3)
    page.mouse.up()
    moved = control("surface").bounding_box()
    if abs(moved["x"] - start["x"] - 60) > 1 or abs(moved["y"] - start["y"] - 40) > 1:
        raise ValueError("full-size photo did not pan with the pointer")
    control("in").click()
    expect(control("scale")).to_have_text("150%")
    control("out").click()
    expect(control("scale")).to_have_text("100%")
    page.keyboard.press("z")
    expect(control("scale")).not_to_have_text("100%")
    expect(control("fit")).to_have_class("on")
    export("raw", files["5098"])
    export("png", files["5098"])

    # Exposure is edited on the main photo. Dragging back to the starting
    # value must not create history. A double click must be one undo step.
    control("close").click()
    page.locator("#tabs button").first.click()
    exposure = page.locator("#adjust").get_by_role("slider", name="曝光", exact=True)
    exposure.scroll_into_view_if_needed()
    box = exposure.bounding_box()
    x, y = box["x"] + box["width"] / 2, box["y"] + box["height"] / 2
    page.mouse.move(x, y)
    page.mouse.down()
    page.mouse.move(x + 60, y, steps=5)
    page.mouse.move(x, y, steps=5)
    page.mouse.up()
    expect(exposure).to_have_attribute("aria-valuenow", "0")
    expect(page.locator("#undo")).to_be_disabled()
    page.mouse.down()
    page.mouse.move(x + 50, y, steps=10)
    page.mouse.up()
    expect(exposure).not_to_have_attribute("aria-valuenow", "0")
    dragged = exposure.get_attribute("aria-valuenow")
    page.mouse.dblclick(box["x"] + box["width"] * .82, y)
    expect(exposure).to_have_attribute("aria-valuenow", "0")
    page.keyboard.press("Control+z")
    expect(exposure).to_have_attribute("aria-valuenow", dragged)
    page.locator("#undo").click()
    expect(exposure).to_have_attribute("aria-valuenow", "0")
    expect(page.locator("#undo")).to_be_disabled()
    expect(page.locator("#redo")).to_be_enabled()
    inspect_photo(page)

    control("tone").select_option("2")
    ready()
    expect(control("redo")).to_be_disabled()
    export("png", files["5098"], "--tone", "linear")
    # A pinned A should remain unchanged as edits are applied to B.
    control("compare").click()
    reference = display_samples(control("reference"))
    expect(control("aLabel")).to_contain_text("双线性")
    control("algorithm").select_option("1")
    control("bits").select_option("16")
    ready()
    expect(control("bLabel")).to_contain_text("Malvar")
    if reference != display_samples(control("reference")) or reference == display_samples(control("photo")):
        raise ValueError("A did not stay pinned while B changed")
    box = control("divider").bounding_box()
    x, y = box["x"] + box["width"] / 2, box["y"] + box["height"] / 2
    page.mouse.move(x, y)
    page.mouse.down()
    page.mouse.move(x + .2 * box["width"], y, steps=4)
    page.mouse.up()
    expect(control("handle")).to_have_attribute("aria-valuenow", "70")
    control("handle").press("ArrowLeft")
    expect(control("handle")).to_have_attribute("aria-valuenow", "67")
    export("png", files["5098"], "--tone", "linear", "--algorithm", "malvar", "--bits", "16")

    control("orientation").select_option("6")
    expect(control("reference")).to_be_hidden()
    # Burst changes while a full render is still in flight.
    for stage in ("0", "1", "2"):
        control("stage-" + stage).click()
    control("tone").select_option("1")
    ready()
    expect(control("size")).to_have_text("2112 × 2816")
    export("png", files["5098"], "--stage", "balanced", "--tone", "clip", "--algorithm", "malvar",
           "--orientation", "6", "--bits", "16")
    # The step is where the person looks, not a setting to reset or undo.
    control("reset").click()
    ready()
    expect(control("stage-2")).to_have_attribute("aria-pressed", "true")
    expect(control("size")).to_have_text("2816 × 2112")

    page.keyboard.press("Control+z")
    ready()
    expect(control("stage-2")).to_have_attribute("aria-pressed", "true")
    expect(control("bits")).to_have_value("16")
    expect(control("size")).to_have_text("2112 × 2816")
    page.keyboard.press("Control+Shift+z")
    ready()
    expect(control("stage-2")).to_have_attribute("aria-pressed", "true")
    expect(control("size")).to_have_text("2816 × 2112")

    page.set_viewport_size({"width": 390, "height": 844})
    open_photo(page, files["2649"], drop=True)
    expect(control("undo")).to_be_disabled()
    expect(control("redo")).to_be_disabled()
    expect(control("size")).to_have_text("1904 × 1064")
    touch_zoom(page)
    expect(detail(page, "压缩")).to_contain_text("SOF3")
    expect(detail(page, "存储")).to_contain_text("32 块")
    export("raw", files["2649"])
    control("algorithm").select_option("2")
    ready()
    export("png", files["2649"], "--algorithm", "ahd")
    fit()
    check_sof1(page, files["7317"], control, export)
    invalid = folder / "invalid.dng"
    invalid.write_bytes(b"invalid header")
    truncated = folder / "short.dng"
    truncated.write_bytes(files["2649"].read_bytes()[:7])
    for target, path, error in [("#raw-viewport", invalid, "无法识别"), ("#welcome", truncated, "不完整")]:
        page.locator(target).drop({"files": path})
        failed_load(page, error)
        home(page)
    open_photo(page, files["3864"], drop=True)
    control("orientation").select_option("8")
    ready()
    expect(control("size")).to_have_text("2432 × 3248")
    export("png", files["3864"], "--orientation", "8")
    # LG recorded this scene upside down with an unknown orientation.
    # Preserve the stored order and leave a manual override available.
    open_photo(page, files["1110"], drop=True)
    expect(control("orientation")).to_have_value("0")
    export("png", files["1110"])
    control("tone").select_option("1")
    ready()
    export("png", files["1110"], "--tone", "clip")
    control("reset").click()
    ready()
    expect(page.locator("#details")).to_contain_text("unknown value 9")
    expect(page.locator("#details")).to_contain_text("设置画面方向")
    control("orientation").select_option("3")
    ready()
    export("png", files["1110"], "--orientation", "3")
    page.reload()
    expect(page.locator("#export")).to_be_disabled()
    expect(page.locator("#inspector")).to_be_hidden()


def discard_next_picture(page):
    # On an iPhone SE simulator Safari lost the GPU process in the foreground,
    # both at first paint and after Camera. No visibility or contextlost event.
    page.evaluate("""() => {
        const g = document.querySelector("#base").getContext("2d");
        const put = g.putImageData;
        window.pictureRestored = () => false;
        g.putImageData = function(...args) {
            g.putImageData = put;
            put.apply(g, args);
            // All bands and the histogram are painted in the same task.
            queueMicrotask(() => {
                const layers = ["#base", ".presets canvas", "#histogram"]
                    .map(q => document.querySelector(q));
                for (const c of layers) c.width = c.width;
                window.pictureRestored = () => layers.every(c => {
                    const ctx = c.getContext("2d");
                    if (c.id === "histogram")
                        return ctx.getImageData(0, 0, c.width, c.height).data.some(x => x);
                    return ctx.getImageData(c.width >> 1, c.height >> 1, 1, 1).data[3] === 255;
                });
            });
        };
    }""")


def check_camera_grid(browser, cli, source, html, *, paired=False, cached=False):
    # Each click needs a fresh file. Reopening also clears the cached preset.
    expected = subprocess.check_output([cli, "camera-look", source]).rstrip(b"\n")
    if not expected.startswith(b"{"):
        raise ValueError("expected a camera look for this RAW")
    saw_pair = False
    for case in ("desktop", "touch", "zoom", "crop", "exposure"):
        touch = case == "touch"
        viewport = {"width": 390, "height": 844} if touch else {"width": 1280, "height": 800}
        page = browser.new_page(viewport=viewport,
                                has_touch=touch, is_mobile=touch, device_scale_factor=2 if touch else 1,
                                locale="en-US", offline=True)
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.on("request", lambda r: errors.append(r.url) if r.url.startswith(("http:", "https:")) else None)
        try:
            # Compare the unparsed Worker answer. Applying it also preserves
            # the user's local adjustments and crop in the active recipe.
            page.add_init_script("""window.Worker = class extends Worker {
                constructor(...args) {
                    super(...args);
                    this.addEventListener("message", ({data}) => {
                        if (data.kind === "cameraLook") window.look = data.edits;
                    });
                }
                postMessage(message, ...rest) {
                    if (message.kind === "tile" && message.cameraStep)
                        window.paired = message.cameraStep;
                    if (message.kind === "cameraLook" && window.withoutFile)
                        delete message.file;
                    super.postMessage(message, ...rest);
                }
            }""")
            page.goto(html.as_uri())
            page.locator("html.started").wait_for()
            if touch:
                # Safari can lose the Camera bitmap before its first backup.
                page.locator(".presets canvas").evaluate("""c => {
                    const g = c.getContext("2d"), draw = g.drawImage;
                    g.drawImage = function(...args) {
                        g.drawImage = draw;
                        draw.apply(g, args);
                        c.width = c.width;
                        window.droppedCamera = true;
                    };
                }""")
                discard_next_picture(page)
            page.locator("#file").set_input_files(source)
            page.locator("html.open:not(.waiting) #base:visible").wait_for()
            expect(page.locator("#export")).to_be_enabled()
            saw_pair |= bool(page.evaluate("window.paired"))
            if (paired or cached) and case == "crop":
                # A cached reference must still work if the input becomes
                # unavailable after the overview has been displayed.
                page.evaluate("window.withoutFile = true")
            if case == "zoom":
                zoom = page.locator("#zoom")
                before = zoom.inner_text()
                page.locator("#stage").hover()
                page.mouse.wheel(0, -240)
                expect(zoom).not_to_have_text(before)
            elif case == "crop":
                page.get_by_role("button", name="Crop", exact=True).click()
                panel = page.locator("#crop")
                panel.get_by_role("button", name="1:1", exact=True).click()
                panel.get_by_role("button", name="Done", exact=True).click()
                expect(page.locator("#undo")).to_be_enabled()
            elif case == "exposure":
                slider = page.locator("#adjust").get_by_role("slider", name="Exposure", exact=True)
                before = slider.get_attribute("aria-valuenow")
                slider.press("ArrowRight")
                expect(slider).not_to_have_attribute("aria-valuenow", before)
            camera = page.locator(".presets button:has(canvas)")
            if touch:
                page.wait_for_function("() => window.droppedCamera && pictureRestored()", polling=100, timeout=10000)
                discard_next_picture(page)
                camera.tap()
            elif case == "desktop":
                # Confirm before the Camera reply, then repeat without edits.
                with page.expect_download(timeout=60000) as first:
                    camera.evaluate("""button => {
                        button.click();
                        document.querySelector("#export").click();
                        document.querySelector("#saver .primary").click();
                    }""")
                expect(page.locator("#saver")).to_be_hidden()
                with page.expect_download(timeout=60000) as second:
                    page.locator("#export").click()
                    page.locator("#saver .primary").click()
                if first.value.path().read_bytes() != second.value.path().read_bytes():
                    raise ValueError("the first JPEG missed the pending Camera adjustment")
            else:
                camera.click()
            expect(camera).to_have_attribute("aria-pressed", "true", timeout=15000)
            if touch:
                page.wait_for_function("() => pictureRestored()", polling=100, timeout=10000)
            if errors:
                raise ValueError(f"{case}: {errors}")
            if page.evaluate("window.look").encode() != expected:
                raise ValueError(f"{case}: camera preset differs from native CLI")
        finally:
            page.close()
    if paired and not saw_pair:
        raise ValueError("no camera grid was collected with the display overview")


def check_camera_look(page, cli, files, folder):
    camera = page.locator(".presets button:has(canvas)")
    looks = page.locator(".presets button:visible")
    base = page.locator("#base")
    note = page.locator("#notice")

    def select(path):
        page.locator("#file").set_input_files(path)
        page.locator("html.open:not(.waiting) #base:visible").wait_for()
        expect(page.locator("#export")).to_be_enabled()

    # Pixel 7 Pro has a matching camera JPEG. Its look must be undoable.
    select(files["6168"])
    expect(looks).to_have_count(10)
    expect(camera).to_have_attribute("aria-pressed", "false")
    page.wait_for_function("() => document.querySelector('.presets canvas').width > 1")
    base.evaluate("c => { window.beforeLook = c.toDataURL() }")
    camera.tap()
    expect(camera).to_have_attribute("aria-pressed", "true", timeout=15000)
    page.wait_for_function("() => document.querySelector('#base').toDataURL() !== beforeLook")
    page.locator("#undo").tap()
    expect(camera).to_have_attribute("aria-pressed", "false")
    page.wait_for_function("() => document.querySelector('#base').toDataURL() === beforeLook")

    # Our own default rendering as the preview leaves nothing to match.
    # A black and white one does not tell anything about the colors.
    recipe = json.loads(RECIPE.read_text())
    recipe["edits"]["exposure"] = 0
    for gray, text in [(False, "默认效果已经接近相机直出。"), (True, "没能调得更接近相机直出，照片没有改动。")]:
        recipe["edits"]["monochrome"] = gray
        settings = folder / "look.json"
        settings.write_text(json.dumps(recipe))
        copy = folder / f"look-{gray}.dng"
        subprocess.run([cli, "convert", files["6168"], copy, "--recipe", settings], check=True)
        select(copy)
        camera.tap()
        expect(note).to_have_text(text, timeout=15000)
        expect(camera).to_have_attribute("aria-pressed", "false" if gray else "true")
        expect(camera).to_have_css("opacity", "0.4" if gray else "1")
        if not gray:
            expect(looks.filter(has_text="原图")).to_have_attribute("aria-pressed", "true")
        expect(page.locator("#undo")).to_be_disabled()

    # No embedded picture. The remaining presets close the gap.
    select(files["7280"])
    expect(camera).to_be_hidden()
    expect(looks).to_have_count(9)
    select(files["6168"])
    expect(looks).to_have_count(10)
    expect(camera).to_have_attribute("aria-pressed", "false")
    expect(page.locator("#undo")).to_be_disabled()


def check_profiles(page, cli, files, folder, site):
    from verify_jxl_previews import camera_fixture

    check_camera_grid(page.context.browser, cli, files["6168"], site / "moondng.html", paired=True)
    # Only the 1008-pixel JPEG XL copy can be displayed or used for fitting.
    write, frame = camera_fixture([cli], folder)
    source = write(((1440, 2160, 3), b"bad", bytes(16)), frame(7))
    check_camera_grid(page.context.browser, cli, source, site / "moondng.html", cached=True)
    control, ready, export, fit, pick = inspector(page, cli, folder)
    page.goto((site / "moondng.html").as_uri())
    check_camera_look(page, cli, files, folder)
    page.set_viewport_size({"width": 390, "height": 844})
    page.goto((site / "moondng.html").as_uri())
    expect(page.locator("#samples .sample")).to_have_count(0)
    with page.expect_file_chooser() as chooser:
        page.locator("#choose").click()
    chooser.value.set_files(files["7280"])
    inspect_photo(page)
    expect(control("hueSat")).to_be_visible()
    expect(control("lens")).to_be_hidden()
    expect(control("look")).to_be_checked()
    expect(control("tone").locator("option:checked")).to_have_text("相机曲线")
    export("png", files["7280"])
    control("look").uncheck()
    ready()
    export("png", files["7280"], "--look", "off")
    control("undo").click()
    ready()
    expect(control("look")).to_be_checked()
    control("tone").select_option("2")
    ready()
    expect(control("look")).not_to_be_checked()
    export("png", files["7280"], "--tone", "linear")
    control("tone").select_option("0")
    ready()
    expect(control("look")).to_be_checked()
    control("look").uncheck()
    ready()
    control("reset").click()
    ready()
    expect(control("look")).to_be_checked()
    control("hueSat").uncheck()
    control("single").select_option("1")
    ready()
    export("png", files["7280"], "--hue-sat", "off", "--profile", "single")
    # The Lumia's three embedded calibrations share matrices but have
    # different hue/saturation tables. A render must not reuse a stale table.
    open_photo(page, files["2916"], drop=True)
    expect(control("cameraProfile")).to_have_value("0")
    expect(control("cameraProfile").locator("option")).to_have_text(["Generic", "Flash", "Indoor fluorescent"])
    expect(control("look")).to_be_hidden()
    control("tone").select_option("2")
    ready()
    expect(control("look")).not_to_be_checked()
    control("reset").click()
    ready()
    expect(detail(page, "色度参考")).to_have_text("场景")
    expect(control("cameraProfile").locator("option:checked")).to_contain_text("Generic")
    control("compare").click()
    control("cameraProfile").select_option("2")
    ready()
    expect(control("bLabel")).to_contain_text("Indoor fluorescent")
    expect(control("cameraProfile").locator("option:checked")).to_contain_text("Indoor fluorescent")
    expect(control("bLabel")).to_contain_text("高光先裁切")
    expect(control("bLabel")).to_have_attribute("data-short", "B Indoor fluorescent")
    if control("bLabel").evaluate("el => el.scrollWidth > el.clientWidth"):
        raise ValueError("the selected profile is cut off on a 390px screen")
    export("png", files["2916"], "--camera-profile", "Indoor fluorescent")
    control("undo").click()
    ready()
    expect(control("cameraProfile")).to_have_value("0")
    control("redo").click()
    ready()
    expect(control("cameraProfile")).to_have_value("2")
    control("reset").click()
    ready()
    expect(control("cameraProfile")).to_have_value("0")

    from verify_profile_math import write_rgb
    hdr = folder / "hdr-look.dng"
    write_rgb(hdr, [(50940, "f", 6, (0., 0., .5, .75, 1., 1.), False)], hdr=True)
    open_photo(page, hdr, drop=True)
    expect(control("look")).not_to_be_checked()
    export("png", hdr)
    control("look").check()
    ready()
    export("png", hdr, "--look", "on")

    from verify_icc import cases, write as write_icc
    fixture_path = folder / "embedded.dng"
    _, _, shot, current = next(cases())
    samples = np.random.default_rng(50833).integers(0, 65536, (32, 48, 3), dtype=np.uint16)
    write_icc(fixture_path, samples, (shot, current))
    open_photo(page, fixture_path, drop=True)
    expect(detail(page, "ICC")).to_contain_text("拍摄时")
    expect(detail(page, "ICC")).to_contain_text("当前")
    expect(control("cameraProfile")).to_be_hidden()
    control("single").select_option("1")
    ready()
    for index, tag in (("1", "as-shot"), ("2", "current")):
        control("icc").select_option(index)
        ready()
        expect(control("single")).to_be_disabled()
        export("png", fixture_path, "--icc", tag)
    page.keyboard.press("3")
    ready()
    expect(control("icc")).to_be_disabled()
    expect(control("single")).to_have_value("1")
    expect(control("single")).to_be_enabled()
    page.keyboard.press("4")
    ready()
    expect(control("icc")).to_have_value("2")
    # LinearRaw has three stored values per pixel and no Bayer operations.
    open_photo(page, files["4264"], drop=True)
    expect(control("size")).to_have_text("3024 × 4032")
    expect(control("icc")).to_be_hidden()
    expect(control("look")).to_be_checked()
    expect(control("stage-0")).to_be_disabled()
    expect(control("algorithm")).to_be_hidden()
    expect(control("highlights")).to_be_hidden()
    expect(control("profileGain")).to_be_checked()
    expect(control("hueSat")).to_be_hidden()
    expect(control("undo")).to_be_disabled()
    pick("(0, 3023) · RGB 151 / 361 / 213")
    page.keyboard.press("1")
    ready()
    expect(control("profileGain")).to_be_disabled()
    expect(control("step")).to_contain_text("相机已补齐")
    page.keyboard.press("4")
    ready()
    expect(control("profileGain")).to_be_enabled()
    control("compare").click()
    before = display_samples(control("reference"))
    control("profileGain").uncheck()
    ready()
    expect(control("aLabel")).to_contain_text("补偿开")
    expect(control("bLabel")).to_contain_text("补偿关")
    expect(control("histogramSide")).to_be_visible()
    page.set_viewport_size({"width": 320, "height": 568})
    page.evaluate("() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))")
    for label in ("aLabel", "bLabel"):
        box = control(label).bounding_box()
        if box["height"] > 30 or box["width"] * 2 >= control("divider").bounding_box()["width"]:
            raise ValueError("comparison covers the narrow portrait")
    page.set_viewport_size({"width": 1366, "height": 836})
    if before == display_samples(control("photo")):
        raise ValueError("profile gain switch had no effect")
    export("png", files["4264"], "--profile-gain", "off")
    page.keyboard.press("Escape")
    expect(control("histogramSide")).to_be_hidden()
    control("undo").click()
    ready()
    expect(control("profileGain")).to_be_checked()
    if before != display_samples(control("photo")):
        raise ValueError("undo did not restore local brightness")
    control("bits").select_option("16")
    ready()
    export("png", files["4264"], "--bits", "16")
    expect(control("tools")).to_contain_text("6 行 × 8 列")
    expect(control("samples")).to_contain_text("RGB")
    export("raw", files["4264"])
    fit()
    check_layers(page, cli, folder, files["4264"])


def check_sensors(page, cli, files, folder, site):
    control, ready, export, fit, pick = inspector(page, cli, folder)
    page.goto((site / "moondng.html").as_uri())
    open_planes(page, folder)
    # Switching among sensor types must clear stale controls and readings.
    open_photo(page, files["974"])
    expect(control("stage-1")).to_be_disabled()
    expect(control("stage-2")).to_be_disabled()
    expect(control("algorithm")).to_be_hidden()
    expect(control("size")).to_have_text("5212 × 3468")
    pick("(2, 2) · 单色 · 原值 4298")
    page.keyboard.press("1")
    ready()
    page.keyboard.press("3")
    expect(control("stage-0")).to_have_attribute("aria-pressed", "true")
    page.keyboard.press("4")
    ready()
    export("png", files["974"])
    check_color_panel(page, monochrome=True)
    open_photo(page, files["2644"], drop=True)
    expect(control("algorithm")).to_be_hidden()
    expect(control("tools")).to_contain_text("绿色引导")
    expect(control("single")).to_be_enabled()
    expect(control("size")).to_have_text("4896 × 3264")
    pick("(20, 16) · G · 原值 1327")
    expect(control("tools")).to_contain_text("线性数据 · 暗角补偿 / 重建图像 · 直线畸变校正")
    export("png", files["2644"])
    control("lens").uncheck()
    ready()
    expect(control("tools")).to_contain_text("可选校正已关闭。")
    export("png", files["2644"], "--lens", "off")
    control("undo").click()
    ready()
    expect(control("lens")).to_be_checked()
    expect(control("tools")).to_contain_text("暗角补偿")
    check_color_panel(page, monochrome=False)
    open_photo(page, files["1955"])
    expect(control("lens")).to_be_hidden()
    expect(control("tools")).to_contain_text("原始码值 · 暗角补偿")
    expect(control("tools")).to_contain_text("必选指令始终执行")
    expect(control("size")).to_have_text("3936 × 2608")
    export("png", files["1955"])
    fit()

    from verify_opcodes import cfa_trim, write as write_opcodes
    trimmed = folder / "trimmed.dng"
    write_opcodes(trimmed, *cfa_trim())
    open_photo(page, trimmed)
    # The top-left pixel of the RGB crop is blue in the declared RGGB
    # pattern. List 2 changes its physical row, list 3 doesn't reset the CFA.
    pick("(2, 3) · B · 原值 30000")
    control("compare").click()
    control("lens").uncheck()
    ready()
    pick("(2, 3) · B · 原值 30000")
    page.keyboard.press("Escape")
    pick("(2, 2) · B · 原值 20000")
    export("png", trimmed, "--lens", "off")

    from verify_multicolor import four_plane, write, write_dual
    wide = folder / "four-plane.dng"
    samples, tags, _ = four_plane()
    write(wide, samples, tags)
    open_photo(page, wide)
    expect(control("step")).to_contain_text("合并全部 4 个相机通道")
    pick("通道 0 / 0 / 0 / 0")
    export("png", wide)
    dual = folder / "two-readings.dng"
    write_dual(dual)
    open_photo(page, dual)
    pick("(0, 0) · R 第 1 路 · 原值 640")
    control("compare").click()
    control("sample").select_option(label="2")
    ready()
    expect(control("sample")).to_have_value("1")
    expect(control("aLabel")).to_contain_text("第 1 路")
    expect(control("bLabel")).to_contain_text("第 2 路")
    pick("(0, 0) · R 第 1 路 · 原值 640")
    page.keyboard.press("Escape")
    pick("(0, 0) · R 第 2 路 · 原值 9000")
    export("png", dual, "--sample", "1")
    control("undo").click()
    ready()
    expect(control("sample")).to_have_value("0")
    scale = open_scaled(page, folder)
    expect(control("sample")).to_be_hidden()
    expect(control("size")).to_have_text("8 × 24")
    control("compare").click()
    control("bestQuality").check()
    ready()
    expect(control("reference")).to_be_hidden()
    expect(control("size")).to_have_text("12 × 36")
    control("undo").click()
    ready()
    expect(control("size")).to_have_text("8 × 24")
    control("redo").click()
    ready()
    export("png", scale, "--best-quality")
    expect(detail(page, "缩放")).to_contain_text("1.5 × 0.66667 · 最佳质量再乘 1.5")
    fit()


def open_scaled(page, folder):
    from verify_sensor import fixture as sensor_fixture
    scale = folder / "scaled.dng"
    sensor_fixture(scale, "rgb", scaled=True)
    open_photo(page, scale)
    return scale


def check_white_limits(page, folder):
    # This identity-matrix Bayer ramp has a 1800 K neutral, below the
    # temperature slider's 2000 K minimum. Adjusting tint must keep it.
    import tifffile
    warm = folder / "warm.dng"
    warm.write_bytes(fixture(width=32, height=32, samples=b"\x00\x08" * 1024, camera=True))
    with tifffile.TiffFile(warm, mode="r+") as tif:
        tif.pages[0].tags[50728].overwrite((1, 1, 743086, 1000000, 77989, 1000000))
    open_photo(page, warm)
    page.locator("#raw-close").click()
    page.locator("#tabs button").first.click()
    panel = page.locator("#section-white")
    if not panel.locator("input").first.is_visible():
        panel.locator(".head").click()
    temperature = panel.get_by_role("slider", name="色温", exact=True)
    tint = panel.get_by_role("slider", name="色调", exact=True)
    shot = temperature.get_attribute("aria-valuenow")
    if abs(float(shot) - 1800) > 1:
        raise ValueError(f"wrong as-shot white balance: {shot} K")
    tint.press("ArrowRight")
    expect(tint).to_have_attribute("aria-valuenow", "1")
    expect(temperature).to_have_attribute("aria-valuenow", shot)
    page.locator("#undo").click()
    expect(panel.locator(".back")).to_be_hidden()

    # At 5000 K and +50 as shot, -150 needs a shift of -200. A clamped
    # relative shift would leave this camera at -100 instead.
    offset = folder / "offset.dng"
    offset.write_bytes(warm.read_bytes())
    with tifffile.TiffFile(offset, mode="r+") as tif:
        tif.pages[0].tags[50728].overwrite((894993895, 1000000000, 1, 1, 673711800, 1000000000))
    open_photo(page, offset)
    page.locator("#raw-close").click()
    page.locator("#tabs button").first.click()
    if abs(float(tint.get_attribute("aria-valuenow")) - 50) > 0.1:
        raise ValueError("wrong as-shot tint")
    field = panel.get_by_role("textbox", name="色调", exact=True)
    field.fill("-150")
    field.press("Enter")
    expect(tint).to_have_attribute("aria-valuenow", "-150")
    if abs(float(temperature.get_attribute("aria-valuenow")) - 5000) > 1:
        raise ValueError("changing tint shifted the white balance temperature")


def check_recovery(page, cli, files, folder, site):
    control, ready, export, fit, pick = inspector(page, cli, folder)
    page.goto((site / "moondng.html").as_uri())
    open_scaled(page, folder)
    control("bestQuality").check()
    ready()
    # Close while a large lossy main image is loading. A late worker
    # message must never overwrite the next image or enable stale exports.
    page.locator("#raw-viewport").drop({"files": files["1023"]})
    expect(page.locator("html.waiting")).to_be_attached()
    home(page)
    expect(page.locator("#inspector")).to_be_hidden()
    open_photo(page, files["1033"], drop=True)
    expect(control("size")).to_have_text("3960 × 2640")
    expect(control("algorithm")).to_be_hidden()
    expect(control("lens")).to_be_hidden()
    expect(control("tools")).to_contain_text("必选指令始终执行")
    control("photo").hover()
    expect(control("point")).to_contain_text("解码 RGB")
    pick("主图 (0, 0) · 解码 RGB 58 / 54 / 51")
    expect(detail(page, "压缩")).to_have_text("有损 JPEG · 8 位")
    expect(control("tools")).to_contain_text("3 条多项式校正曲线")
    expect(control("tools")).to_contain_text("0–255")
    export("raw", files["1033"])
    export("png", files["1033"])
    fit()
    open_photo(page, files["6734"], drop=True)
    expect(control("profileGain")).to_be_hidden()
    expect(control("undo")).to_be_disabled()
    expect(detail(page, "压缩")).to_contain_text("SOF3")
    expect(detail(page, "超精度值")).to_have_text("7489")
    expect(control("tools")).not_to_contain_text("JPEG")
    fit()
    # A 14-bit Bayer ramp in a 16-bit JPEG XL stream, without JXLDistance.
    # The page must not infer a lossless encoding from the bit depth.
    ramp = np.arange(128 * 128, dtype=np.uint16).reshape(128, 128)
    block = imagecodecs.jpegxl_encode(ramp, lossless=True, numthreads=1)
    source = folder / "ramp-xl.dng"
    source.write_bytes(fixture(width=128, height=128, compression=52546, bits=14, samples=block))
    control("close").click()
    with page.expect_file_chooser() as chooser:
        page.locator("#open").click()
    chooser.value.set_files(source)
    inspect_photo(page)
    control("photo").hover()
    expect(control("point")).to_contain_text("解码值")
    pick("解码值 16256")
    expect(detail(page, "采样")).to_contain_text("14 bit")
    expect(detail(page, "压缩")).to_have_text("JPEG XL · 16 位码流")
    expect(control("tools")).to_contain_text("单通道码值")
    export("raw", source)
    fit()
    broken = folder / "short-xl.dng"
    broken.write_bytes(fixture(width=128, height=128, compression=52546, samples=block[:-1]))
    page.locator("#file").set_input_files(broken)
    failed_load(page, "JPEG XL")
    home(page)
    # A failed load must clear both the exporter and the interpretation of
    # the next file. Exercise values that cannot be stored in a uint16.
    for dtype, value, label in [("<u4", 4294967295, "uint32"), ("<f4", -0.125, "float32")]:
        block = zlib.compress(np.full((128, 128), value, dtype=dtype).tobytes())
        path = folder / f"{label}.dng"
        path.write_bytes(fixture(width=128, height=128, compression=8, bits=32,
                                 sample_format=3 if label == "float32" else 1, samples=block))
        open_photo(page, path)
        pick(f"原值 {value}")
        expect(control("samples")).to_contain_text(label)
        expect(detail(page, "压缩")).to_have_text("Deflate · 预测器 1")
        export("raw", path)
        fit()
    damaged = folder / "checksum.dng"
    damaged.write_bytes(fixture(width=128, height=128, compression=8, bits=32, sample_format=3,
                                samples=block[:-1] + bytes([block[-1] ^ 1])))
    page.locator("#file").set_input_files(damaged)
    failed_load(page, "Deflate")
    home(page)
    if "fp24-deflate" in files:
        path = files["fp24-deflate"]
        open_photo(page, path)
        expect(control("size")).to_have_text("5796 × 3870")
        expect(detail(page, "采样")).to_contain_text("24 bit")
        expect(detail(page, "数据类型")).to_have_text("浮点 · 小端")
        expect(detail(page, "压缩")).to_have_text("Deflate · 预测器 34894")
        expect(control("samples")).to_contain_text("float32")
        export("raw", path)
        export("png", path)
        fit()
        home(page)
    with page.expect_file_chooser() as chooser:
        page.locator("#choose").click()
    chooser.value.set_files(files["5098"])
    inspect_photo(page)
    expect(detail(page, "相机")).to_contain_text("PowerShot")
    expect(control("hueSat")).to_be_hidden()
    expect(control("algorithm")).to_be_visible()
    expect(control("profileGain")).to_be_hidden()
    expect(control("highlights")).to_be_visible()
    expect(control("samples")).to_contain_text("导出传感器 RAW")
    expect(control("samples")).to_contain_text("uint16")
    fit()

    # Sample patch 22 of a real gray chart. The first (white) patch has
    # clipped green sites and must not silently change the existing edit.
    page.set_viewport_size({"width": 1366, "height": 836})
    open_photo(page, files["4169"], drop=True)

    expect(control("highlights")).not_to_be_checked()
    control("highlights").check()
    ready()
    export("png", files["4169"], "--highlights", "on")
    control("undo").click()
    ready()
    expect(control("highlights")).not_to_be_checked()
    control("close").click()
    page.locator("#tabs button").first.click()
    panel = page.locator("#section-white")
    temperature = panel.get_by_role("slider", name="色温", exact=True)
    tint = panel.get_by_role("slider", name="色调", exact=True)
    original = temperature.get_attribute("aria-valuenow")
    page.keyboard.press("w")
    expect(panel.get_by_role("button", name="吸管取灰")).to_have_attribute("aria-pressed", "true")
    page.keyboard.press("Escape")
    expect(panel.get_by_role("button", name="吸管取灰")).to_have_attribute("aria-pressed", "false")

    def gray(x, touch=False):
        picker = panel.get_by_role("button", name="吸管取灰")
        picker.click()
        expect(picker).to_have_attribute("aria-pressed", "true")
        box = page.locator("#base").bounding_box()
        click = page.touchscreen.tap if touch else page.mouse.click
        click(box["x"] + x / 4056 * box["width"], box["y"] + 2284 / 3040 * box["height"])

    # The main preview is scaled to the viewport. Measure the same two
    # patches in photo coordinates, waiting for each painted edit.
    spreads = """() => {
        const canvas = document.querySelector("#base");
        return [1832, 2732].map(x => {
            const u = Math.round(x * canvas.width / 4056);
            const v = Math.round(2284 * canvas.height / 3040);
            const p = canvas.getContext("2d").getImageData(u-8, v-8, 16, 16).data;
            const medians = [0,1,2].map(c => p.filter((_, i) => i % 4 === c).sort()[128]);
            return Math.max(...medians) - Math.min(...medians);
        });
    }"""
    before = page.evaluate(spreads)
    gray(932)
    expect(page.locator("#notice")).to_contain_text("这里没法当作灰色")
    expect(temperature).to_have_attribute("aria-valuenow", original)
    expect(page.locator("#undo")).to_be_disabled()
    gray(2282, touch=True)
    expect(temperature).not_to_have_attribute("aria-valuenow", original)
    picked = temperature.get_attribute("aria-valuenow")
    page.wait_for_function(f"b => ({spreads})().every((v,i) => v < b[i])", arg=before)
    print(f"#4169 picked {picked} K tint {tint.get_attribute('aria-valuenow')}, "
          f"RGB8 spread on grays 21/23: {before} -> {page.evaluate(spreads)}")
    page.locator("#undo").click()
    expect(temperature).to_have_attribute("aria-valuenow", original)
    page.wait_for_function(f"b => ({spreads})().every((v,i) => v === b[i])", arg=before)
    page.locator("#redo").click()
    expect(temperature).to_have_attribute("aria-valuenow", picked)

    check_white_limits(page, folder)

    page.set_viewport_size({"width": 390, "height": 844})
    page.goto((site / "moondng-example.html").as_uri())
    fit()
    page.locator("#samples .sample").click()
    inspect_photo(page)
    expect(control("size")).to_have_text("1920 × 1080")
    home(page)
    open_photo(page, files["5961"])
    expect(detail(page, "相机")).to_contain_text("Pixel 6 Pro")
    expect(control("lens")).to_be_enabled()
    # First displayed site on this Pixel 6 Pro file maps through WarpRectilinear
    # to (8.58988, 8.44901). The Bayer view uses the unwarped crop origin.
    pick("(9, 8) · B · 原值 1579")
    page.keyboard.press("c")
    page.keyboard.press("1")
    ready()
    expect(control("reference")).to_be_visible()
    pick("(9, 8) · B · 原值 1579")
    page.keyboard.press("Escape")
    pick("(8, 8) · G · 原值 1553")
    page.keyboard.press("4")
    control("lens").uncheck()
    ready()
    export("png", files["5961"], "--lens", "off")
    page.keyboard.press("r")
    ready()
    expect(control("lens")).to_be_checked()
    path = check_warnings(page, folder)
    export("png", path, "--stage", "sensor", "--tone", "clip")
    home(page)
    expect(control("shadows")).to_have_attribute("aria-pressed", "false")
    expect(control("lights")).to_have_attribute("aria-pressed", "false")
    expect(page.locator("#welcome")).to_be_visible()
    fit()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--storage-cache", type=Path, help="also export the HDRMerge FP24 Deflate sample in Chromium")
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--engine", choices=("chromium", "firefox", "webkit"), default="chromium",
                        help="full Chromium suite or a shorter photo, layer and export test on other engines")
    parser.add_argument("--browser", help="optional executable for the selected engine")
    parser.add_argument("--jobs", type=int, default=1, help="parallel Chromium sections (default: 1)")
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    ids = ("2649", "4264", "7317")
    if args.engine == "chromium":
        ids += ("2916", "974", "2644", "1955", "3864", "5098", "7280", "5961", "4169", "6734", "1023", "1033", "1110", "6168")
    files = {s["id"]: sample_file(s, args.cache, False).resolve() for s in read_samples()
             if s["id"] in ids}
    if args.engine == "chromium" and args.storage_cache:
        from verify_storage import SAMPLES
        sample = next(s for s in SAMPLES if s["id"] == "fp24-deflate")
        files[sample["id"]] = sample_file(sample, args.storage_cache, False).resolve()
    full = args.engine == "chromium"
    executable = args.browser
    if full:
        executable = executable or shutil.which("google-chrome-stable") or shutil.which("google-chrome")
    with tempfile.TemporaryDirectory() as directory:
        site = Path(directory)
        build = [sys.executable, ROOT / "studio/build.py"]
        subprocess.run([*build, site / "moondng.html", "--no-samples"], check=True)
        if full:
            subprocess.run([*build, site / "moondng-example.html"], check=True)
        flags = ["--disable-gpu", "--disable-gpu-compositing", "--disable-gpu-rasterization",
                 "--disable-webgl", "--disable-vulkan", "--ozone-platform=headless"] if full else []

        def run_section(section):
            # The HTML is read-only. Each thread owns its Playwright driver,
            # browser and working directory for fixtures and native exports.
            with tempfile.TemporaryDirectory() as folder, sync_playwright() as p:
                browser = getattr(p, args.engine).launch(executable_path=executable, args=flags)
                try:
                    context = browser.new_context(viewport={"width": 1366, "height": 836},
                                                  locale="zh-CN", offline=True, has_touch=True)
                    page = context.new_page()
                    errors, remote = [], []
                    page.on("pageerror", lambda e: errors.append(str(e)))
                    page.on("request", lambda r: remote.append(r.url) if r.url.startswith(("http:", "https:")) else None)
                    section(page, args.cli.resolve(), files, Path(folder), site)
                finally:
                    browser.close()
                if errors or remote:
                    raise ValueError(f"{section.__name__}: page errors {errors}, network requests {remote}")
                print(f"{args.engine} {section.__name__} passed", flush=True)
                return browser.version

        sections = (check_edits, check_profiles, check_sensors, check_recovery) if full else (check_other_engines,)
        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            versions = list(pool.map(run_section, sections))
        scope = "open, edit, probe, export and recovery" if full else "open, edit, layer export and recovery"
        print(f"{args.engine} {versions[0]}: offline {scope} passed")


if __name__ == "__main__":
    main()
