#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Build the studio: one offline HTML file, or a folder for a web server."""
import argparse
import base64
import pathlib
import re
import shutil
import subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
HERE = ROOT / "studio"
SAMPLES = {"7280": ROOT / "examples" / "7280.dng"}


def compile_package(target, package):
    subprocess.run(["moon", "build", "--release", "--target", target, package], cwd=ROOT, check=True)
    name = package.rsplit("/", 1)[1]
    suffix = "js" if target == "js" else "wasm"
    return ROOT / "_build" / target / "release" / "build" / package / f"{name}.{suffix}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=pathlib.Path, help="an .html file, or a folder for a web server")
    parser.add_argument("--no-samples", action="store_true", help="leave out the sample photographs")
    args = parser.parse_args()
    engine = compile_package("wasm-gc", "studio/engine")
    script = compile_package("js", "studio/app").read_text()
    version = re.search(r'^version\s*=\s*"([^"]+)"', (ROOT / "moon.mod").read_text(), re.M)[1]
    html = (HERE / "index.html").read_text().replace("<!--VERSION-->", version)
    style = (HERE / "style.css").read_text()
    samples = {} if args.no_samples else SAMPLES
    for name, path in samples.items():
        image = HERE / "photos" / f"{name}.jpg"
        if args.out.suffix == ".html":
            src = "data:image/jpeg;base64," + base64.b64encode(image.read_bytes()).decode()
        else:
            (args.out / "photos").mkdir(parents=True, exist_ok=True)
            shutil.copy(image, args.out / "photos")
            src = f"photos/{name}.jpg"
        card = (f'<button class="sample" type="button" data-sample="{name}">'
                f'<img alt="" src="{src}"><span class="caption">Sigma fp'
                f'<span class="size">DNG · {path.stat().st_size / 1e6:.1f} MB</span></span></button>')
        html = html.replace("<!--SAMPLES-->", card + "<!--SAMPLES-->")

    if args.out.suffix == ".html":
        def packed(name, kind, data):
            return f'<script id="{name}" type="{kind}">{data}</script>\n  '

        parts = packed("engine-wasm", "application/wasm", base64.b64encode(engine.read_bytes()).decode())
        parts += packed("worker-js", "text/plain", (HERE / "worker.js").read_text())
        for name, path in samples.items():
            parts += packed(f"sample-{name}", "application/octet-stream", base64.b64encode(path.read_bytes()).decode())
        parts += "<script>" + script.replace("</script", "<\\/script") + "</script>"
        html = html.replace("<!--STYLE-->", f"<style>{style}</style>").replace("<!--SCRIPT-->", parts)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(html)
        print(f"{args.out}: {len(html.encode()) / 1e6:.1f} MB")
        return

    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "samples").mkdir(exist_ok=True)
    html = html.replace("<!--STYLE-->", '<link rel="stylesheet" href="style.css">')
    html = html.replace("<!--SCRIPT-->", '<script src="app.js"></script>')
    (args.out / "index.html").write_text(html)
    (args.out / "app.js").write_text(script)
    shutil.copy(HERE / "style.css", args.out)
    shutil.copy(HERE / "worker.js", args.out)
    shutil.copy(engine, args.out / "engine.wasm")
    for path in samples.values():
        shutil.copy(path, args.out / "samples")
    print(args.out)


if __name__ == "__main__":
    main()
