"""macOS only. Take two readings in sequence, and use the second for comparison."""
import json
from pathlib import Path
import platform
import shutil
import sys
import tempfile

from check_apple_dng import ROOT, preview, public_sample, run, sha, validated
from make_apple_controls import HEAD, ORDER, PINNED
import variants


def pixel(folder):
    yield from variants.pixel(folder)
    original = (folder / "5961_lossy.dng").read_bytes()
    data = bytearray(original)
    fields = variants.tags(data)
    for tag in (50706, 50707):
        if fields[tag][8:] != bytes((1, 7, 1, 0)):
            raise ValueError("expected version 1.7.1.0")
        fields[tag] = fields[tag][:8] + bytes((1, 7, 0, 0))
    variants.patch(data, fields)
    yield "version_1700", data
    data = bytearray(original)
    offset = variants.num(variants.tags(data)[330])
    fields = variants.tags(data, offset)
    del fields[52553]
    variants.patch(data, fields, offset)
    yield "no_distance", data


def inputs(folder):
    if (folder / "ORIGIN.txt").read_text().splitlines()[0] != HEAD:
        raise ValueError("wrong engine version")
    rows = list(map(json.loads, (folder / "manifest.jsonl").read_text().splitlines()))
    if [row["name"] for row in rows] != list(ORDER):
        raise ValueError("missing or unexpected control")
    paths = {}
    for row in rows:
        name = row["name"]
        if row["file"] != name + ".dng" or name in PINNED and row["sha"] != PINNED[name]:
            raise ValueError("wrong DNG for " + name)
        paths[name] = validated(folder, row)
    return paths


def main(folder, out):
    paths = inputs(folder)
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        raise FileExistsError("use an empty report folder")
    for file in ("manifest.jsonl", "ORIGIN.txt"):
        shutil.copyfile(folder / file, out / file)
    issues = []
    system = dict(system=platform.platform(), sips=run(["/usr/bin/sips", "--version"]), issues=issues)
    with tempfile.TemporaryDirectory() as tmp, (out / "apple.jsonl").open("x") as report:
        work = Path(tmp)
        for tool in ("open_dng", "png_pixels"):
            result = run(["xcrun", "swiftc", ROOT / (tool + ".swift"), "-o", work / tool], 100)
            system[tool] = result
            (out / "system.json").write_text(json.dumps(system, indent=2))
            if result["rc"]:
                raise RuntimeError(result["log"])

        def twice(path, kind):
            name, digest = path.stem, sha(path)
            external = kind == "external"
            save = kind not in ("external", "sdk")
            dest = out if save else work
            for n in (1, 2):
                label = name if n == 1 else name + "_r2"
                row = dict(name=label, status=kind, reading=n, sha=digest,
                           size=path.stat().st_size, saved=save)
                row["properties"] = run(["/usr/bin/sips", "-g", "pixelWidth", "-g", "pixelHeight",
                                         "-g", "orientation", path])
                png = dest / (label + "-sips.png")
                row["sips"] = preview(png, ["/usr/bin/sips", "-s", "format", "png", "-Z", "320",
                                            path, "--out", png], work / "png_pixels", work)
                for method in ("raw", "default"):
                    if method == "default" and row["raw"]["ok"] and not external:
                        break
                    png = dest / (label + "-" + method + ".png")
                    cmd = [work / "open_dng", path, png]
                    if method == "default":
                        cmd.append("default")
                    row[method] = preview(png, cmd, work / "png_pixels", work, 150 if external else 45)
                print(json.dumps(row), file=report, flush=True)
                print(label, *[(k, row[k]["rc"], row[k].get("linear_mean"))
                               for k in ("sips", "raw", "default") if k in row], flush=True)
                if n == 2:
                    if row["properties"]["rc"]:
                        issues.append(name + "/properties")
                    for k in ("sips", "raw", "default"):
                        if k in row and not row[k]["ok"]:
                            issues.append(name + "/" + k)

        for name, path in paths.items():
            twice(path, "sdk" if "_sdk" in name else "source" if name.endswith("_source") else "ok")
        for path in variants.generate(folder, work, "5961", pixel):
            twice(path, "diagnostic" if "_diagnostic_" in path.stem else "variant")
            path.unlink()
        try:
            twice(public_sample("converter_mosaic", work), "external")
        except Exception as e:
            print(json.dumps(dict(name="converter_mosaic", error=str(e))), file=report, flush=True)
            issues.append("converter_mosaic/missing")
        (out / "system.json").write_text(json.dumps(system, indent=2))
    print("Missing or incompatible second reads:", issues, flush=True)
    if issues:
        raise SystemExit(1)


if __name__ == "__main__":
    main(*(Path(arg).resolve() for arg in sys.argv[1:]))
