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
    args = parser.parse_args()
    example = ""
    if args.sample_cache:
        sample = next(s for s in read_samples() if s["id"] == "5098")
        path = sample_file(sample, args.sample_cache, False)
        example = b64encode(path.read_bytes()).decode("ascii")
    subprocess.run(["moon", "build", "web", "--release", "--target", "wasm-gc"], cwd=ROOT, check=True)
    binary = (BUILD / "wasm-gc/release/build/web/web.wasm").read_bytes()
    # A classic blob worker also runs directly from file:// origins.
    engine = source(WEB / "engine.mjs").replace("export function createEngine", "function createEngine")
    worker = (f'const wasmBase64 = "{b64encode(binary).decode("ascii")}";\n'
              + engine + "\n" + source(WEB / "worker.mjs"))
    home = Path(os.environ.get("MOON_HOME", Path.home() / ".moon"))
    notices = (source(ROOT / "NOTICE") + "\n" + source(ROOT / "LICENSE") +
               "\nMoonBit core (Apache-2.0)\n" + source(home / "lib/core/NOTICE"))
    html = (source(WEB / "index.html").replace("/*CSS*/", source(WEB / "style.css"))
            .replace("/*APP*/", source(WEB / "app.js")).replace("/*WORKER*/", worker)
            .replace("<!--NOTICES-->", escape(notices)).replace("<!--SAMPLE-->", example))
    dest = BUILD / ("moondng-example.html" if example else "moondng.html")
    dest.write_text(html, encoding="utf-8")
    print(dest.as_uri())


if __name__ == "__main__":
    main()
