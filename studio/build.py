#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Build the studio: one offline HTML file, or a folder for a web server."""
import argparse
import base64
import hashlib
from html import escape
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
HERE = ROOT / "studio"
sys.path.insert(0, str(ROOT / "tools"))
from verify_raw import read_samples, sample_file


def compile_package(target, package):
    subprocess.run(["moon", "build", "--release", "--target", target, package],
                   cwd=ROOT, env={**os.environ, "MOON_WORK": "off"}, check=True)
    name = package.rsplit("/", 1)[1]
    suffix = "js" if target == "js" else "wasm"
    return ROOT / "_build" / target / "release" / "build" / package / f"{name}.{suffix}"


def examples(args):
    if args.no_samples:
        return {}
    if args.gallery:
        args.sample_cache.mkdir(parents=True, exist_ok=True)
        return {s["id"]: (s["camera"], sample_file(s, args.sample_cache, True))
                for s in read_samples(HERE / "photos/gallery.tsv")}
    sample = next(s for s in read_samples() if s["id"] == "7280")
    return {"7280": ("Sigma fp", sample_file(sample, ROOT / "examples", False))}


def offline_site(out, samples):
    assets = ["index.html", "style.css", "app.js", "worker.js"]
    for name in ("manifest.webmanifest", "icon-192.png", "icon-512.png"):
        shutil.copy(HERE / name, out)
        assets.append(name)
    assets.extend(f"photos/{key}.jpg" for key in ("hero", *samples))
    worker = (HERE / "offline.js").read_text(encoding="utf-8")
    worker = worker.replace("__ASSETS__", json.dumps(assets))
    digest = hashlib.sha256(worker.encode())
    for path in [*assets, "engine.wasm", "mobile.wasm"]:
        digest.update((out / path).read_bytes())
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
    engine = compile_package("wasm-gc", "studio/engine")
    mobile = compile_package("wasm", "studio/engine")
    script = (HERE / "inspect-view.js").read_text(encoding="utf-8") + "\n"
    script += compile_package("js", "studio/app").read_text(encoding="utf-8")
    version = re.search(r'^version\s*=\s*"([^"]+)"', (ROOT / "moon.mod").read_text(encoding="utf-8"), re.M)[1]
    html = (HERE / "index.html").read_text(encoding="utf-8").replace("<!--VERSION-->", version)
    home = pathlib.Path(os.environ.get("MOON_HOME", pathlib.Path.home() / ".moon"))
    notices = "\n".join(path.read_text(encoding="utf-8") for path in
                        (ROOT / "NOTICE", ROOT / "LICENSE", home / "lib/core/NOTICE"))
    html = html.replace("<!--NOTICES-->", escape(notices))
    style = "\n".join((HERE / name).read_text(encoding="utf-8") for name in ("style.css", "inspect.css"))

    def picture(name):
        image = HERE / "photos" / f"{name}.jpg"
        if args.out.suffix == ".html":
            return "data:image/jpeg;base64," + base64.b64encode(image.read_bytes()).decode()
        (args.out / "photos").mkdir(parents=True, exist_ok=True)
        shutil.copy(image, args.out / "photos")
        return f"photos/{name}.jpg"

    html = html.replace("<!--HERO-->", picture("hero"))
    for name, (camera, path) in samples.items():
        extra = "ISO 4000" if name == "7023" else "DNG"
        card = (f'<button class="sample" type="button" data-sample="{name}">'
                f'<img alt="" src="{picture(name)}"><span class="caption">{escape(camera)}'
                f'<span class="size">{extra} · {path.stat().st_size / 1e6:.1f} MB</span></span></button>')
        html = html.replace("<!--SAMPLES-->", card + "<!--SAMPLES-->")

    if args.out.suffix == ".html":
        def packed(name, kind, data):
            return f'<script id="{name}" type="{kind}">{data}</script>\n  '

        parts = packed("engine-wasm", "application/wasm", base64.b64encode(engine.read_bytes()).decode())
        parts += packed("mobile-wasm", "application/wasm", base64.b64encode(mobile.read_bytes()).decode())
        parts += packed("worker-js", "text/plain", (HERE / "worker.js").read_text(encoding="utf-8"))
        for name, (_, path) in samples.items():
            parts += packed(f"sample-{name}", "application/octet-stream", base64.b64encode(path.read_bytes()).decode())
        parts += "<script>" + script.replace("</script", "<\\/script") + "</script>"
        html = html.replace("<!--STYLE-->", f"<style>{style}</style>").replace("<!--SCRIPT-->", parts)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(html, encoding="utf-8")
        print(f"{args.out}: {len(html.encode()) / 1e6:.1f} MB")
        return

    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "samples").mkdir(exist_ok=True)
    html = html.replace("<!--STYLE-->", '<link rel="stylesheet" href="style.css">\n'
                        '  <link rel="manifest" href="manifest.webmanifest">\n'
                        '  <link rel="apple-touch-icon" href="icon-192.png">')
    html = html.replace("<!--SCRIPT-->", '<script src="app.js"></script>')
    (args.out / "index.html").write_text(html, encoding="utf-8")
    (args.out / "app.js").write_text(script, encoding="utf-8")
    (args.out / "style.css").write_text(style, encoding="utf-8")
    shutil.copy(HERE / "worker.js", args.out)
    shutil.copy(engine, args.out / "engine.wasm")
    shutil.copy(mobile, args.out / "mobile.wasm")
    for _, path in samples.values():
        shutil.copy(path, args.out / "samples")
    offline_site(args.out, samples)
    print(args.out)


if __name__ == "__main__":
    main()
