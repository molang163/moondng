"""Rebuild and read the offline 0.5.0 reference used by regress.py."""
from concurrent.futures import ThreadPoolExecutor, as_completed
from contextlib import nullcontext
import filecmp
from fractions import Fraction
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
from threading import Semaphore
import zipfile

from regress_damage import damage
from verify_raw import BLACKMAGIC_DCT, read_samples

RELEASE = "4699356d4259bf24a9a03dd16009be8a9273de70"
REJECT = {"3839": "invalid TIFF byte order", "3978": "invalid TIFF byte order"}

# The only change between 0.5.0 and 22c6129 is the display transform.
DISPLAY = {row["id"]: row for row in read_samples("regress_display.tsv")}


def run(*command, stdout=subprocess.PIPE, timeout=300, **kwargs):
    result = subprocess.run(command, stdout=stdout, stderr=subprocess.PIPE, timeout=timeout, **kwargs)
    if result.returncode:
        detail = (result.stderr or result.stdout or b"").decode(errors="replace")
        raise ValueError(f"{' '.join(map(str, command))} (exit {result.returncode})\n{detail[-1200:]}")
    return result.stdout


def reject(cli, source, folder, reason):
    for op, suffix in [("info", ""), ("raw", ".raw"), ("develop", ".ppm")]:
        output = [folder / ("reject" + suffix)] if suffix else []
        r = subprocess.run([cli, op, source, *output], capture_output=True, timeout=30)
        if r.returncode != 1 or reason.encode() not in r.stderr or r.stdout:
            raise ValueError(f"{cli} {op}: expected clean rejection ({reason}), "
                             f"exit {r.returncode}, {r.stderr[-200:]!r}")
        if output and output[0].exists():
            raise ValueError(f"{cli} {op}: left an output file after rejection")


def user_crop(source, ref):
    # dng_validate leaves DefaultUserCrop unapplied on these two orientation-1 files.
    import numpy as np
    import tifffile
    from verify_user_crop import axis, scaled

    with tifffile.TiffFile(source) as tif:
        page, = (p for p in [*tif.pages, *(tif.pages[0].pages or [])]
                 if p.subfiletype == 0 and 51125 in p.tags)
        w, h = page.tags.valueof(50720)
        if ref.shape[:2] != (h, w):
            raise ValueError(f"unexpected uncropped SDK dimensions {ref.shape}")
        v = page.tags.valueof(51125)
        top, left, bottom, right = (Fraction(n, d) for n, d in zip(v[::2], v[1::2]))
    x, y = axis(0, w, left, right, 1), axis(0, h, top, bottom, 1)
    if x[0].is_integer() and y[0].is_integer() and x[1] == x[2] and y[1] == y[2]:
        return ref[int(y[0]):int(y[0])+y[2], int(x[0]):int(x[0])+x[2]]
    rgb = np.dstack([scaled(ref[:, :, c].astype(np.float64), x, y) for c in range(3)])
    return np.rint(rgb.clip(0, 65535)).astype(np.uint16)


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def check_pixels(key, op, now, previous, row):
    if op == "develop" and key in DISPLAY:
        change = DISPLAY[key]
        old, new = change["ppm_050"], change["ppm_22c6129"]
        if row and row[op] != old:
            raise ValueError("saved RGB8 differs from 0.5.0")
        allowed = (old,) if row else (old, new)
        if previous and digest(previous) not in allowed:
            raise ValueError("unexpected RGB8 from reference CLI")
        if digest(now) != new:
            raise ValueError("RGB8 differs from 22c6129")
    elif ((previous and not filecmp.cmp(previous, now, shallow=False)) or
          (row and digest(now) != row[op])):
        raise ValueError(f"{op} bytes differ from previous release")


def build_release(work, jobs):
    # Never label the caller's current CLI or an arbitrary --baseline as 0.5.0.
    archive = run("git", "archive", RELEASE)
    run("tar", "-xf", "-", "-C", work, input=archive)
    run("moon", "build", "--target", "native", "--release", "-j", str(jobs),
        "cmd/moondng", cwd=work, env=dict(os.environ, MOON_WORK="off"))
    return work / "_build/native/release/build/cmd/moondng/moondng.exe"


def sdk_blocks(sdk, source, folder):
    from verify_display import blocks, sdk_reference

    controlled, ref = sdk_reference(sdk, source, folder)
    if source.stem in ("1265", "7872"):
        ref = user_crop(source, ref)
    return controlled, list(ref.shape[:2]), blocks(ref)


def errors(cli, controlled, out, size, target):
    import numpy as np
    from verify_display import blocks
    from verify_render import read_ppm16

    run(cli, "develop", controlled, out, "--bits", "16", "--look", "on")
    h, w = size
    delta = np.abs(blocks(read_ppm16(out, w, h)) - target).max(axis=2)
    return np.percentile(delta, [50, 95])


def record(cli, source, sdk, large_images):
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        if source.stem in REJECT:
            reject(cli, source, folder, REJECT[source.stem])
            return {"reject": REJECT[source.stem]}, None
        row = {"info": run(cli, "info", source).decode()}
        info = json.loads(row["info"])
        pixels = info["width"] * info["height"]
        with large_images if pixels >= 40_000_000 else nullcontext():
            for op, dest in (("raw", folder / "old.raw"), ("develop", folder / "old.ppm")):
                run(cli, op, source, dest)
                row[op] = digest(dest)
                dest.unlink()
            if source.stem in BLACKMAGIC_DCT:
                return row, None
            controlled, size, target = sdk_blocks(sdk, source, folder)
            row["size"] = size
            row["errors"] = errors(cli, controlled, folder / "old16.ppm", size, target).tolist()
            return row, target


def rebuild(path, sources, hashes, sdk, jobs):
    import numpy as np

    version = subprocess.run([sdk], capture_output=True, timeout=10)
    name = (version.stdout + version.stderr).decode().strip().partition("\n")[0]
    if not name:
        raise ValueError(f"{sdk} did not report a dng_validate version")
    path.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        work = Path(tmp)
        cli = build_release(work, jobs)
        meta = {"commit": RELEASE, "compiler": run("moon", "version", "--all").decode().strip(),
                "cli_sha256": digest(cli), "sdk_sha256": digest(Path(sdk)),
                "sdk": name, "numpy": np.__version__, "sources": hashes, "photos": {}}
        temp = work / "reference.zip"
        large_images = Semaphore(3)
        with zipfile.ZipFile(temp, "w") as z, ThreadPoolExecutor(max_workers=jobs) as pool:
            tasks = {pool.submit(record, cli, src, sdk, large_images): i for i, src in sources.items()}
            for task in as_completed(tasks):
                i = tasks.pop(task)
                try:
                    row, target = task.result()
                except (OSError, ValueError, subprocess.SubprocessError) as exc:
                    raise ValueError(f"#{i}: {exc}") from exc
                meta["photos"][i] = row
                if target is not None:
                    with z.open(i + ".npy", "w") as f:
                        np.save(f, target, allow_pickle=False)
            z.writestr("damage.json", json.dumps(damage(cli, work)))
            z.writestr("reference.json", json.dumps(meta, sort_keys=True, allow_nan=False))
        temp.replace(path)
    print(f"0.5.0: recorded {len(sources)} photos in {path}")


def open_snapshot(z, hashes, sdk):
    meta = json.loads(z.read("reference.json"))
    if (meta["commit"] != RELEASE or meta["sources"] != hashes or
            meta["photos"].keys() != hashes.keys()):
        raise ValueError("baseline commit or photo manifest changed; rebuild with 全量 --rebuild")
    if sdk and meta["sdk_sha256"] != digest(Path(sdk)):
        raise ValueError("dng_validate changed; rebuild with 全量 --rebuild")
    return meta["photos"]


def adobe(cli, source, sdk, baseline, folder, snapshot, row):
    import numpy as np
    from verify_display import controls

    # A paired run renders the SDK target again, including DefaultUserCrop.
    if baseline:
        controlled, size, target = sdk_blocks(sdk, source, folder)
        before = errors(baseline, controlled, folder / "before16.ppm", size, target)
    if snapshot:
        with snapshot.open(source.stem + ".npy") as f:
            cached = np.load(f, allow_pickle=False)
        if baseline:
            if (size != row["size"] or not np.array_equal(cached, target) or
                    not np.array_equal(before, row["errors"])):
                raise ValueError("0.5.0 or SDK render differs from saved Adobe baseline")
        else:
            copy = folder / "controlled.dng"
            controlled = copy if controls(source, copy) else source
            size, target, before = row["size"], cached, np.array(row["errors"])
            if before.shape != (2,) or not np.isfinite(before).all():
                raise ValueError("invalid saved Adobe median or p95")
    if source.stem in DISPLAY:
        change = DISPLAY[source.stem]
        old = [float(change["median_050"]), float(change["p95_050"])]
        new = [float(change["median_22c6129"]), float(change["p95_22c6129"])]
        if not np.array_equal(before, old) and (snapshot or not np.array_equal(before, new)):
            raise ValueError("unexpected Adobe errors for the reference render")
        before = np.array(new)
    now = errors(cli, controlled, folder / "now16.ppm", size, target)
    if not np.isfinite(now).all():
        raise ValueError("non-finite Adobe errors")
    if np.any(now > before):
        raise ValueError(f"Adobe block errors (median, p95) increased from {before} to {now}")
    return now[0]
