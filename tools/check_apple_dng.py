"""Smoke-test public DNG outputs with ImageIO and Core Image on macOS."""
import argparse
import json
from pathlib import Path
import platform
import shutil
import struct
import subprocess
import tempfile

from make_dngs import sha


def run(args, timeout=30):
    try:
        p = subprocess.run(args, capture_output=True, text=True, errors="replace", timeout=timeout)
        return {"rc": p.returncode, "log": (p.stdout + p.stderr)[-2500:]}
    except (OSError, subprocess.TimeoutExpired) as e:
        return {"rc": -1, "log": str(e)}


def preview(path, exe):
    if path.exists():
        raise FileExistsError(path)
    row = run([*exe, path])
    if path.is_file():
        data = path.read_bytes()
        if data[:8] == b"\x89PNG\r\n\x1a\n" and len(data) > 40 and data[-8:-4] == b"IEND":
            w, h = struct.unpack(">II", data[16:24])
            if w and h:
                row.update(width=w, height=h, sha=sha(path))
    row["ok"] = row["rc"] == 0 and "sha" in row
    return row


def inspect(folder, out, ci):
    passed = True
    done = {}
    rows = list(map(json.loads, (folder / "manifest.jsonl").read_text().splitlines()))
    with (out / "apple.jsonl").open("x") as report:
        for src in rows:
            name = src["name"]
            entry = {"name": name, "status": src["status"]}
            if src["status"] not in ("source", "ok"):
                print(name, src.get("message", ""), flush=True)
                entry["skip"] = src["status"]
                passed = False
            else:
                path = folder / src["file"]
                digest = sha(path) if path.is_file() else None
                if not digest or digest != src["sha"]:
                    print(name, "checksum mismatch", flush=True)
                    passed = False
                    entry["error"] = "checksum mismatch"
                elif digest in done:
                    entry["same_as"] = done[digest]
                else:
                    done[digest] = name
                    entry["sha"] = digest
                    entry["sips"] = preview(out / (name + "-sips.png"), [
                        "/usr/bin/sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "orientation",
                        "-s", "format", "png", "-Z", "320", path, "--out"])
                    entry["raw"] = preview(out / (name + "-raw.png"), [ci, path]) if ci else {"ok": False}
                    print(name, "sips", entry["sips"]["ok"], "RAW", entry["raw"]["ok"], flush=True)
                    passed &= entry["sips"]["ok"] and entry["raw"]["ok"]
            print(json.dumps(entry), file=report, flush=True)
    return passed and bool(done)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    for file in ("ORIGIN.txt", "manifest.jsonl"):
        shutil.copyfile(args.input / file, args.out / file)
    with tempfile.TemporaryDirectory() as temp:
        ci = Path(temp) / "open_dng"
        swift = Path(__file__).with_name("open_dng.swift")
        build = run(["xcrun", "swiftc", swift, "-o", ci], timeout=90)
        info = {"system": platform.platform(), "sips": run(["/usr/bin/sips", "--version"]), "swift": build}
        (args.out / "system.json").write_text(json.dumps(info, indent=2))
        print(info, flush=True)
        if not inspect(args.input, args.out, ci if build["rc"] == 0 else None):
            raise SystemExit(1)


if __name__ == "__main__":
    main()
