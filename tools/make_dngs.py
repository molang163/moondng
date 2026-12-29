"""Build a matrix from checksum-pinned CC0 DNGs and the Google HDR+ dataset.
Run from the engine checkout. All generated DNGs are opened by the normal CLI.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

IDS = "7280 5961 2644 1087 1032 885 4264 7783 884 883 6734".split()
FLAGS = {"auto": [], "jpeg": ["--compression", "jpeg"], "jxl": ["--compression", "jxl"],
         "deflate": ["--compression", "deflate"], "lossy": ["--lossy"],
         "recipe": ["--recipe", "examples/edits.json"]}
# Keep this small enough to run alongside the iOS simulator suite.
SMOKE = {"7280": ["auto", "jpeg", "jxl", "lossy", "recipe", "none", "force"],
         "5961": ["auto", "jxl", "lossy"], "2649": ["lossy", "force"],
         "2644": ["auto"], "1087": ["auto"], "883": [], "885": ["deflate"],
         "4264": ["recipe", "lossy"], "7783": [], "apple15": ["lossy"]}
EXTRA = {"none": ["--compression", "none"], "force": ["--lossy", "--distance", "0.2"]}
CACHE = Path.home() / ".cache"
GROUPS = {
    "burst": ("0132_20160917_175200_202", {
        0: "8085ce64cdf402ebcce7ad9036c441c797a49962b064e6c8e79e3550e04b24c5",
        1: "fcf178e0213bf6dc26895dcbd1fc58308a11d7f690caf4b3eac9b8f8e76624fc",
        2: "dab9ce60f9e01cbb6d8275bc446d0ec6ae412fe6fd7a9013d7d13dc9027004b5",
    }),
    "bracket": ("33TJ_20150606_224837_294", {
        0: "83f4bdee37093266ea34f1fbbd80f69f0d2a87d99561b108d0c514c0acd6417c",
        1: "2d2cfda94a0ca3d1003c506b7f436576d4966b29cb14008fd851d1188f3fd4a1",
        9: "8f4d22d17dc28ee51d2d2532b286d32ca1a75134db509a21802ebe587ec188b5",
    }),
}
LICENSE = """Camera originals from https://raw.pixls.us/ (CC0). See the engine's
tools/samples.tsv and tools/regression_samples.tsv for source URLs and hashes.
Additional iPhone 15 Pro CC0 sample from rawdb.dnglab.org, see manifest.jsonl.
Burst and bracket originals and adaptations (fused DNGs and previews) from the
Google HDR+ Burst Photography Dataset, Hasinoff et al., 2016, scenes
0132_20160917_175200_202 and 33TJ_20150606_224837_294. https://hdrplusdata.org/dataset.html
Licensed under CC BY-SA 4.0 https://creativecommons.org/licenses/by-sa/4.0/ .
"""


def sha(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for data in iter(lambda: f.read(1024 * 1024), b""):
            h.update(data)
    return h.hexdigest()


def fetch(paths, url, expected, download):
    for path in paths:
        if path.is_file():
            if sha(path) != expected:
                raise ValueError(f"wrong SHA-256: {path}")
            return path
    if not download:
        raise FileNotFoundError(paths[0])
    path = paths[-1]
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as work:
        temp = Path(work) / "input.dng"
        subprocess.run(["curl", "-fsSL", "--retry", "2", "--connect-timeout", "10",
                        "--max-time", "80", url, "-o", temp], check=True)
        if sha(temp) != expected:
            raise ValueError(f"wrong SHA-256: {url}")
        temp.rename(path)
    return path


def generate(args):
    out = args.out
    out.mkdir(parents=True, exist_ok=True)
    if list(out.glob("*.dng")) or (out / "manifest.jsonl").exists():
        raise FileExistsError(f"provide a fresh directory: {out}")
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    (out / "ORIGIN.txt").write_text(f"{head}\nCLI SHA-256: {sha(args.cli)}\n{LICENSE}")
    table = {}
    for tsv in ("samples", "regression_samples"):
        for line in Path(f"tools/{tsv}.tsv").read_text().splitlines():
            fields = line.split("\t")
            if fields[0].isdigit():
                table[fields[0]] = fields[-2:]
    table["apple15"] = ("c9c27aaa6c762750ed0ddfcb816c991447464c73a750901158c7a9ced6e53f9e",
                        "https://rawdb.dnglab.org/api/download/Apple/iPhone%2015%20Pro/raw_modes/Apple_iPhone15_pro_jpegxl_linear_no_opcodes.dng")
    manifest = (out / "manifest.jsonl").open("x")
    by_hash = {}

    def record(name, status, **fields):
        path = out / (name + ".dng")
        if path.is_file():
            digest = sha(path)
            fields.update(sha=digest, size=path.stat().st_size, file=path.name)
            if args.dedup and digest in by_hash:
                fields["file"] = by_hash[digest]
                path.unlink()
            by_hash[digest] = fields["file"]
        print(json.dumps(dict(name=name, status=status, **fields)), file=manifest, flush=True)
        print(name, status, fields.get("size", ""), fields.get("message", "")[:158], flush=True)

    def run(name, params):
        path = out / (name + ".dng")
        cmd = [path if a is None else a for a in params]
        result = subprocess.run([args.cli, *cmd], capture_output=True, text=True, timeout=240)
        status = "ok" if not result.returncode and path.is_file() else "error"
        record(name, status, code=result.returncode, message=(result.stdout + result.stderr).strip())
        return result

    for num in (SMOKE if args.smoke else args.ids):
        digest, url = table[num]
        base = f"{num}.dng"
        try:
            original = fetch([Path("examples") / base, CACHE / "moondng" / base,
                              CACHE / "moondng-all/dng" / base, CACHE / "moondng-phase4/jxl-eval" / base,
                              CACHE / "apple-dng" / base],
                             url, digest, args.download)
        except (OSError, ValueError, subprocess.CalledProcessError) as e:
            record(num + "_source", "unavailable", message=str(e))
            continue
        shutil.copyfile(original, out / f"{num}_source.dng")
        record(num + "_source", "source", url=url)
        for flag in (SMOKE[num] if args.smoke else FLAGS):
            extra = (FLAGS | EXTRA)[flag]
            run(num + "_" + flag, ["convert", original, None, *extra])

    if not args.no_merge:
        for group, (folder, frames) in GROUPS.items():
            sources = []
            try:
                for i, digest in frames.items():
                    rel = f"{folder}/payload_N{i:03}.dng"
                    url = "https://storage.googleapis.com/hdrplusdata/20171106_subset/bursts/" + rel
                    path = fetch([CACHE / "moondng-burst/data" / rel, CACHE / "apple-dng" / rel],
                                 url, digest, args.download)
                    sources.append(path)
            except (OSError, ValueError, subprocess.CalledProcessError) as e:
                record(group, "unavailable", message=str(e))
                continue
            result = run(group, ["burst", *(["--bracket"] if group == "bracket" else []), *sources, None])
            if result.returncode == 0:
                reference = json.loads(result.stdout)["reference"]
                source = next(path for path in sources if path.name == reference)
                shutil.copyfile(source, out / f"{group}_source.dng")
                record(group + "_source", "source", group=folder, reference=reference)
                if args.smoke and group == "bracket":
                    run("equal", ["burst", *sources[:2], None])
                    run("bracket_plain", ["convert", out / "bracket.dng", None, "--compression", "none"])
    manifest.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("cli", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--download", action="store_true")
    parser.add_argument("--smoke", action="store_true")
    parser.add_argument("--dedup", action="store_true")
    parser.add_argument("--no-merge", action="store_true")
    parser.add_argument("--ids", nargs="*", default=IDS)
    generate(parser.parse_args())
