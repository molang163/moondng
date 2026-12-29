"""Open the same DNG twice, including a forced RAW development on each pass."""
from pathlib import Path
import hashlib
import json
import math
import platform
import shutil
import statistics
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(args, timeout=45):
    try:
        p = subprocess.run(args, capture_output=True, text=True, errors="replace", timeout=timeout)
        return {"rc": p.returncode, "log": (p.stdout + p.stderr)[-2500:]}
    except (OSError, subprocess.TimeoutExpired) as e:
        return {"rc": -1, "log": str(e)}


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


def preview(path, cmd, pixels, scratch, timeout=90):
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


def main(folder, out):
    out.mkdir(parents=True,exist_ok=False)
    for file in ("manifest.jsonl", "ORIGIN.txt"):
        shutil.copyfile(folder / file, out / file)
    issues = []
    rows = list(map(json.loads, (folder/"manifest.jsonl").read_text().splitlines()))
    system = dict(system=platform.platform(), sips=run(["/usr/bin/sips", "--version"]), issues=issues)
    with tempfile.TemporaryDirectory() as tmp, (out / "apple.jsonl").open("x") as report:
        work = Path(tmp)
        for tool in ("open_dng", "png_pixels"):
            result = run(["xcrun", "swiftc", ROOT / (tool + ".swift"), "-o", work / tool], 100)
            system[tool] = result
            (out / "system.json").write_text(json.dumps(system, indent=2))
            if result["rc"]:
                raise RuntimeError(result["log"])
        references = {}
        for item in rows:
            name = item["name"]
            path = folder / (name + ".dng")
            if path.stat().st_size != item["size"] or sha(path)!=item["sha"]:
                raise ValueError("invalid input "+name)
            for n in (1,2):
                label = name if n == 1 else name + "_r2"
                row = dict(name=label, reading=n, sha=item["sha"], size=item["size"], saved=True)
                for method in ("raw","sips","default"):
                    if method == "default" and row["raw"]["ok"]:
                        break
                    png = out / (label+"-"+method+".png")
                    cmd = [work/"open_dng", path, png]
                    if method=="sips":
                        cmd = ["/usr/bin/sips", "-s", "format", "png", "-Z", "320", path, "--out", png]
                    if method=="default":
                        cmd.append("default")
                    row[method] = preview(png,cmd,work/"png_pixels",work)
                if n==1:
                    for method in ("raw","sips"):
                        if not row[method]["ok"]:
                            issues.append(label+"/first/"+method)
                if n==2:
                    ref = name.split("_")[0]
                    if name.endswith("_source"):
                        references[ref] = row
                    for method in ("raw","sips"):
                        d = row[method]
                        a = references[ref][method]
                        for k in ("linear_mean","linear_median"):
                            if d.get(k) and a.get(k):
                                d[k+"_ev"] = math.log2(d[k]/a[k])
                        if not d["ok"]:
                            issues.append(name+"/"+method)
                print(json.dumps(row), file=report, flush=True)
                print(label,*[(k,row[k]["rc"],row[k].get("linear_mean"),row[k].get("linear_mean_ev"))
                              for k in ("raw","sips","default") if k in row], flush=True)
        if len(rows)!=12:
            issues.append("missing input")
        (out/"system.json").write_text(json.dumps(system,indent=2))
    if issues:
        raise SystemExit(str(issues))


if __name__ == "__main__":
    main(*(Path(arg).resolve() for arg in sys.argv[1:]))
