#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Reproduce a handheld night burst with the native CLI. See docs/burst.md."""
import argparse
from hashlib import sha256
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from urllib.request import urlopen

from PIL import Image, ImageDraw, ImageFont

from compare_burst import FIELDS, compare, write_metrics

ROOT = Path(__file__).resolve().parents[1]
SCENE = "33TJ_20150606_224837_294"
BUCKET = "https://storage.googleapis.com/hdrplusdata/20171106_subset"
CROP = (1260, 456, 2160, 664)  # Developed pixels, not sensor coordinates.


def sources(data, group):
    group.mkdir(parents=True)
    files = Path(__file__).with_suffix(".sha256").read_text().splitlines()
    for i, line in enumerate(files, start=1):
        digest, name = line.split()
        print(f"[{i}/{len(files)}] {name}", file=sys.stderr, flush=True)
        dest = group / name
        if data:
            shutil.copyfile(data / SCENE / name, dest)
        else:
            part = "bursts" if name.startswith("payload_") else "results_20171023"
            with urlopen(f"{BUCKET}/{part}/{SCENE}/{name}", timeout=90) as src, dest.open("xb") as f:
                shutil.copyfileobj(src, f)
        if sha256(dest.read_bytes()).hexdigest() != digest:
            raise ValueError(f"unexpected HDR+ source bytes in {name}")


def comparison(out, single, merged):
    sheet = Image.new("RGB", (1920, 1080), "#10141a")
    draw = ImageDraw.Draw(sheet)
    title = ImageFont.load_default(size=33)
    small = ImageFont.load_default(size=20)
    for x, name, label in [(48, "single", "One frame"), (972, "merged", "Eight frames in moondng")]:
        draw.text((x, 16), label, font=title)
        draw.text((x + 900, 34), "Nexus 6   /   AHD   /   +1 EV", font=small, anchor="rm", fill="#bbc6d2")
        with Image.open(out / f"{name}.png") as image:
            if image.size != (4144, 3056):
                raise ValueError(f"unexpected developed dimensions {image.size}")
            preview = image.resize((900, 664), Image.Resampling.LANCZOS)
            sheet.paste(preview, (x, 68))
            crop = image.crop(CROP)
            crop.save(out / f"{name}-crop.png")
            sheet.paste(crop, (x, 750))
            box = tuple((x, 68)[i % 2] + round(v * preview.size[i % 2] / image.size[i % 2])
                        for i, v in enumerate(CROP))
            draw.rectangle(box, outline="#ffcb72", width=2)
    a, b = [1000 * float(r["shadow_rmse"]) for r in (single, merged)]
    summary = f"Flat shadow RMSE vs Google HDR+    {a:.2f} to {b:.2f} per 1000    ({1-b/a:.1%} lower)"
    draw.text((48, 978), summary, font=ImageFont.load_default(size=28), fill="#ffcb72")
    draw.text((1872, 994), "Full frame above   /   1:1 crop below", font=small, anchor="rm")
    credit = "Adapted from Google HDR+ Burst Photography Dataset, Hasinoff et al. (2016)    hdrplusdata.org/dataset.html"
    draw.text((48, 1032), credit, font=small, fill="#bbc6d2")
    draw.text((1872, 1044), "CC BY-SA 4.0    creativecommons.org/licenses/by-sa/4.0/",
              font=small, anchor="rm", fill="#bbc6d2")
    sheet.save(out / "comparison.png")
    print(summary)


def run(cli, data, out):
    group = out / "source" / SCENE
    sources(data, group)
    print("Merging and comparing eight frames...", file=sys.stderr, flush=True)
    result = out / "moondng.dng"
    rows = list(compare(cli, group, out, dng=result))
    stats = [dict(zip(FIELDS, row)) for row in rows]
    stats = {row["method"]: row for row in stats}
    single, merged = stats["single"], stats["moondng"]
    if merged["aligned"] != 8:
        raise ValueError(f"only {merged['aligned']} of 8 frames aligned")
    write_metrics(out, rows)
    for raw, name in [(group / "payload_N000.dng", "single"), (result, "merged")]:
        subprocess.run([cli, "develop", raw, out / f"{name}.png",
                        "--algorithm", "ahd", "--exposure", "1"], check=True)
    comparison(out, single, merged)
    (out / "README.md").write_text(f"""# 暗室里的两只玻璃杯

打开 [comparison.png](comparison.png)，上方是两张全图，下方是黄框中的原尺寸局部。
左边是 Nexus 6 的第一张原片，右边是八张手持连拍合成的 [moondng.dng](moondng.dng)。
两张都用 AHD 和 +1 EV 显影，完整 PNG 和裁切文件分别以 single、merged 开头。
裁切从显影后左上角算起，x={CROP[0]}，y={CROP[1]}，宽 900，高 208 像素。

[来源目录](source/{SCENE}/) 里的 payload_N000 到 N007 是八张原片。
在暗房里只需选中这八张，点“合成连拍”。网页自动选参考帧，可能与这张固定参考的对照图不同。
参考帧按 reference_frame.txt 固定为 N000。Google 的 merged.dng 用了九张短曝光，
这里只作对照。它和本次合成用到了相同的原片，误差不能当作对真实场景的测量。

[四列 RAW 局部]({SCENE}.png) 从左到右是单张、直接平均、对齐合成和 Google 的结果。
[metrics.tsv](metrics.tsv) 使用归一化 RAW。平坦暗区的同色细颗粒估计从
{float(single['flat_sigma'])*1000:.2f} 降至 {float(merged['flat_sigma'])*1000:.2f}（千分值），
合成图的全图强边缘响应为 Google 的 {float(merged['edge_response']):.1%}。
图中的 RMSE 则表示平坦暗区与 Google 的均方根误差。详细算法见 moondng 的 docs/burst.md。

原片与对照来自 [Google HDR+ Burst Photography Dataset](https://hdrplusdata.org/dataset.html)，
Samuel W. Hasinoff、Dillon Sharlet、Ryan Geiss、Andrew Adams、Jonathan T. Barron、
Florian Kainz、Jiawen Chen 和 Marc Levoy（2016）。组号 {SCENE}。
原片按原样复制。合成、显影、提亮、缩放、裁切和标注由 moondng 演示生成。
原始照片和衍生图片均按 [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) 分享。
公开展示时请同时保留署名、来源、许可和改动说明。
""", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path, help="new output directory")
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--data", type=Path, help=f"offline directory containing {SCENE}/")
    source.add_argument("--download", action="store_true", help="fetch the 10 Google HDR+ files (237 MB)")
    args = parser.parse_args()
    if args.out.exists():
        parser.error(f"output already exists: {args.out}")
    cli = ROOT / "_build/native/release/build/cmd/moondng/moondng.exe"
    try:
        subprocess.run(["moon", "build", "cmd/moondng", "--target", "native", "--release", "-j", "2"],
                       cwd=ROOT, check=True)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=args.out.parent) as temp:
            out = Path(temp) / "demo"
            run(cli, args.data, out)
            out.rename(args.out)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"burst demo failed: {error}\n")
    print(args.out / "comparison.png")


if __name__ == "__main__":
    main()
