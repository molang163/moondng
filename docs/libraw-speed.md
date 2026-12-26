# 同一台电脑把 DNG 显影为 PPM 要多久

**This product includes DNG technology under license by Adobe.**

2026-12-26 UTC，用 moondng 0.4.0 的 Native release 和 LibRaw 0.22.3 的 `dcraw_emu` 处理[同一组 CC0 文件](../tools/samples.tsv)。每次启动新进程，从打开 DNG 到写完 8 位 PPM 并退出，单位为秒，越小越快。

| 原片 | moondng 输出 | LibRaw 输出 | moondng 秒 | LibRaw 秒 |
| --- | ---: | ---: | ---: | ---: |
| #2649 Canon EOS 5D Mark III | 1904 × 1064 | 1920 × 1080 | 0.194 | 0.085 |
| #873 Pentax K-5 II | 4928 × 3264 | 4950 × 3284 | 2.371 | 0.661 |
| #1376 Pentax K-3 II | 6016 × 4000 | 6028 × 4024 | 3.560 | 0.948 |
| #5961 Google Pixel 6 Pro | 4064 × 3056 | 4080 × 3072 | 2.469 | 0.497 |
| #1033 Canon EOS 5D Mark III（有损 JPEG） | 3960 × 2640 | 3960 × 2640 | 3.567 | 0.225 |

这五份照片中，`dcraw_emu` 用时都更短。两边都选拍摄白平衡和双线性插值。#1033 已有三个颜色通道，跳过去马赛克。裁剪、方向、色调和颜色处理各按程序自身的流程。表中列出实际输出尺寸，时间只能说明跑完这两条命令有多快，不能据此判断画质或单独的解码速度。

## 复现

Arch Linux x86_64，AMD Ryzen 7 6800H，30 GiB 内存，MoonBit CLI 0.1.20261207、moonc v1.0.0-rc2。两个程序固定用同一个逻辑核，OpenMP 限为一个线程。对每个文件，两条命令各预热一次，再各测三次取中位数。每轮交换两条命令的先后顺序。每次都检查 PPM 的尺寸和数据长度，并在计时外核对同一程序四次输出的 SHA-256。

在 [0.4.0 源码](https://github.com/molang163/moondng/tree/47990b1f3008c016d020aa07e248a488f0aead17)根目录运行，先安装 `dcraw_emu`。如果本机没有编号为 10 的逻辑核，改成一个可用的编号。

```sh
export MOON_WORK=off
moon build --release --target native cmd/moondng
python3 tools/verify_raw.py --cache ~/.cache/moondng --fetch-only \
  --sample 2649 --sample 873 --sample 1376 --sample 5961 --sample 1033
```

<details>
<summary>展开计时命令</summary>

```sh
env OMP_NUM_THREADS=1 OMP_THREAD_LIMIT=1 OPENBLAS_NUM_THREADS=1 taskset -c 10 python3 - <<'PY'
from hashlib import sha256
from pathlib import Path
from statistics import median
from subprocess import run
from tempfile import TemporaryDirectory
from time import perf_counter
import re

cli = "_build/native/release/build/cmd/moondng/moondng.exe"
with TemporaryDirectory() as tmp:
    out = Path(tmp) / "image.ppm"
    for n in (2649, 873, 1376, 5961, 1033):
        src = Path.home() / f".cache/moondng/{n}.dng"
        cmds = [[cli, "develop", src, out, "--algorithm", "bilinear"],
                ["dcraw_emu", "-w", "-q", "0", "-Z", out, src]]
        times, seen = [[], []], {}
        for i in range(4):
            for k in (i % 2, 1 - i % 2):
                start = perf_counter()
                run(cmds[k], check=True)
                elapsed = perf_counter() - start
                data = out.read_bytes()
                m = re.match(rb"P6\s+(?:#[^\n]*\n)*(\d+)\s+(\d+)\s+255\n", data)
                w, h = map(int, m.groups())
                assert len(data) == m.end() + w*h*3
                sig = (w, h, sha256(data).hexdigest())
                assert seen.setdefault(k, sig) == sig
                out.unlink()
                if i:
                    times[k].append(elapsed)
        for k in (0, 1):
            print(n, cmds[k][0], *seen[k], f"{median(times[k]):.3f}", times[k], flush=True)
PY
```

</details>
