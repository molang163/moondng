#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Package locally, then build both examples with no source checkout in the workspace."""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile


HERE = Path(__file__).resolve().parent
TARGETS = {"native": "exe", "js": "js", "wasm": "wasm", "wasm-gc": "wasm"}


def moon(cwd, *args):
    env = os.environ.copy()
    env.pop("MOON_WORK", None)
    return subprocess.check_output(
        ["moon", *args], cwd=cwd, env=env, text=True
    ).strip()


def same_sources():
    # Duplicated on purpose while neither module is published.
    shared = [
        ("ljpeg", "ljpeg", ["ljpeg.mbt", "error.mbt", "ljpeg_test.mbt"]),
        ("ljpeg/internal/codec", "internal/ljpeg",
         ["decode.mbt", "encode.mbt", "huffman.mbt", "moon.pkg"]),
        ("jxl", "internal/jxl_encode", ["prefix.mbt"]),
    ]
    # The engine and the standalone decoder can land in either order.
    if (HERE.parent / "internal/jxl_modular").is_dir():
        units = ("adaptive_wbtest ans container decode distance entropy header huffman "
                 "limits_wbtest prediction reader squeeze transform tree weighted")
        shared.append(("jxl", "internal/jxl_modular", [f"{unit}.mbt" for unit in units.split()]))
    for dst, src, files in shared:
        for filename in files:
            if (HERE / dst / filename).read_bytes() != (HERE.parent / src / filename).read_bytes():
                raise ValueError(f"source differs from {src}/{filename} in {dst}")


def unpack(name, root):
    source = HERE / name
    build = root / f"build-{name}"
    moon(source, "package", "--frozen", "--target-dir", build)
    archive, = (build / "publish").glob("*.zip")
    dest = root / name
    with zipfile.ZipFile(archive) as z:
        files = set(z.namelist())
        required = {"moon.mod", "moon.pkg", "LICENSE", "NOTICE", "README.md",
                    "README.zh-CN.md", "example/main.mbt", "example/moon.pkg"}
        if not required <= files:
            raise ValueError(f"{name} archive missing {sorted(required - files)}")
        if any("_build" in Path(f).parts or ".mooncakes" in Path(f).parts for f in files):
            raise ValueError(f"{name} includes build or dependency caches")
        z.extractall(dest)
    print(f"{archive.name}: {archive.stat().st_size} bytes, {len(files)} files", flush=True)
    return dest


def check_consumer(name, root):
    codec = unpack(name, root)
    # Each README advertises the same standalone project. Compile its exact
    # MoonBit snippet. No shell code from the documentation is executed.
    app = root / "app"
    app.mkdir()
    snippets = []
    for doc in ("README.md", "README.zh-CN.md"):
        text = (codec / doc).read_text(encoding="utf-8")
        snippet, = re.findall(r"^```mbt\n(.*?)^```", text, re.M | re.S)
        manifest, = re.findall(r"cat > app/moon.mod <<'EOF'\n(.*?)^EOF$", text, re.M | re.S)
        snippets.append((snippet, manifest))
    code, manifest = snippets[0]
    example = (codec / "example/main.mbt").read_text(encoding="utf-8")
    if snippets[1] != snippets[0] or not example.endswith(code) or len(example.splitlines()) > 30:
        raise ValueError(f"{name}: README examples and example/main.mbt must match within 30 lines")
    (app / "moon.mod").write_text(manifest, encoding="utf-8")
    (app / "main.mbt").write_text(code, encoding="utf-8")
    shutil.copyfile(codec / "example/moon.pkg", app / "moon.pkg")
    moon(root, "work", "init", "app", name)
    graph = json.loads(moon(app, "tree", "--json"))
    modules = {m["name"]: m["source"] for m in graph["modules"]}
    if set(modules) != {"sample/app", f"molang163/{name}"} or any(
        src["kind"] != "local" or not Path(src["path"]).resolve().is_relative_to(root)
        for src in modules.values()
    ):
        raise ValueError(f"unexpected dependency: {modules}")
    print("workspace:", ", ".join(sorted(modules)))
    for target, ext in TARGETS.items():
        opts = ("--target", target, "--frozen", "-j", "1")
        tests = moon(codec, "test", ".", *opts)
        if not re.search(r"Total tests: [1-9]\d*, passed: [1-9]\d*, failed: 0", tests):
            raise ValueError(f"{name} {target}: no passing tests in {tests!r}")
        result = moon(app, "run", ".", "--release", *opts)
        if result != "true":
            raise ValueError(f"{name} {target}: {result!r}")
        artifact = root / "_build" / target / "release/build/sample/app" / f"app.{ext}"
        print(target, tests.splitlines()[-1], f"example: {result}, {artifact.stat().st_size} B", flush=True)


if __name__ == "__main__":
    same_sources()
    for module in ("ljpeg", "jxl"):
        with tempfile.TemporaryDirectory() as temp:
            check_consumer(module, Path(temp).resolve())
