#!/usr/bin/env python3
"""Check Float32 brackets on two HDR+ groups with a final longer exposure.

Use the data layout and dependencies of compare_burst.py. Google merged the
nine shorter shots, so this measures agreement with a separate merge, not truth.
"""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np

from benchmark import TARGETS
from compare_burst import blocks, exposure, read_dng, regions


def compare(short, long, fused, google, ratio):
    shadows = regions(google)["shadow"]
    # At and above this radiance the longer exposure would be saturated.
    highlights = google >= 1 / ratio
    average = (short + long / ratio) * 0.5
    scores = []
    for name, image in (("short", short), ("mean", average), ("bracket", fused)):
        error = np.square(image - google)
        dark = np.sqrt(blocks(error, 32)[shadows].mean(dtype=np.float64))
        bright = np.sqrt(error[highlights].mean(dtype=np.float64))
        print(f"  {name:7} shadow RMSE {dark:.8f}  highlight RMSE {bright:.8f}")
        scores.append((dark, bright))
    (sd, sh), (md, mh), (bd, bh) = scores
    if not bd < min(sd, md):
        raise ValueError("bracket did not improve the shadows")
    if not (bh <= 1.01 * sh and bh < mh):
        raise ValueError("bracket lost highlight detail")


def check(group, verify_all):
    pair = [group / f"payload_N{i:03}.dng" for i in (0, 9)]
    ratio = exposure(pair[1]) / exposure(pair[0])
    with tempfile.TemporaryDirectory() as folder:
        output = Path(folder) / "bracket.dng"
        args = ["--bracket", *pair]
        native = TARGETS["native"]
        info = json.loads(subprocess.check_output([*native, "burst", *args, output]))
        if (info["reference"] != pair[0].name or info["aligned"] != 2 or info["format"] != "float32"
                or not np.allclose(info["exposure_ratios"], [1, ratio], rtol=1e-6)):
            raise ValueError(f"{group}: unexpected bracket metadata {info}")
        fused = read_dng(output)[0]
        if fused.shape != (info["height"], info["width"]) or not np.isfinite(fused).all():
            raise ValueError(f"{group}: invalid Float32 raster")
        expected = sha256(fused.astype("<f4", copy=False)).hexdigest()
        print(f"{group.name}  {ratio:.5f}x  {expected}", flush=True)
        if verify_all:
            bridge = Path(__file__).resolve().parents[1] / "cmd/burst/main.mjs"
            targets = {"wasm": TARGETS["wasm"]}
            for target in ("js", "wasm-gc"):
                targets[target] = ["node", bridge, "--target", target]
            for name, program in targets.items():
                path = Path(folder) / f"{name}.raw"
                report = json.loads(subprocess.check_output([*program, "burst", *args, path, "--reference", pair[0].name]))
                if report != info or sha256(path.read_bytes()).hexdigest() != expected:
                    raise ValueError(f"{group}: {name} disagrees with native DNG")
        short, long, google = [read_dng(p)[0] for p in [*pair, group / "merged.dng"]]
        compare(short, long, fused, google, ratio)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("data", type=Path)
    parser.add_argument("--verify-all", action="store_true", help="also compare Wasm, JS and Wasm-GC")
    options = parser.parse_args()
    for burst in ("33TJ_20150606_224837_294", "33TJ_20150612_201525_012"):
        check(options.data / burst, options.verify_all)
