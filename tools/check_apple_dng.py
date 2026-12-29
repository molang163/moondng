"""One macOS run. Compare the system preview path with forced RAW development.
Only CC0 and attributed HDR+ previews and text reports go in the artifact.
"""
import argparse
import gzip
import hashlib
import json
from pathlib import Path
import platform
import shutil
import statistics
import struct
import subprocess
import tempfile
import zipfile

from make_dngs import sha
import variants

ROOT = Path(__file__).resolve().parent
EXTERNAL = {
    "converter_mosaic": ("https://github.com/user-attachments/files/16247692/samples.zip",
                         "940193c48e67437f257971ef9b61045aa2c2573c6aeec84365de3ca0eeafc5e5"),
    "iphone17": ("https://github.com/user-attachments/files/24165697/IMG_0104.DNG.gz",
                 "550bc1cb2e4bc5ff85c287b6387f6639bbf8cd497471010d10e17ea7a249f581"),
}
REWRITES = [("bracket_sdk", "bracket", []), ("7280_sdk", "7280_source", []),
            ("5961_sdk_lossy", "5961_source", ["-lossyMosaicJXL"]),
            ("4264_sdk_proxy", "4264_source", ["-proxy", "65535"])]


def run(args, timeout=45):
    try:
        p = subprocess.run(args, capture_output=True, text=True, errors="replace", timeout=timeout)
        return {"rc": p.returncode, "log": (p.stdout + p.stderr)[-2500:]}
    except (OSError, subprocess.TimeoutExpired) as e:
        return {"rc": -1, "log": str(e)}


def public_sample(name, work):
    url, digest = EXTERNAL[name]
    packed = work / (name + ".download")
    src = work / (name + ".dng")
    subprocess.run(["curl", "-fsSL", "--retry", "2", "--connect-timeout", "10",
                    "--max-time", "60", url, "-o", packed], check=True, timeout=135)
    if url.endswith(".zip"):
        with zipfile.ZipFile(packed) as z:
            for entry in z.infolist():
                if entry.filename.lower().endswith(".dng") and entry.file_size < 100_000_000:
                    data = z.read(entry)
                    if hashlib.sha256(data).hexdigest() == digest:
                        src.write_bytes(data)
                        break
    else:
        with gzip.open(packed) as f, src.open("xb") as out:
            shutil.copyfileobj(f, out)
    if not src.is_file() or sha(src) != digest:
        raise ValueError(f"wrong control SHA-256: {name}")
    return src


def linear(v):
    x = v / 255.
    return x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4


def summary(data, width, height):
    if len(data) != width * height * 4 or not data:
        raise ValueError("invalid pixel count")
    planes = [data[i::4] for i in range(3)]
    lut = [linear(v) for v in range(256)]
    y = [.2126 * lut[r] + .7152 * lut[g] + .0722 * lut[b] for r, g, b in zip(*planes)]
    mean = [sum(p)/len(p) for p in planes]
    difference = [max(p)-min(p) for p in planes]
    return dict(rgba_sha=hashlib.sha256(data).hexdigest(), rgb_mean=mean,
                spread=difference, alpha=[min(data[3::4]), max(data[3::4])],
                linear_mean=sum(y)/len(y), linear_median=statistics.median(y),
                black=max(mean)==0, nonflat=max(difference)>0)


def preview(path, cmd, pixels, scratch, timeout=45):
    if path.exists():
        raise FileExistsError(path)
    row = run(cmd, timeout)
    row["ok"] = False
    if row["rc"] or not path.is_file():
        return row
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n" or len(data) < 40 or data[-8:-4] != b"IEND":
        row["error"] = "no complete PNG"
        return row
    w, h = struct.unpack(">II", data[16:24])
    row.update(width=w, height=h, sha=sha(path))
    if not w or not h or max(w, h) > 1024:
        row["error"] = "unexpected dimensions"
        return row
    dst = scratch / (path.stem + ".rgba")
    read = run([pixels, path, dst])
    if not read["rc"] and dst.is_file():
        row.update(summary(dst.read_bytes(), w, h))
        dst.unlink()
    else:
        row["pixel_error"] = read
    row["ok"] = bool(row.get("nonflat"))
    return row


def validated(folder, src):
    path = folder / src["file"]
    if not path.is_file() or path.stat().st_size != src["size"] or sha(path) != src["sha"]:
        raise ValueError("input checksum mismatch: " + src["name"])
    return path


def inspect(folder, out, work, report, build, system):
    issues = []
    rows = {r["name"]: r for r in map(json.loads, (folder / "manifest.jsonl").read_text().splitlines())}
    inputs = {}
    ci, pixels = work / "open_dng", work / "png_pixels"

    def emit(row):
        print(json.dumps(row), file=report, flush=True)
        if row.get("error"):
            print(row["name"], row["error"], flush=True)
            issues.append(row["name"])

    def test(name, path, status, private=False, **details):
        dest = work if private else out
        row = dict(name=name, status=status, sha=sha(path), size=path.stat().st_size,
                   saved=not private, **details)
        row["properties"] = run(["/usr/bin/sips", "-g", "pixelWidth", "-g", "pixelHeight",
                                 "-g", "orientation", path])
        sips = dest / (name + "-sips.png")
        row["sips"] = preview(sips, ["/usr/bin/sips", "-s", "format", "png",
                                     "-Z", "320", path, "--out", sips], pixels, work)
        raw = dest / (name + "-raw.png")
        row["raw"] = preview(raw, [ci, path, raw], pixels, work)
        if not row["raw"]["ok"]:
            alt = dest / (name + "-default.png")
            row["default"] = preview(alt, [ci, path, alt, "default"], pixels, work)
        print(name, "sips", row["sips"]["ok"], "RAW", row["raw"]["ok"],
              "linear", row["raw"].get("linear_mean"), row["raw"]["log"][-90:].strip(), flush=True)
        for key in ("sips", "raw"):
            if not row[key]["ok"]:
                issues.append(name + "/" + key)
        if row["properties"]["rc"]:
            issues.append(name + "/properties")
        emit(row)
        return row

    # Validate the product files before they may be used as input for any variants.
    for name, src in rows.items():
        if src["status"] not in ("ok", "source"):
            emit(dict(name=name, error=src.get("message") or src["status"]))
            continue
        try:
            inputs[name] = validated(folder, src)
        except (ValueError, OSError) as e:
            emit(dict(name=name, error=str(e)))

    # Keep the first three opens of each original consecutive. No warm-up cases.
    done = {}
    for name in ("5961_source", "7280_source"):
        if name not in inputs:
            issues.append(name + "/missing")
            continue
        runs = [test(name+suffix, inputs[name], "source") for suffix in ("", "_r2", "_r3")]
        done[rows[name]["sha"]] = name
        for key in ("raw", "sips"):
            digests = [r[key].get("rgba_sha") for r in runs]
            if None in digests or len(set(digests)) != 1:
                issues.append(name + "/" + key + "/unstable")
            print("repeat", name, key, digests, flush=True)
    for name, path in inputs.items():
        src = rows[name]
        digest = src["sha"]
        if digest in done:
            if done[digest] != name:
                emit(dict(name=name, same_as=done[digest], sha=digest, status=src["status"]))
            continue
        done[digest] = name
        test(name, path, src["status"])

    for label, group, keys in (("7280", variants.sigma, ("7280_source", "7280_auto")),
                               ("5961", variants.pixel, ("5961_lossy",)),
                               ("bracket", variants.floating, ("bracket_plain",))):
        try:
            sources = {k: rows[k]["sha"] for k in keys if k in inputs}
            if len(sources) != len(keys):
                raise ValueError("missing validated input")
            for path in variants.generate(folder, work, label, group):
                kind = "diagnostic" if "_diagnostic_" in path.stem else "variant"
                test(path.stem, path, kind, sources=sources)
                path.unlink()
        except Exception as e:
            emit(dict(name=label+"_variants", error=repr(e)))

    # These controls and all images made from them stay in TemporaryDirectory.
    for name in EXTERNAL:
        try:
            path = public_sample(name, work)
            test(name, path, "external", private=True, url=EXTERNAL[name][0])
        except Exception as e:
            emit(dict(name=name, error=repr(e)))

    try:
        system["sdk_rc"] = build.wait(timeout=480)
    except subprocess.TimeoutExpired:
        build.kill()
        system["sdk_rc"] = build.wait()
    sdk = work / "dng_validate"
    if system["sdk_rc"] or not sdk.is_file():
        emit(dict(name="sdk", error="build failed, see compile.log"))
    else:
        system["sdk_sha"] = sha(sdk)
        for name, key, flags in REWRITES:
            if key not in inputs:
                emit(dict(name=name, error="missing original"))
                continue
            path = work / (name + ".dng")
            result = run([sdk, *flags, "-dng", path, inputs[key]], timeout=165)
            if result["rc"] or not path.is_file():
                emit(dict(name=name, error="SDK rewrite failed", sdk=result))
                continue
            test(name, path, "sdk", private=True, origin=rows[key]["sha"], sdk=result, flags=flags)
    return issues


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        raise FileExistsError("use a fresh output directory")
    for file in ("ORIGIN.txt", "manifest.jsonl"):
        shutil.copyfile(args.input / file, out / file)
    with tempfile.TemporaryDirectory() as temp, (out / "compile.log").open("x") as log:
        work = Path(temp)
        build = subprocess.Popen(["bash", ROOT / "build_validate.sh"], cwd=work,
                                 stdout=log, stderr=subprocess.STDOUT)
        system = {"system": platform.platform(), "sips": run(["/usr/bin/sips", "--version"])}
        for name in ("open_dng", "png_pixels"):
            system[name] = run(["xcrun", "swiftc", ROOT / (name + ".swift"), "-o", work / name], 100)
        (out / "system.json").write_text(json.dumps(system, indent=2))
        print(system, flush=True)
        try:
            with (out / "apple.jsonl").open("x") as report:
                issues = inspect(args.input.resolve(), out, work, report, build, system)
        finally:
            if build.poll() is None:
                build.kill()
                build.wait()
        system["issues"] = issues
        (out / "system.json").write_text(json.dumps(system, indent=2))
        print("Incompatible previews or missing checks:", issues, flush=True)
        if issues:
            raise SystemExit(1)


if __name__ == "__main__":
    main()
