#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Build the studio: one offline HTML file, or a folder for a web server."""
import argparse
import base64
from collections import Counter
import hashlib
from html import escape
import itertools
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
HERE = ROOT / "studio"
MOON = pathlib.Path(os.environ.get("MOON_HOME", pathlib.Path.home() / ".moon"))
sys.path.insert(0, str(ROOT / "tools"))
from verify_raw import read_samples, sample_file


def compile_package(target, package):
    subprocess.run(["moon", "build", "--release", "--target", target, package],
                   cwd=ROOT, env={**os.environ, "MOON_WORK": "off"}, check=True)
    name = package.rsplit("/", 1)[1]
    suffix = "js" if target == "js" else "wasm"
    return ROOT / "_build" / target / "release" / "build" / package / f"{name}.{suffix}"


def compact_wasm(path, *features):
    """Let local variables that are never in use together share a place. That
    takes a tenth off the download and leaves every calculation as it is."""
    tool = MOON / "bin/moon-wasm-opt"
    if not tool.exists():
        return path
    out = path.with_suffix(".small.wasm")
    features = ("simd", "bulk-memory", "nontrapping-float-to-int", "sign-ext", "multivalue", "mutable-globals", *features)
    subprocess.run([tool, path, "-o", out, *(f"--enable-{name}" for name in features), "--strip-debug",
                    "--strip-producers", "--coalesce-locals", "--reorder-locals", "--vacuum"], check=True)
    return out


def compact_script(text):
    """Shorten the compiler's long names and drop the indentation. The page
    has a quarter less to download before it answers."""
    if any(line.count("`") % 2 for line in text.splitlines()):
        raise ValueError("a template literal over several lines would lose its spaces")
    word = r"(?<![\w$])[\w$]+"
    used = Counter(re.findall(word, text))
    letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
    fresh = (name for size in itertools.count(1) for chars in itertools.product(letters, repeat=size)
             if (name := "$" + "".join(chars)) not in used)
    short = {name: next(fresh) for name, _ in used.most_common() if name.startswith("_M0")}
    text = re.sub(word, lambda m: short.get(m[0], m[0]), text)
    return re.sub(r"^[ \t]+", "", text, flags=re.M)


def smaller(path, kind):
    """Convert a checked original, so that a slow line has less to fetch."""
    if kind == "original":
        return path
    options = {"lossless": ["--compression", "jpeg"], "lossy": ["--lossy"]}[kind]
    out = ROOT / "_build/samples" / path.name
    out.parent.mkdir(parents=True, exist_ok=True)
    out.unlink(missing_ok=True)
    subprocess.run(["moon", "run", "--release", "--target", "wasm", "cmd/moondng", "--", "convert", path, out, *options],
                   cwd=ROOT, env={**os.environ, "MOON_WORK": "off"}, check=True)
    return out


def examples(args):
    if args.no_samples:
        return {}
    if args.gallery:
        args.sample_cache.mkdir(parents=True, exist_ok=True)

        def original(sample):
            ours = ROOT / "examples"
            held = (ours / f"{sample['id']}.dng").exists()
            return sample_file(sample, ours if held else args.sample_cache, True)

        return {s["id"]: (s["camera"], smaller(original(s), s["copy"]))
                for s in read_samples(HERE / "photos/gallery.tsv")}
    sample = next(s for s in read_samples() if s["id"] == "7280")
    return {"7280": ("Sigma fp", sample_file(sample, ROOT / "examples", False))}


def asset_url(path):
    # WebKit can reuse a script or engine even after the offline cache changes.
    return path.name + "?" + hashlib.sha256(path.read_bytes()).hexdigest()[:16]


def offline_site(out, samples, script, engines):
    assets = ["index.html", script]
    for name in ("manifest.webmanifest", "icon-192.png", "icon-512.png"):
        shutil.copy(HERE / name, out)
        assets.append(name)
    assets.extend(f"photos/{key}.avif" for key in ("hero", *samples))
    worker = (HERE / "offline.js").read_text(encoding="utf-8")
    worker = worker.replace("__ASSETS__", json.dumps(assets)).replace("__ENGINES__", json.dumps(engines))
    digest = hashlib.sha256(worker.encode())
    for url in [*assets, *engines.values()]:
        digest.update((out / url.partition("?")[0]).read_bytes())
    (out / "sw.js").write_text(worker.replace("__VERSION__", digest.hexdigest()[:16]), encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=pathlib.Path, help="an .html file, or a folder for a web server")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--no-samples", action="store_true", help="leave out the sample photographs")
    mode.add_argument("--gallery", action="store_true",
                      help="include five CC0 examples in the HTML file or site, downloading missing files")
    parser.add_argument("--sample-cache", type=pathlib.Path,
                        default=pathlib.Path.home() / ".cache/moondng", help="local DNG cache for --gallery")
    args = parser.parse_args()
    samples = examples(args)
    engine = compact_wasm(compile_package("wasm-gc", "studio/engine"), "reference-types", "gc")
    mobile = compact_wasm(compile_package("wasm", "studio/engine"))
    script = compact_script((HERE / "inspect-view.js").read_text(encoding="utf-8") + "\n"
                            + compile_package("js", "studio/app").read_text(encoding="utf-8"))
    version = re.search(r'^version\s*=\s*"([^"]+)"', (ROOT / "moon.mod").read_text(encoding="utf-8"), re.M)[1]
    html = (HERE / "index.html").read_text(encoding="utf-8").replace("<!--VERSION-->", version)
    notices = "\n".join(path.read_text(encoding="utf-8") for path in
                        (ROOT / "NOTICE", ROOT / "LICENSE", MOON / "lib/core/NOTICE"))
    html = html.replace("<!--NOTICES-->", escape(notices))
    style = "\n".join((HERE / name).read_text(encoding="utf-8") for name in ("style.css", "inspect.css"))
    html = html.replace("<!--STYLE-->", f"<style>{style}</style>")
    if samples:
        html = html.replace('id="try-samples" hidden', 'id="try-samples"')

    def packed(name, kind, data):
        return f'<script id="{name}" type="{kind}">{data}</script>\n  '

    worker = packed("worker-js", "text/plain", (HERE / "worker.js").read_text(encoding="utf-8"))

    def picture(name):
        image = HERE / "photos" / f"{name}.avif"
        if args.out.suffix == ".html":
            return "data:image/avif;base64," + base64.b64encode(image.read_bytes()).decode()
        (args.out / "photos").mkdir(parents=True, exist_ok=True)
        shutil.copy(image, args.out / "photos")
        return f"photos/{name}.avif"

    html = html.replace("<!--HERO-->", picture("hero"))
    for name, (camera, path) in samples.items():
        extra = "ISO 4000" if name == "7023" else "DNG"
        card = (f'<button class="sample" type="button" data-sample="{name}">'
                f'<img alt="" src="{picture(name)}"><span class="caption">{escape(camera)}'
                f'<span class="size">{extra} · {path.stat().st_size / 1e6:.1f} MB</span>'
                '<span class="size net" data-zh="需要联网" data-en="Needs internet"></span></span></button>')
        html = html.replace("<!--SAMPLES-->", card + "<!--SAMPLES-->")

    if args.out.suffix == ".html":
        parts = packed("engine-wasm", "application/wasm", base64.b64encode(engine.read_bytes()).decode())
        parts += packed("mobile-wasm", "application/wasm", base64.b64encode(mobile.read_bytes()).decode())
        parts += worker
        for name, (_, path) in samples.items():
            parts += packed(f"sample-{name}", "application/octet-stream", base64.b64encode(path.read_bytes()).decode())
        parts += "<script>" + script.replace("</script", "<\\/script") + "</script>"
        html = html.replace("  <!--EARLY-->\n", "").replace("<!--SCRIPT-->", parts)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(html, encoding="utf-8")
        print(f"{args.out}: {len(html.encode()) / 1e6:.1f} MB")
        return

    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "samples").mkdir(exist_ok=True)
    (args.out / "app.js").write_text(script, encoding="utf-8")
    shutil.copy(engine, args.out / "engine.wasm")
    shutil.copy(mobile, args.out / "mobile.wasm")
    url = asset_url(args.out / "app.js")
    engines = {name: asset_url(args.out / f"{name}.wasm") for name in ("engine", "mobile")}
    sizes = json.dumps({"mobile": mobile.stat().st_size, "engine": engine.stat().st_size})
    head = (HERE / "site-head.html").read_text(encoding="utf-8").rstrip()
    head = head.replace("__APP__", url).replace("__SIZES__", sizes).replace("__ENGINES__", json.dumps(engines))
    html = html.replace("<!--EARLY-->", head)
    html = html.replace("<!--SCRIPT-->", worker + f'<script src="{url}" onerror="loadAgain(this)"></script>')
    (args.out / "index.html").write_text(html, encoding="utf-8")
    for _, path in samples.values():
        shutil.copy(path, args.out / "samples")
    offline_site(args.out, samples, url, engines)
    print(args.out)


if __name__ == "__main__":
    main()
