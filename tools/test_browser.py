#!/usr/bin/env python3
"""Exercise the local HTML with Playwright and compare downloads with the native CLI."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zlib

import imagecodecs
import numpy as np
from playwright.sync_api import expect, sync_playwright

from build_demo import BUILD, ROOT
from test_cli import fixture
from verify_raw import read_samples, sample_file


def display_samples(element):
    # Decode a downloaded PNG in the browser's own color-managed image viewer.
    return element.evaluate("""async source => {
        if (source.decode) await source.decode();
        const canvas = document.createElement("canvas");
        canvas.width = source.naturalWidth || source.width;
        canvas.height = source.naturalHeight || source.height;
        const ctx = canvas.getContext("2d");
        ctx.drawImage(source, 0, 0);
        const pixels = ctx.getImageData(0, 0, canvas.width, canvas.height).data;
        const samples = [];
        for (let y = canvas.height <= 40 ? 0 : 40; y < canvas.height; y += canvas.height <= 40 ? 1 : 96) {
            for (let x = canvas.width <= 40 ? 0 : 40; x < canvas.width; x += canvas.width <= 40 ? 1 : 96) {
                const i = (y * canvas.width + x) * 4;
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


def touch_zoom(page):
    """Pinch off center with the gray picker armed, then pan and fit again."""
    photo = page.locator("#photo")
    start = photo.bounding_box()
    cx, cy = start["x"] + start["width"] * .43, start["y"] + start["height"] * .5
    session = page.context.new_cdp_session(page)

    def send(kind, *xs):
        session.send("Input.dispatchTouchEvent", {"type": kind, "touchPoints": [
            {"x": x, "y": cy, "id": i + 1} for i, x in enumerate(xs)]})

    page.keyboard.press("w")
    expect(page.locator("#pickGuide")).to_be_visible()
    send("touchStart", cx - 45, cx + 45)
    send("touchMove", cx - 90, cx + 90)
    send("touchEnd")
    enlarged = photo.bounding_box()
    if (abs(enlarged["width"] - 2 * start["width"]) > 2 or
            abs(enlarged["x"] + enlarged["width"] * .43 - cx) > 2):
        raise ValueError(f"pinch lost its focus or scale: {start} -> {enlarged}")
    expect(page.locator("#pickGuide")).to_be_visible()
    page.keyboard.press("Escape")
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
    expect(page.locator("#undo")).to_be_disabled()


def check_warnings(page, folder):
    """Test the composed screen, including CSS effects invisible to getImageData."""
    path = folder / "endpoints.dng"
    # Orientation 6 turns the four horizontal bands into columns. The codes
    # become 0, 1, 254 and 255 in the 8-bit sensor view.
    bands = np.repeat(np.array([65535, 64955, 20, 0], dtype="<u2"), 32 * 128)
    path.write_bytes(fixture(width=128, height=128, samples=bands.tobytes()))
    page.locator("#file").set_input_files(path)
    expect(page.locator("#png")).to_be_enabled()
    page.keyboard.press("1")
    page.locator("#tone").select_option("1")
    expect(page.locator("#png")).to_be_enabled()
    expect(page.locator("#lights")).to_have_text("纯白 25.0%")
    expect(page.locator("#shadows")).to_have_text("纯黑 25.0%")

    def check(left, right):
        photo = page.locator("#photo")
        image = imagecodecs.png_decode(photo.screenshot())
        actual = image[64, 16::32, :3].astype(int)
        expected = [left, [1] * 3, [254] * 3, right]
        if np.max(np.abs(actual - expected)) > 1 or not np.array_equal(actual[1:3], expected[1:3]):
            raise ValueError(f"unexpected display warnings {actual.tolist()}")

    black, white = [0] * 3, [255] * 3
    blue, red = [26, 166, 255], [255, 33, 69]
    check(black, white)
    page.locator("#shadows").click()
    check(blue, white)
    page.locator("#lights").click()
    check(blue, red)
    page.keyboard.press("j")
    check(black, white)
    page.keyboard.press("j")
    check(blue, red)
    return path


def check_layers(page, cli, folder, source):
    """Start on #4264's main image, then exercise real and generated layers."""
    import tifffile

    from verify_auxiliary import auxiliary_pages, write_auxiliary

    def control(name):
        return page.locator("#" + name)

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
            control(kind).click()
        download = save.value
        suffix = "-mask-1" if index is None else f"-layer-{index}"
        if download.suggested_filename != image.stem + suffix + "." + kind:
            raise ValueError(f"unexpected layer filename {download.suggested_filename}")
        if download.path().read_bytes() != dest.read_bytes():
            raise ValueError(f"browser {kind} differs from native {op} {args}")
        dest.unlink()

    control("infoTab").click()
    expect(control("compatSummary")).to_contain_text("2 项提示")
    control("compatibility").locator("summary").click()
    expect(control("compatIssues")).to_contain_text("ProfileGainTableMap")
    expect(control("compatIssues")).to_contain_text("semantic mask")
    expect(control("minimumReader")).to_have_text("1.0.0.0")
    control("editTab").click()
    expect(control("maskRow")).to_be_visible()
    control("mask").select_option("1")
    ready()
    expect(control("picker")).to_be_disabled()
    expect(control("layerHint")).to_contain_text("透明度")
    export("png", source, None, "--mask", "1", "--bits", "16")
    control("layer").select_option("1")
    ready()
    expect(control("size")).to_have_text("1512 × 2016")
    control("infoTab").click()
    expect(control("compatIssues")).to_be_visible()
    expect(control("compatSummary")).to_have_text("DNG 1.4.0.0 · 2 项提示")
    control("editTab").click()
    expect(control("ev")).to_be_hidden()
    expect(control("undo")).to_be_disabled()
    control("align").check()
    ready()
    expect(control("size")).to_have_text("3024 × 4032")
    control("photo").hover()
    expect(control("point")).to_contain_text("对齐值")
    export("png", source, 1, "--align")
    control("infoTab").click()
    expect(control("layerSource")).to_contain_text("semanticskymatte")
    export("raw", source, 1)
    control("editTab").click()
    control("layer").select_option("-1")
    ready()
    expect(control("mask")).to_have_value("1")
    expect(control("bits")).to_have_value("16")
    control("undo").click()
    ready()
    expect(control("mask")).to_have_value("-1")
    expect(control("picker")).to_be_enabled()

    path = folder / "planes.dng"
    images = write_auxiliary(path, big=True)
    # The broken semantic plane is not needed by the main profile.
    with tifffile.TiffFile(path, mode="r+") as tif:
        auxiliary_pages(tif, images)["person_b"].tags[262].overwrite(4)
    control("file").set_input_files(path)
    ready()
    expect(control("mask")).to_have_value("-1")
    expect(control("bits")).to_have_value("8")
    page.set_viewport_size({"width": 320, "height": 568})
    control("infoTab").click()
    expect(control("compatSummary")).to_have_text("DNG 1.7.1.0 · 1 项提示")
    control("compatibility").locator("summary").click()
    expect(control("compatIssues")).to_contain_text("附图的颜色类型与用途不符")
    expect(control("compatIssues")).to_contain_text("52527 in image 8")
    if control("info").evaluate("e => e.scrollWidth > e.clientWidth"):
        raise ValueError("auxiliary diagnostics overflow at 320px")
    control("editTab").click()
    for i in [0, 1, 2, 6]:
        control("layer").select_option(str(i))
        ready()
        if i == 2:
            control("mask").select_option("3")
            ready()
            control("background").select_option("2")
            ready()
            expect(control("layerHint")).to_contain_text("合成")
        else:
            export("png", path, i)
        control("layer").scroll_into_view_if_needed()
        if page.locator(".panels").evaluate("node => node.scrollWidth > node.clientWidth"):
            raise ValueError("layer selection overflows the mobile panel")
    control("photo").hover()
    expect(control("point")).to_contain_text(" m")
    control("layer").select_option("8")
    expect(control("status")).to_contain_text("无法读取")
    expect(control("png")).to_be_disabled()
    expect(control("raw")).to_be_disabled()
    expect(control("photo")).to_be_hidden()
    control("layer").select_option("-1")
    ready()
    expect(control("mask")).to_have_value("-1")
    expect(control("ev")).to_be_visible()
    page.set_viewport_size({"width": 1366, "height": 836})
    print("Sky PNG16, aligned sky, layer samples, preview, enhanced, depth, per-layer history and recovery matched")



def check_file_tools(page, source, folder):
    """Use real Exif/XMP, then a damaged copy and an independent four-fork packet."""
    import tifffile
    from verify_digests import PARTS, damage, write_packet_file

    def control(name):
        return page.locator("#" + name)

    def open_info(path):
        control("file").set_input_files(path)
        expect(control("png")).to_be_enabled(timeout=45000)
        control("infoTab").click()

    def verify(expected):
        control("verify").click()
        expect(control("checkResult")).to_have_text(expected, timeout=45000)
        expect(control("png")).to_be_enabled()

    def download(kind):
        with page.expect_download(timeout=45000) as event:
            control(kind).click()
        return event.value.suggested_filename, event.value.path().read_bytes()

    page.goto((BUILD / "moondng.html").as_uri())
    bad = folder / "bad-digest.dng"
    damage(source, bad, 50972)
    # Scanners #3215 and #4272 use UNDEFINED. Accepting the type must not skip verification.
    with tifffile.TiffFile(bad, mode="r+") as tif:
        tag = tif.pages[0].tags[50972]
        tag.overwrite(tag.value, dtype=7)
    open_info(bad)
    control("compatibility").locator("summary").click()
    expect(control("compatIssues")).to_contain_text("摘要类型不标准，已按 16 字节读取")
    expect(control("compatIssues")).to_contain_text("RawImageDigest · expected BYTE")
    verify("摘要不符 · 50972")
    open_info(source)
    expect(control("checkResult")).to_have_text("1 项摘要待校验")
    expect(control("captureLine")).to_contain_text("ISO 100")
    expect(control("captureLine")).to_contain_text("1/53 s")
    expect(control("compatSummary")).to_have_text("DNG 1.3.0.0")
    control("compatibility").locator("summary").click()
    expect(control("backwardVersion")).to_have_text("1.1.0.0")
    expect(control("minimumReader")).to_have_text("1.0.0.0")
    expect(control("compatIssues")).to_be_empty()
    before = download("png")
    verify("1 项摘要一致")
    with tifffile.TiffFile(source) as tif:
        xmp = tif.pages[0].tags[700].value
    if download("attachment") != (source.stem + ".xmp", xmp) or download("png") != before:
        raise ValueError("XMP extraction or unchanged render after verification failed")

    viewport = page.viewport_size
    page.set_viewport_size({"width": 320, "height": 640})
    archive = folder / "packed.tiff"
    write_packet_file(archive, big=True, order=">")
    broken = folder / "broken.dng"
    damage(archive, broken, 50828)
    open_info(broken)
    verify("摘要不符 · 50973")
    control("packet").select_option("1")
    control("attachment").click()
    expect(control("status")).to_contain_text("导出失败")
    open_info(archive)
    expect(control("captureLine")).to_contain_text("102400")
    expect(control("captureDetails")).to_contain_text("Burst")
    if control("info").evaluate("e => e.scrollWidth > e.clientWidth"):
        raise ValueError("metadata overflows the narrow panel")
    control("editTab").click()
    control("layer").select_option("0")
    expect(control("png")).to_be_enabled(timeout=45000)
    control("infoTab").click()
    verify("3 项摘要一致")
    control("packet").select_option("1")
    if download("attachment") != ("packed-original.raw", PARTS["raw"]):
        raise ValueError("attachment name or embedded original differs on a preview")
    control("home").click()
    plain = folder / "plain.dng"
    plain.write_bytes(fixture())
    open_info(plain)
    expect(control("verify")).to_be_hidden()
    expect(control("attachmentRow")).to_be_hidden()
    expect(control("captureLine")).to_be_hidden()
    expect(control("checkResult")).to_contain_text("未写入")
    expect(control("minimumReader")).to_be_hidden()
    control("compatibility").locator("summary").click()
    expect(control("compatIssues")).to_contain_text("UniqueCameraModel")
    expect(control("backwardVersion")).to_have_text("1.4.0.0（默认）")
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
    expect(control("compatSummary")).to_have_text("DNG 1.4.0.0 · 3 项提示")
    control("compatibility").locator("summary").click()
    for notice in ("DNGVersion · extra version", "DNGBackwardVersion · extra version",
                   "版本号含多余字节", "声明的最低版本偏低"):
        expect(control("compatIssues")).to_contain_text(notice)
    open_info(declared)
    expect(control("compatSummary")).to_have_text("DNG 1.4.0.0 · 1 项提示")
    control("compatibility").locator("summary").click()
    expect(control("minimumReader")).to_have_text("1.4.0.0")
    expect(control("requirements")).to_contain_text("Deflate")
    expect(control("compatIssues")).to_contain_text("DNGBackwardVersion")
    expect(control("compatIssues")).not_to_contain_text("UniqueCameraModel")
    if control("info").evaluate("e => e.scrollWidth > e.clientWidth"):
        raise ValueError("compatibility diagnostics overflow at 320px")
    open_info(source)
    expect(control("compatSummary")).to_have_text("DNG 1.3.0.0")
    expect(control("compatIssues")).to_be_empty()
    expect(control("requirements")).to_be_empty()
    control("home").click()
    page.set_viewport_size(viewport)
    print("Compatibility, Exif, XMP, damaged digest, archive recovery, layer selection and metadata reset passed")


def exercise(page, cli, files, folder, *, full=True):
    def control(name):
        return page.locator("#" + name)

    def ready():
        expect(control("png")).to_be_enabled(timeout=45000)
        expect(control("photo")).to_be_visible()
        expect(control("status")).to_be_hidden()

    def export(kind, source, *options):
        expected = folder / ("native." + kind)
        command = "raw" if kind == "raw" else "develop"
        subprocess.run([cli, command, source, expected, *options], check=True)
        with page.expect_download(timeout=45000) as save:
            control(kind).click()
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

    check_file_tools(page, files["2649"], folder)
    if not full:
        # No Chromium-only touch emulation. WebKit cannot read a File
        # transferred directly from file:// to a Blob worker.
        page.goto((BUILD / "moondng.html").as_uri())
        for key, size in (("2649", "1904 × 1064"), ("4264", "3024 × 4032")):
            control("file").set_input_files(files[key])
            ready()
            expect(control("size")).to_have_text(size)
            expect(page.locator(".stages")).to_have_css("opacity", "1")
            control("compare").click()
            control("ev").fill("0.5")
            control("ev").dispatch_event("change")
            ready()
            export("png", files[key], "--exposure", "0.5")
        # Reopen after comparison so the mask export starts at the original exposure.
        page.reload()
        control("file").set_input_files(files["4264"])
        ready()
        control("bits").select_option("16")
        ready()
        check_layers(page, cli, folder, files["4264"])
        return

    page.goto((BUILD / "moondng-example.html").as_uri())
    control("about").click()
    expect(control("licenses")).to_be_visible()
    control("licenses").get_by_role("button").click()
    expect(control("licenses")).to_be_hidden()
    control("try").click()
    ready()
    expect(control("size")).to_have_text("2816 × 2112")
    control("photo").hover()
    expect(control("point")).to_contain_text(" · 原值 ")
    control("zoom").click()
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
    expect(control("zoom")).to_have_text("适应窗口")
    page.keyboard.press("z")
    expect(control("scale")).not_to_have_text("100%")
    control("infoTab").click()
    export("raw", files["5098"])
    control("editTab").click()
    export("png", files["5098"])

    # A release at the starting value may not dispatch change in Chromium.
    control("ev").scroll_into_view_if_needed()
    box = control("ev").bounding_box()
    x, y = box["x"] + box["width"] / 2, box["y"] + box["height"] / 2
    page.mouse.move(x, y)
    page.mouse.down()
    page.mouse.move(x + 60, y, steps=5)
    expect(control("draft")).to_be_visible()
    expect(control("png")).to_be_disabled()
    expect(control("compare")).to_be_disabled()
    if control("draft").evaluate("c => Math.max(c.width, c.height)") > 900:
        raise ValueError("drag did not switch to a reduced preview")
    page.mouse.move(x, y, steps=5)
    page.mouse.up()
    ready()
    expect(control("ev")).to_have_value("0")
    expect(control("draft")).to_be_hidden()
    expect(control("undo")).to_be_disabled()
    page.mouse.move(x, y)
    page.mouse.down()
    page.mouse.move(x + 50, y, steps=10)
    page.mouse.up()
    ready()
    expect(control("ev")).not_to_have_value("0")
    # A reset must not put the first click's position in undo history.
    dragged = control("ev").input_value()
    page.mouse.dblclick(box["x"] + box["width"] * .82, y)
    ready()
    expect(control("ev")).to_have_value("0")
    page.keyboard.press("Control+z")
    ready()
    expect(control("ev")).to_have_value(dragged)
    control("undo").click()
    ready()
    expect(control("ev")).to_have_value("0")
    expect(control("undo")).to_be_disabled()
    expect(control("redo")).to_be_enabled()

    control("tone").select_option("2")
    ready()
    expect(control("redo")).to_be_disabled()
    export("png", files["5098"], "--tone", "linear")
    # A pinned A should remain unchanged as edits are applied to B.
    control("compare").click()
    reference = display_samples(control("reference"))
    expect(control("aLabel")).to_contain_text("双线性")
    page.get_by_text("Malvar", exact=True).click()
    for name, value in [("ev", "-0.5"), ("brightness", "0.25"), ("saturation", "1.2"),
                        ("temperature", "4500"), ("tint", "17")]:
        control(name).fill(value)
    control("bits").select_option("16")
    ready()
    expect(control("white")).to_have_value("manual")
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
    export("png", files["5098"], "--tone", "linear", "--algorithm", "malvar",
           "--temperature", "4500", "--tint", "17", "--exposure", "-0.5",
           "--brightness", "0.25", "--saturation", "1.2", "--bits", "16")

    control("orientation").select_option("6")
    expect(control("reference")).to_be_hidden()
    # Burst changes while a full render is still in flight.
    for label in ("Bayer 灰度", "去马赛克", "白平衡"):
        page.locator(".stages").get_by_text(label, exact=True).click()
    for ev in ("-1.0", "1.5", "0.5"):
        control("ev").fill(ev)
    control("tone").select_option("1")
    ready()
    expect(control("size")).to_have_text("2112 × 2816")
    export("png", files["5098"], "--stage", "balanced", "--tone", "clip", "--algorithm", "malvar",
           "--temperature", "4500", "--tint", "17", "--exposure", "0.5", "--brightness", "0.25",
           "--saturation", "1.2", "--orientation", "6", "--bits", "16")
    control("reset").click()
    ready()
    expect(control("ev")).to_have_value("0")
    expect(control("size")).to_have_text("2816 × 2112")

    page.keyboard.press("Control+z")
    ready()
    expect(control("ev")).to_have_value("0.5")
    expect(control("bits")).to_have_value("16")
    expect(control("size")).to_have_text("2112 × 2816")
    page.keyboard.press("Control+Shift+z")
    ready()
    expect(control("ev")).to_have_value("0")
    expect(control("size")).to_have_text("2816 × 2112")

    page.set_viewport_size({"width": 390, "height": 844})
    control("viewport").drop({"files": files["2649"]})
    ready()
    expect(control("undo")).to_be_disabled()
    expect(control("redo")).to_be_disabled()
    expect(control("size")).to_have_text("1904 × 1064")
    touch_zoom(page)
    control("infoTab").click()
    expect(control("codec")).to_contain_text("SOF3")
    expect(control("storage")).to_contain_text("32 块")
    export("raw", files["2649"])
    control("editTab").click()
    page.get_by_text("AHD", exact=True).click()
    ready()
    export("png", files["2649"], "--algorithm", "ahd")
    fit()
    control("viewport").drop({"files": files["7317"]})
    ready()
    control("infoTab").click()
    expect(control("codec")).to_contain_text("有损 JPEG SOF1 · 12 位 CFA")
    expect(control("rawHint")).to_contain_text("0–4095")
    export("raw", files["7317"])
    export("png", files["7317"])
    invalid = folder / "invalid.dng"
    invalid.write_bytes(b"invalid header")
    truncated = folder / "short.dng"
    truncated.write_bytes(files["2649"].read_bytes()[:7])
    for target, path, error in [("viewport", invalid, "无法识别"), ("welcome", truncated, "不完整")]:
        control(target).drop({"files": path})
        expect(control("status")).to_contain_text(error, timeout=20000)
        expect(control("photo")).to_be_hidden()
        for name in ("raw", "png"):
            expect(control(name)).to_be_disabled()
    control("welcome").drop({"files": files["3864"]})
    ready()
    control("orientation").select_option("8")
    ready()
    expect(control("size")).to_have_text("2432 × 3248")
    export("png", files["3864"], "--orientation", "8")
    # LG recorded this scene upside down with an unknown orientation.
    # Preserve the stored order and leave a manual override available.
    control("viewport").drop({"files": files["1110"]})
    ready()
    expect(control("orientation")).to_have_value("0")
    export("png", files["1110"])
    # A bright edge on this photograph used to turn pink while dragging.
    # At -2 EV without the final tone curve, this 5x5 footprint stays in
    # gamut. The draft should equal the full render averaged in linear light.
    control("tone").select_option("1")
    ready()
    control("ev").evaluate("s => { s.value = -2; s.dispatchEvent(new Event('input')); }")
    expect(control("draft")).to_be_visible()
    draft = control("draft").evaluate(
        "c => Array.from(c.getContext('2d').getImageData(467, 338, 1, 1).data).slice(0, 3)")
    control("ev").dispatch_event("change")
    ready()
    region = control("photo").evaluate(
        "c => Array.from(c.getContext('2d').getImageData(2335, 1690, 5, 5).data)")
    rgb = np.asarray(region).reshape(-1, 4)[:, :3]
    if rgb.min() <= 10 or rgb.max() == 255:
        raise ValueError("expected an unclipped highlight patch in the power-law part of sRGB")
    mean = np.mean(((rgb / 255 + .055) / 1.055) ** 2.4, axis=0)
    expected = np.rint(255 * (1.055 * mean ** (1 / 2.4) - .055))
    np.testing.assert_allclose(draft, expected, rtol=0, atol=1, err_msg="Nexus 5X draft")
    print(f"Nexus 5X draft {draft} vs linear-light average {expected.astype(int).tolist()}")
    control("reset").click()
    ready()
    control("infoTab").click()
    control("compatibility").locator("summary").click()
    expect(control("compatIssues")).to_contain_text("unknown value 9")
    expect(control("compatIssues")).to_contain_text("设置画面方向")
    control("editTab").click()
    control("orientation").select_option("3")
    ready()
    export("png", files["1110"], "--orientation", "3")
    page.reload()
    expect(control("png")).to_be_disabled()
    page.goto((BUILD / "moondng.html").as_uri())
    expect(control("try")).to_be_hidden()
    expect(control("credit")).to_be_hidden()
    with page.expect_file_chooser() as chooser:
        control("choose").click()
    chooser.value.set_files(files["7280"])
    ready()
    expect(control("hueRow")).to_be_visible()
    expect(control("lens")).to_be_disabled()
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
    control("profile").select_option("single")
    ready()
    export("png", files["7280"], "--hue-sat", "off", "--profile", "single")
    # The Lumia's three embedded calibrations share matrices but have
    # different hue/saturation tables. A draft must not reuse a stale table.
    control("viewport").drop({"files": files["2916"]})
    ready()
    expect(control("cameraProfile")).to_have_value("0")
    expect(control("cameraProfile").locator("option")).to_have_text(["Generic", "Flash", "Indoor fluorescent"])
    expect(control("lookRow")).to_be_hidden()
    expect(control("look")).not_to_be_checked()
    expect(control("colorimetricReference")).to_have_text("场景")
    expect(control("profileName")).to_contain_text("Generic")
    control("compare").click()
    control("cameraProfile").select_option("2")
    ready()
    expect(control("bLabel")).to_contain_text("Indoor fluorescent")
    expect(control("profileName")).to_contain_text("Indoor fluorescent")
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
    control("viewport").drop({"files": hdr})
    ready()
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
    control("viewport").drop({"files": fixture_path})
    ready()
    expect(control("cameraProfileRow")).to_be_hidden()
    control("white").select_option("manual")
    ready()
    for index, tag in (("1", "as-shot"), ("2", "current")):
        control("icc").select_option(index)
        ready()
        for name in ("white", "tint", "temperature", "profile", "picker"):
            expect(control(name)).to_be_disabled()
        export("png", fixture_path, "--icc", tag)
    page.keyboard.press("3")
    ready()
    expect(control("icc")).to_be_disabled()
    expect(control("white")).to_have_value("manual")
    expect(control("white")).to_be_enabled()
    page.keyboard.press("4")
    ready()
    expect(control("icc")).to_have_value("2")
    # LinearRaw has three stored values per pixel and no Bayer operations.
    control("viewport").drop({"files": files["4264"]})
    ready()
    expect(control("size")).to_have_text("3024 × 4032")
    expect(control("iccRow")).to_be_hidden()
    expect(control("look")).to_be_checked()
    expect(page.locator(".stages")).to_have_css("opacity", "1")
    expect(control("methods")).to_be_hidden()
    expect(control("highlights")).to_be_hidden()
    expect(control("profileGain")).to_be_checked()
    expect(control("hueRow")).to_be_hidden()
    expect(control("undo")).to_be_disabled()
    pick("(0, 3023) · RGB 151 / 361 / 213")
    page.keyboard.press("1")
    ready()
    expect(control("profileGain")).to_be_disabled()
    expect(control("description")).to_contain_text("相机 RGB")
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
    control("infoTab").click()
    expect(control("profileGainGrid")).to_contain_text("6 行 × 8 列")
    expect(control("rawLabel")).to_contain_text("RGB")
    export("raw", files["4264"])
    fit()
    check_layers(page, cli, folder, files["4264"])
    # Switching among sensor types must clear stale controls and readings.
    control("file").set_input_files(files["974"])
    ready()
    expect(control("white")).to_be_hidden()
    expect(control("saturation")).to_be_hidden()
    expect(control("methods")).to_be_hidden()
    expect(control("size")).to_have_text("5212 × 3468")
    pick("(2, 2) · 单色 · 原值 4298")
    page.keyboard.press("1")
    ready()
    page.keyboard.press("3")
    expect(page.locator('input[name="stage"]:checked')).to_have_value("0")
    page.keyboard.press("4")
    ready()
    export("png", files["974"])
    control("viewport").drop({"files": files["2644"]})
    ready()
    expect(control("methods")).to_be_hidden()
    expect(control("methodHint")).to_contain_text("绿色引导")
    expect(control("white")).to_be_enabled()
    expect(control("size")).to_have_text("4896 × 3264")
    pick("(20, 16) · G · 原值 1327")
    expect(control("optics")).to_have_text("线性数据 · 暗角补偿 / 重建图像 · 直线畸变校正")
    export("png", files["2644"])
    control("editTab").click()
    control("lens").uncheck()
    ready()
    expect(control("correction")).to_have_text("可选校正已关闭。")
    export("png", files["2644"], "--lens", "off")
    control("undo").click()
    ready()
    expect(control("lens")).to_be_checked()
    expect(control("correction")).to_contain_text("暗角补偿")
    control("file").set_input_files(files["1955"])
    ready()
    expect(control("lens")).to_be_disabled()
    expect(control("optics")).to_have_text("原始码值 · 暗角补偿")
    expect(control("correction")).to_contain_text("必选指令始终执行")
    expect(control("size")).to_have_text("3936 × 2608")
    export("png", files["1955"])
    fit()

    from verify_opcodes import cfa_trim, write as write_opcodes
    trimmed = folder / "trimmed.dng"
    write_opcodes(trimmed, *cfa_trim())
    control("file").set_input_files(trimmed)
    ready()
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
    from verify_sensor import fixture as sensor_fixture
    wide = folder / "four-plane.dng"
    samples, tags, _ = four_plane()
    write(wide, samples, tags)
    control("file").set_input_files(wide)
    ready()
    expect(control("description")).to_contain_text("全部 4 个通道")
    pick("通道 0 / 0 / 0 / 0")
    export("png", wide)
    dual = folder / "two-readings.dng"
    write_dual(dual)
    control("file").set_input_files(dual)
    ready()
    pick("(0, 0) · R 第 1 路 · 原值 640")
    control("compare").click()
    control("sampleIndex").select_option("1")
    ready()
    expect(control("aLabel")).to_contain_text("第 1 路")
    expect(control("bLabel")).to_contain_text("第 2 路")
    pick("(0, 0) · R 第 1 路 · 原值 640")
    page.keyboard.press("Escape")
    pick("(0, 0) · R 第 2 路 · 原值 9000")
    export("png", dual, "--sample", "1")
    control("undo").click()
    ready()
    expect(control("sampleIndex")).to_have_value("0")
    scale = folder / "scaled.dng"
    sensor_fixture(scale, "rgb", scaled=True)
    control("file").set_input_files(scale)
    ready()
    expect(control("sampleIndex")).to_be_hidden()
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
    control("infoTab").click()
    expect(control("pixelScale")).to_contain_text("1.5 × 0.66667 · 最佳质量再乘 1.5")
    fit()
    # Close while a large lossy main image is loading. A late worker
    # message must never overwrite the next image or enable stale exports.
    control("viewport").drop({"files": files["1023"]})
    expect(control("status")).to_contain_text("正在解码")
    control("home").click()
    expect(control("welcome")).to_be_visible()
    expect(control("raw")).to_be_disabled()
    expect(control("png")).to_be_disabled()
    control("welcome").drop({"files": files["1033"]})
    ready()
    expect(control("size")).to_have_text("3960 × 2640")
    expect(control("methods")).to_be_hidden()
    expect(control("lens")).to_be_disabled()
    expect(control("correction")).to_contain_text("必选指令始终执行")
    expect(control("point")).to_contain_text("解码 RGB")
    pick("主图 (0, 0) · 解码 RGB 58 / 54 / 51")
    control("infoTab").click()
    expect(control("codec")).to_have_text("有损 JPEG · 8 位")
    expect(control("optics")).to_contain_text("3 条多项式校正曲线")
    expect(control("rawHint")).to_contain_text("0–255")
    export("raw", files["1033"])
    control("editTab").click()
    export("png", files["1033"])
    fit()
    control("viewport").drop({"files": files["6734"]})
    ready()
    expect(control("profileGainRow")).to_be_hidden()
    expect(control("undo")).to_be_disabled()
    control("infoTab").click()
    expect(control("codec")).to_contain_text("7489")
    expect(control("rawHint")).not_to_contain_text("JPEG")
    fit()
    # A 14-bit Bayer ramp in a 16-bit JPEG XL stream, without JXLDistance.
    # The page must not infer a lossless encoding from the bit depth.
    ramp = np.arange(128 * 128, dtype=np.uint16).reshape(128, 128)
    block = imagecodecs.jpegxl_encode(ramp, lossless=True, numthreads=1)
    source = folder / "ramp-xl.dng"
    source.write_bytes(fixture(width=128, height=128, compression=52546, bits=14, samples=block))
    with page.expect_file_chooser() as chooser:
        control("open").click()
    chooser.value.set_files(source)
    ready()
    expect(control("point")).to_contain_text("解码值")
    pick("解码值 16256")
    control("infoTab").click()
    expect(control("depth")).to_contain_text("14 位")
    expect(control("codec")).to_have_text("JPEG XL · 16 位码流")
    expect(control("rawHint")).to_contain_text("单通道码值")
    export("raw", source)
    fit()
    broken = folder / "short-xl.dng"
    broken.write_bytes(fixture(width=128, height=128, compression=52546, samples=block[:-1]))
    control("file").set_input_files(broken)
    expect(control("status")).to_contain_text("JPEG XL")
    expect(control("raw")).to_be_disabled()
    expect(control("welcome")).to_be_visible()
    # A failed load must clear both the exporter and the interpretation of
    # the next file. Exercise values that cannot be stored in a uint16.
    for dtype, value, label in [("<u4", 4294967295, "uint32"), ("<f4", -0.125, "float32")]:
        block = zlib.compress(np.full((128, 128), value, dtype=dtype).tobytes())
        path = folder / f"{label}.dng"
        path.write_bytes(fixture(width=128, height=128, compression=8, bits=32,
                                 sample_format=3 if label == "float32" else 1, samples=block))
        control("file").set_input_files(path)
        ready()
        pick(f"原值 {value}")
        control("infoTab").click()
        expect(control("rawType")).to_have_text(label)
        expect(control("codec")).to_have_text("Deflate · 预测器 1")
        export("raw", path)
        fit()
    damaged = folder / "checksum.dng"
    damaged.write_bytes(fixture(width=128, height=128, compression=8, bits=32, sample_format=3,
                                samples=block[:-1] + bytes([block[-1] ^ 1])))
    control("file").set_input_files(damaged)
    expect(control("status")).to_contain_text("Deflate")
    expect(control("png")).to_be_disabled()
    expect(control("raw")).to_be_disabled()
    expect(control("welcome")).to_be_visible()
    if "fp24-deflate" in files:
        path = files["fp24-deflate"]
        control("file").set_input_files(path)
        ready()
        expect(control("size")).to_have_text("5796 × 3870")
        control("infoTab").click()
        expect(control("depth")).to_have_text("24 位浮点 · 小端")
        expect(control("codec")).to_have_text("Deflate · 预测器 34894")
        expect(control("rawType")).to_have_text("float32")
        export("raw", path)
        control("editTab").click()
        export("png", path)
        fit()
        control("home").click()
        expect(control("welcome")).to_be_visible()
    with page.expect_file_chooser() as chooser:
        control("choose").click()
    chooser.value.set_files(files["5098"])
    ready()
    expect(control("model")).to_contain_text("PowerShot")
    expect(control("hueRow")).to_be_hidden()
    expect(control("methods")).to_be_visible()
    expect(control("profileGainRow")).to_be_hidden()
    expect(control("highlights")).to_be_visible()
    expect(control("rawLabel")).to_have_text("导出传感器 RAW")
    expect(control("rawType")).to_have_text("uint16")
    fit()

    # Sample patch 22 of a real gray chart. The first (white) patch has
    # clipped green sites and must not silently change the existing edit.
    page.set_viewport_size({"width": 1366, "height": 836})
    control("viewport").drop({"files": files["4169"]})
    ready()

    def gray(x, touch=False):
        control("picker").click()
        expect(control("pickGuide")).to_be_visible()
        box = control("photo").bounding_box()
        click = page.touchscreen.tap if touch else page.mouse.click
        click(box["x"] + x / 4056 * box["width"], box["y"] + 2284 / 3040 * box["height"])

    def spreads():
        return control("photo").evaluate("""canvas => [1832, 2732].map(x => {
            const p = canvas.getContext("2d").getImageData(x-32, 2284-32, 64, 64).data;
            const medians = [0,1,2].map(c => p.filter((_, i) => i % 4 === c).sort()[2048]);
            return Math.max(...medians) - Math.min(...medians);
        })""")

    before = spreads()
    control("compare").click()
    gray(932)
    expect(control("pickGuide")).to_contain_text("右侧")
    control("compare").click()
    expect(control("pickGuide")).to_have_text("点选一块光照均匀的中灰区域")
    control("picker").click()
    gray(932)
    expect(control("status")).to_contain_text("重新取灰")
    expect(control("white")).to_have_value("shot")
    gray(2282, touch=True)
    expect(control("white")).to_have_value("manual")
    ready()
    temperature, tint = [control(i).input_value() for i in ("temperature", "tint")]
    after = spreads()
    if not all(a < b for a, b in zip(after, before)):
        raise ValueError(f"gray patches 21/23 did not improve after a neutral pick: {before} -> {after}")
    print(f"#4169 picked {temperature} K tint {tint}, RGB8 spread on grays 21/23: {before} -> {after}")
    control("undo").click()
    ready()
    expect(control("white")).to_have_value("shot")
    if spreads() != before:
        raise ValueError("undo did not restore the original gray patches")
    control("redo").click()
    ready()
    expect(control("white")).to_have_value("manual")
    export("png", files["4169"], "--temperature", temperature, "--tint", tint)
    expect(control("highlights")).not_to_be_checked()
    control("highlights").check()
    ready()
    export("png", files["4169"], "--temperature", temperature, "--tint", tint, "--highlights", "on")
    control("undo").click()
    ready()
    expect(control("highlights")).not_to_be_checked()

    page.set_viewport_size({"width": 390, "height": 844})
    page.goto((BUILD / "moondng-gallery.html").as_uri())
    fit()
    for button, camera in [("#try", "LG-H815"), ("#sample", "PowerShot"),
                           ('[data-sample="2671"]', "EOS 60D"), ('[data-sample="5961"]', "Pixel 6 Pro")]:
        page.locator(button).click()
        ready()
        expect(control("model")).to_contain_text(camera)
        if camera != "Pixel 6 Pro":
            control("home").click()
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
    control("home").click()
    expect(control("shadows")).to_have_attribute("aria-pressed", "false")
    expect(control("lights")).to_have_attribute("aria-pressed", "false")
    expect(control("welcome")).to_be_visible()
    fit()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--storage-cache", type=Path, help="also export the HDRMerge FP24 Deflate sample in Chromium")
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--engine", choices=("chromium", "firefox", "webkit"), default="chromium",
                        help="full Chromium suite or a shorter photo, layer and export test on other engines")
    parser.add_argument("--browser", help="optional executable for the selected engine")
    args = parser.parse_args()
    ids = ("2649", "4264")
    if args.engine == "chromium":
        ids += ("2916", "974", "2644", "1955", "3864", "5098", "7317", "7280", "5961", "4169", "6734", "1023", "1033", "1110")
    files = {s["id"]: sample_file(s, args.cache, False).resolve() for s in read_samples()
             if s["id"] in ids}
    if args.engine == "chromium" and args.storage_cache:
        from verify_storage import SAMPLES
        sample = next(s for s in SAMPLES if s["id"] == "fp24-deflate")
        files[sample["id"]] = sample_file(sample, args.storage_cache, False).resolve()
    build = [sys.executable, ROOT / "tools/build_demo.py"]
    subprocess.run(build, check=True)
    full = args.engine == "chromium"
    executable = args.browser
    if full:
        subprocess.run([*build, "--sample-cache", args.cache], check=True)
        subprocess.run([*build, "--sample-cache", args.cache, "--gallery"], check=True)
        executable = executable or shutil.which("google-chrome-stable") or shutil.which("google-chrome")
    with sync_playwright() as p, tempfile.TemporaryDirectory() as folder:
        flags = ["--disable-gpu", "--disable-gpu-compositing", "--disable-gpu-rasterization",
                 "--disable-webgl", "--disable-vulkan", "--ozone-platform=headless"] if full else []
        browser = getattr(p, args.engine).launch(executable_path=executable, args=flags)
        context = browser.new_context(viewport={"width": 1366, "height": 836}, offline=True, has_touch=True)
        page = context.new_page()
        errors, remote = [], []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.on("request", lambda r: remote.append(r.url) if r.url.startswith(("http:", "https:")) else None)
        exercise(page, args.cli.resolve(), files, Path(folder), full=full)
        browser.close()
        if errors or remote:
            raise ValueError(f"page errors {errors}, network requests {remote}")
        scope = "open, edit, probe, export and recovery" if full else "open, edit, layer export and recovery"
        print(f"{args.engine} {browser.version}: offline {scope} passed")


if __name__ == "__main__":
    main()
