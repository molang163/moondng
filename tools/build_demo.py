#!/usr/bin/env python3
"""Build one offline HTML file containing the Wasm-GC engine and the UI."""
import argparse
from base64 import b64encode
from html import escape
import os
from pathlib import Path
import subprocess

from verify_raw import read_samples, sample_file

ROOT = Path(__file__).resolve().parents[1]
WEB = ROOT / "web"
BUILD = ROOT / "_build"


def source(path):
    return path.read_text(encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sample-cache", type=Path,
                        help="embed checksum-verified raw.pixls.us #5098 (CC0) from this cache")
    parser.add_argument("--gallery", action="store_true",
                        help="with --sample-cache, embed four full DNGs instead of just #5098")
    args = parser.parse_args()
    if args.gallery and not args.sample_cache:
        parser.error("--gallery requires --sample-cache")
    photos = ["1043", "5098", "2671", "5961"]
    embed = photos if args.gallery else ["5098"] if args.sample_cache else []
    samples = {s["id"]: s for s in read_samples()}
    examples = []
    for key in embed:
        path = sample_file(samples[key], args.sample_cache, False)
        data = b64encode(path.read_bytes()).decode("ascii")
        examples.append(f'<script id="raw-{key}" type="application/octet-stream">{data}</script>')
    # A parent moon.work changes both the build root and the package path.
    subprocess.run(["moon", "build", "web", "--release", "--target", "wasm-gc"],
                   cwd=ROOT, env={**os.environ, "MOON_WORK": "off"}, check=True)
    binary = (BUILD / "wasm-gc/release/build/web/web.wasm").read_bytes()
    # A classic blob worker also runs directly from file:// origins.
    engine = source(WEB / "engine.mjs").replace("export function createEngine", "function createEngine")
    worker = (f'const wasmBase64 = "{b64encode(binary).decode("ascii")}";\n'
              + engine + "\n" + source(WEB / "worker.mjs"))
    home = Path(os.environ.get("MOON_HOME", Path.home() / ".moon"))
    notices = (source(ROOT / "NOTICE") + "\n" + source(ROOT / "LICENSE") +
               "\nMoonBit core (Apache-2.0)\n" + source(home / "lib/core/NOTICE"))
    html = (source(WEB / "index.html").replace("/*CSS*/", source(WEB / "style.css"))
            .replace("/*APP*/", source(WEB / "view.js") + "\n" + source(WEB / "app.js")).replace("/*WORKER*/", worker)
            .replace("<!--NOTICES-->", escape(notices)))
    for key in photos:
        image = (WEB / "photos" / f"{key}.jpg").read_bytes()
        html = html.replace(f"/*{key}*/", b64encode(image).decode("ascii"))
    html = html.replace("<!--SAMPLES-->", "\n".join(examples))
    suffix = "-gallery" if args.gallery else "-example" if examples else ""
    dest = BUILD / f"moondng{suffix}.html"
    dest.write_text(html, encoding="utf-8")
    print(dest.as_uri())


if __name__ == "__main__":
    main()
