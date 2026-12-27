#!/usr/bin/env python3
"""Build a standalone, offline burst merger. Open _build/burst.html directly."""
from base64 import b64encode
from html import escape
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def main():
    subprocess.run(["moon", "build", "examples/burst", "--target", "js", "--release", "-j", "1"],
                   cwd=ROOT, env={**os.environ, "MOON_WORK": "off"}, check=True)
    engine = (BUILD / "js/release/build/examples/burst/burst.js").read_bytes()
    home = Path(os.environ.get("MOON_HOME", Path.home() / ".moon"))
    notices = ((ROOT / "NOTICE").read_text(encoding="utf-8") + "\n"
               + (ROOT / "LICENSE").read_text(encoding="utf-8")
               + "\nMoonBit core (Apache-2.0)\n"
               + (home / "lib/core/NOTICE").read_text(encoding="utf-8"))
    page = (ROOT / "examples/burst/index.html").read_text(encoding="utf-8")
    dest = BUILD / "burst.html"
    dest.write_text(page.replace("/*ENGINE*/", b64encode(engine).decode("ascii"))
                    .replace("<!--NOTICES-->", escape(notices)), encoding="utf-8")
    print(dest.as_uri())


if __name__ == "__main__":
    main()
