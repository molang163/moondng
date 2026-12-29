"""Push-only release rehearsal. The command strings come from each candidate README."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import zipfile

ROOT = Path.cwd()
REV = os.environ["CANDIDATE"]
TMP = Path(os.environ["RUNNER_TEMP"]) / "fresh"
REPORT = ROOT / "evidence"
BIN = Path.home() / ".moon/bin"
OS = os.environ["RUNNER_OS"]
SHELL = {"Linux": "bash", "macOS": "zsh", "Windows": "pwsh"}[OS]
if os.environ.get("TRIAL") == "PS51":
    assert OS == "Windows"
    SHELL = "powershell.exe"
DIRECTORY = ROOT / ".github/moondng.zip.dir"
PIN = "bbef998daded9965e98610f1f14e141e44aa272424f65c589ae253d3ec380d01"
DOCS = {"en": "README.md", "zh": "README.zh-CN.md"}
TABLE = ["look.json", "adjusted.jpg", "out/7280.jpg", "hdr.jpg", "night.dng",
         "edited.dng", "small.dng", "profile.png", "photo.raw", None]
CLI = ["photo.jpg", *TABLE[1:-1], "edited.raw", "camera.dcp", "look.jpg"]
PICTURES = {".jpg", ".png", ".raw", ".dng", ".dcp"}


def sha(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def record(name, data):
    with (REPORT / name).open("a", encoding="utf-8") as file:
        print(json.dumps(data, ensure_ascii=False), file=file)


def upgrade(cwd, argv):
    # moon upgrade reads a confirmation from the controlling terminal, even on latest.
    if OS == "Windows":
        from winpty import PtyProcess as Terminal
    else:
        from ptyprocess import PtyProcessUnicode as Terminal
    process = Terminal.spawn(argv, cwd=str(cwd), dimensions=(40, 200))
    log, answered = "", False
    while True:
        try:
            log += process.read()
        except EOFError:
            break
        if not answered and "Continue?" in log:
            process.write("y\r")
            answered = True
    code = process.wait()
    assert code is not None, log[-1000:]
    return subprocess.CompletedProcess(argv, code, log.encode())


def run(cwd, cmd, *outputs, source="setup", replaces=None, shell=SHELL):
    print(f"{cwd} $ {cmd}", flush=True)
    if shell in ("pwsh", "powershell.exe"):
        argv = [shell, "-NoProfile", "-NonInteractive", "-Command",
                "$ErrorActionPreference = 'Stop'\n" + cmd +
                "\nif ($null -ne $LASTEXITCODE) { exit $LASTEXITCODE }"]
    else:
        argv = [shell, "-o", "pipefail", "-c", cmd]
    start = time.monotonic()
    if cmd == "moon upgrade":
        result = upgrade(cwd, argv)
    else:
        result = subprocess.run(argv, cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT)
    elapsed = round(time.monotonic() - start, 3)
    text = result.stdout.decode("utf-8", errors="replace")
    print(text[-1200:], flush=True)
    files = {}
    for output in outputs:
        if not output:
            continue
        path = cwd / output
        if path.is_file():
            files[str(output)] = {"bytes": path.stat().st_size, "sha256": sha(path)}
        elif path.is_dir():
            files[str(output)] = "directory"
        else:
            files[str(output)] = "MISSING"
    record("commands.jsonl", dict(system=OS, shell=shell, source=source, cwd=str(cwd),
                                  command=cmd, replaces=replaces, seconds=elapsed,
                                  exit=result.returncode, files=files, log=text))
    result.check_returncode()
    assert "MISSING" not in files.values(), (cmd, files)
    return text


def install(nightly=False):
    assert not shutil.which("moon") and not shutil.which("moondng") and not BIN.exists()
    if OS == "Windows":
        cmd = "irm https://cli.moonbitlang.com/install/powershell.ps1 | iex"
    else:
        cmd = "curl -fsSL https://cli.moonbitlang.com/install/unix.sh | bash"
        if nightly:
            cmd += " -s -- nightly"
    run(TMP, cmd, BIN, shell="pwsh" if os.environ.get("BOOTSTRAP_PWSH") else SHELL)
    os.environ["PATH"] = str(BIN) + os.pathsep + os.environ["PATH"]
    assert Path(shutil.which("moon")).parent == BIN


def products(folder, label, names):
    from PIL import Image
    for name in names:
        path = folder / name
        assert path.suffix in PICTURES and path.stat().st_size > 0, path
        digest = sha(path)
        copy = REPORT / "media" / digest
        if not copy.exists():
            shutil.copyfile(path, copy)
        info = dict(label=label, name=name, sha256=digest, bytes=path.stat().st_size)
        if path.suffix in (".jpg", ".png"):
            with Image.open(path) as img:
                img.load()
                assert img.format in (("PNG",) if path.suffix == ".png" else ("JPEG", "MPO"))
                size = {"out/7280.jpg": (1600, 900), "profile.png": (1904, 1064),
                        "look.jpg": (1904, 1064)}.get(name, (1920, 1080))
                assert img.size == size, (path, img.size)
                assert max(b - a for a, b in img.convert("RGB").getextrema()) > 20
                info["dimensions"] = img.size
            if name == "photo.png":
                assert path.read_bytes()[24] == 16
            if name == "hdr.jpg":
                data = path.read_bytes()
                assert b"hdr-gain-map" in data and b"MPF\0" in data
        record("products.jsonl", info)


def cli(demo, doc, first, lang, mode):
    label = lang + "/" + mode
    prefix = "moondng"
    if mode == "wasm":
        prefix = re.search(r"`(moon run \.\./moondng/cmd/moondng .*? --)`", doc)[1]
    commands = re.findall(r"^\| .+?\| `(moondng [^`]+)` \|", doc, re.M)
    assert len(commands) == len(TABLE)
    run(demo, first.replace("moondng", prefix, 1), "photo.jpg", source=label)
    recipes = re.search(r"`(cp [^`]+\*\.json \.)`", doc)[1]
    run(demo, recipes, "edits.json", "light.moondng.json", source=label)
    shutil.copyfile(TMP / "2649.dng", demo / "camera.dng")
    run(demo, f"{prefix} export-profile camera.dng camera.dcp", "camera.dcp")
    for letter in "abc":
        shutil.copyfile(demo / "photo.dng", demo / f"{letter}.dng")
    for cmd, out in zip(commands, TABLE):
        run(demo, cmd.replace("moondng", prefix, 1), out, source=label)
    look = json.loads((demo / "look.json").read_bytes())
    assert isinstance(look, dict) and look
    # Verify that a saved camera look is actually usable, including the UTF-16LE
    # file produced by Windows PowerShell 5.1's native output redirection.
    run(demo, f"{prefix} develop camera.dng look.jpg --recipe look.json", "look.jpg")
    if SHELL == "powershell.exe":
        assert (demo / "look.json").read_bytes().startswith(b"\xff\xfe")
    if SHELL == "pwsh":
        legacy = "powershell.exe"
        version = run(demo, "$PSVersionTable.PSVersion.ToString()", shell=legacy)
        assert version.strip().startswith("5.1."), version
        saved = demo / "look.json"
        saved.rename(demo / "look-pwsh.json")
        run(demo, commands[0].replace("moondng", prefix, 1), "look.json", shell=legacy)
        raw = saved.read_bytes()
        assert raw.startswith(b"\xff\xfe") and json.loads(raw) == look
        run(demo, f"{prefix} develop camera.dng look-51.jpg --recipe look.json", "look-51.jpg",
            shell=legacy)
        assert (demo / "look-51.jpg").read_bytes() == (demo / "look.jpg").read_bytes()
    for dng in ("night.dng", "edited.dng", "small.dng"):
        checked = json.loads(run(demo, f"{prefix} check {dng}"))
        assert not checked["issues"] and checked["image_digest"]["status"] == "match", checked
    run(demo, f"{prefix} recipe edited.dng > embedded.json", "embedded.json")
    embedded = json.loads((demo / "embedded.json").read_bytes())["edits"]
    for key, value in json.loads((demo / "edits.json").read_bytes()).items():
        assert embedded[key] == value, (key, value, embedded[key])
    run(demo, f"{prefix} raw edited.dng edited.raw", "edited.raw")
    assert (demo / "photo.raw").read_bytes() == (demo / "edited.raw").read_bytes()
    products(demo, label, CLI)


def unpack(work, archive, lang):
    # Only the central directory of the pinned ZIP travels in Git. Put the
    # unmodified local records from moon package in that order, then require
    # the entire ZIP, including permissions and offsets, to match the pin.
    raw = archive.read_bytes()
    with zipfile.ZipFile(DIRECTORY) as index, zipfile.ZipFile(archive) as built:
        names = index.namelist()
        assert sorted(names) == sorted(built.namelist())
        entries = sorted(built.infolist(), key=lambda e: e.header_offset)
        ends = [e.header_offset for e in entries[1:]] + [built.start_dir]
        blocks = {e.filename: raw[e.header_offset:end] for e, end in zip(entries, ends)}
    package = work / "moondng.zip"
    package.write_bytes(b"".join(blocks[n] for n in names) + DIRECTORY.read_bytes())
    assert sha(package) == PIN, "Unexpected rehearsal ZIP"
    with zipfile.ZipFile(package) as z:
        z.extractall(work / "package")
    record("package.jsonl", dict(lang=lang, sha256=sha(package), entries=len(names),
                                 local_sha256=sha(archive), revision=REV, shell=SHELL))


def readme(lang, filename):
    work = TMP / lang
    work.mkdir()
    src, demo = work / "moondng", work / "rawdemo"
    doc = subprocess.check_output(["git", "show", f"{REV}:{filename}"]).decode("utf-8")
    clone, library, example, native = [s.strip().splitlines() for s in
                                       re.findall(r"```sh\n(.+?)```", doc, re.S)]
    assert list(map(len, (clone, library, example, native))) == [4, 5, 1, 2]
    inline = re.findall(r"`(moon version --all|moon upgrade|python3 studio/build.py [^`]+)`", doc)
    version, upgrade, studio = inline
    run(work, version, source=lang)
    run(work, upgrade, source=lang)
    run(work, "moon version --all")
    run(work, clone[0], "moondng", source=lang)
    run(work, clone[1], source=lang)
    run(src, f"git checkout --detach {REV}")
    assert run(src, "git rev-parse HEAD").strip() == REV
    assert (src / filename).read_text(encoding="utf-8") == doc
    run(src, clone[2], source=lang)
    run(src, clone[3], "_build/fp.png", source=lang)
    products(src / "_build", lang, ["fp.png"])
    run(src, studio, "_build/moondng.html", source=lang)
    page = (src / "_build/moondng.html").read_text(encoding="utf-8")
    assert all(f'id="{part}"' in page for part in ("engine-wasm", "mobile-wasm", "sample-7280"))
    pkg_version = re.search(r'^version\s*=\s*"([^"]+)"', (src / "moon.mod").read_text(), re.M)[1]
    archive = src / f"_build/publish/molang163-moondng-{pkg_version}.zip"
    run(src, "moon package", archive)
    run(src, library[0], source=lang)
    run(work, library[1], "rawdemo/moon.mod", source=lang)
    run(work, library[2], source=lang)
    unpack(work, archive, lang)
    assert (work / "package/moon.mod").read_bytes() == (src / "moon.mod").read_bytes()
    assert library[3] == "moon add molang163/moondng"
    run(work, "moon work init package rawdemo", "moon.work", source=lang, replaces=library[3])
    with (demo / "moon.mod").open("a", encoding="utf-8") as f:
        f.write('\nimport {\n  "molang163/moondng@' + pkg_version + '",\n}\n')
    tree = run(demo, "moon tree").replace("\\", "/")
    assert f"molang163/moondng@{pkg_version} (local " in tree and "/package)" in tree
    run(demo, library[4], "photo.dng", source=lang)
    blocks = re.findall(r"```moonbit\n(.+?)```", doc, re.S)
    assert len(blocks) == 2
    for name, code in zip(("moon.pkg", "main.mbt"), blocks):
        (demo / "cmd/main" / name).write_text(code, encoding="utf-8")
    run(demo, example[0], "photo.png", source=lang)
    products(demo, lang, ["photo.png"])
    assert native[0] == "moon install molang163/moondng/cmd/moondng"
    binary = BIN / ("moondng.exe" if OS == "Windows" else "moondng")
    assert not binary.exists()
    run(demo, "moon install ../package/cmd/moondng", binary, source=lang, replaces=native[0])
    assert Path(shutil.which("moondng")) == binary
    cli(demo, doc, native[1], lang, "native")
    # Keep the original relative paths but use an empty output folder for the alternative.
    demo.rename(work / "native")
    demo.mkdir()
    shutil.copyfile(work / "native/photo.dng", demo / "photo.dng")
    os.environ["MOON_WORK"] = "off"
    cli(demo, doc, native[1], lang, "wasm")
    del os.environ["MOON_WORK"]
    if lang == "en":
        binary.unlink()


def compare(systems=("Linux", "Windows", "macOS")):
    expected = {(lang, name) for lang in DOCS for name in ("fp.png", "photo.png")}
    expected.update((f"{lang}/{mode}", name) for lang in DOCS for mode in ("native", "wasm") for name in CLI)
    baseline = {}
    failures = []
    for system in systems:
        folder = ROOT / "runs" / system
        lines = (folder / "products.jsonl").read_text(encoding="utf-8").splitlines()
        seen = set()
        for line in lines:
            obj = json.loads(line)
            name, label = obj["name"], obj["label"]
            file = folder / "media" / obj["sha256"]
            assert sha(file) == obj["sha256"] and file.stat().st_size == obj["bytes"]
            seen.add((label, name))
            original = baseline.setdefault(name, file)
            if file.read_bytes() != original.read_bytes():
                failures.append((system, label, name, original.name, file.name))
        assert seen == expected and len(lines) == len(expected), (system, expected ^ seen)
        print(system, len(lines), "outputs checked")
    for name, path in baseline.items():
        print(name, path.stat().st_size, path.name)
    assert not failures, failures
    print("Byte-for-byte match across operating systems, languages and both CLI modes.")


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    assert __debug__
    if sys.argv[1] == "compare":
        compare(sys.argv[2:] or ("Linux", "Windows", "macOS"))
        sys.exit()
    TMP.mkdir()
    (REPORT / "media").mkdir(parents=True)
    if OS == "Windows":
        version = run(ROOT, "$PSVersionTable.PSVersion.ToString()")
        assert version.strip().startswith("5.1." if SHELL == "powershell.exe" else "7."), version
    install(sys.argv[1] == "nightly")
    if sys.argv[1] == "nightly":
        run(ROOT, "moon version --all")
        run(ROOT, "moon update")
        for check in ("moon check --target all --deny-warn", "moon test --target all",
                      "moon test --target all --release"):
            run(ROOT, check)
    else:
        terminal = "pywinpty" if OS == "Windows" else "ptyprocess"
        run(ROOT, f'python3 -m pip install --target "{TMP / "checks"}" Pillow {terminal}')
        sys.path.insert(0, str(TMP / "checks"))
        photos = TMP.parent / "photos"
        if photos.is_dir():
            shutil.copyfile(photos / "2649.dng", TMP / "2649.dng")
        run(ROOT, f'python3 tools/verify_raw.py --cache "{TMP}" --fetch-only --sample 2649', TMP / "2649.dng")
        for lang, filename in DOCS.items():
            readme(lang, filename)
