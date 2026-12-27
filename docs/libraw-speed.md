# 同一台电脑把 DNG 显影为 PPM 要多久

**This product includes DNG technology under license by Adobe.**

2026-12-27 UTC，在同一核上用两个 moondng 版本和 LibRaw 0.22.3 的 `dcraw_emu` 处理[五份 CC0 原片](../tools/samples.tsv)。每次启动新进程，从打开 DNG 计到写完 8 位 PPM 并退出。下表是六轮用时的中位数，单位为秒。

| 原片 | moondng 输出 | LibRaw 输出 | [0.4.0](https://github.com/molang163/moondng/tree/47990b1f3008c016d020aa07e248a488f0aead17) | [1be6305](https://github.com/molang163/moondng/tree/1be63055ae654d2467f9e2c9796c1e6fe39b2df5) | dcraw_emu |
| --- | ---: | ---: | ---: | ---: | ---: |
| #2649 Canon EOS 5D Mark III | 1904 × 1064 | 1920 × 1080 | 0.188 | 0.057 | 0.088 |
| #873 Pentax K-5 II | 4928 × 3264 | 4950 × 3284 | 2.304 | 0.831 | 0.688 |
| #1376 Pentax K-3 II | 6016 × 4000 | 6028 × 4024 | 3.430 | 1.317 | 0.964 |
| #5961 Google Pixel 6 Pro | 4064 × 3056 | 4080 × 3072 | 2.442 | 0.943 | 0.495 |
| #1033 Canon EOS 5D Mark III（有损 JPEG） | 3960 × 2640 | 3960 × 2640 | 3.157 | 0.255 | 0.191 |

两版 moondng 的五份输出逐字节相同。`1be6305` 比 0.4.0 少用约 61% 到 92% 的时间。与 `dcraw_emu` 相比，`1be6305` 在 #2649 上快了约 31 毫秒，其余四份由 `dcraw_emu` 更快。

两边都选拍摄白平衡和双线性插值。#1033 已有三个颜色通道，跳过去马赛克。裁剪、方向、色调和颜色处理各按程序自身的流程，前四份的实际输出尺寸也有差别。用时只适合比较这几条命令的总耗时，不能据此判断画质或单独的解码速度。

## 复现

Arch Linux x86_64，AMD Ryzen 7 6800H，30 GiB 内存，MoonBit CLI 0.1.20261218、moonc v1.0.0-rc3+59b6157b9。两版 moondng 均为 Native release。固定一个逻辑核，限制 OpenMP 使用一个线程。每份文件各预热一次，再轮换三个程序的先后顺序，各测六次。计时之外核对每次输出的尺寸、长度和 SHA-256。机器负载会影响绝对时间，建议在同一次运行中比较。

准备好 Git、MoonBit、Python 3、`taskset` 和 LibRaw 的 `dcraw_emu`，在空目录中运行。若本机没有逻辑核 14，换成一个可用的核。

```sh
export MOON_WORK=off
git clone https://github.com/molang163/moondng.git moondng-speed
cd moondng-speed
git switch --detach 1be63055ae654d2467f9e2c9796c1e6fe39b2df5
git worktree add --detach ../v040 47990b1f3008c016d020aa07e248a488f0aead17
(cd ../v040 && moon build --release --target native cmd/moondng)
moon build --release --target native cmd/moondng
python3 tools/verify_raw.py --cache ~/.cache/moondng --fetch-only \
  --sample 2649 --sample 873 --sample 1376 --sample 5961 --sample 1033
```

<details>
<summary>展开计时命令</summary>

```sh
env OMP_NUM_THREADS=1 OMP_THREAD_LIMIT=1 OPENBLAS_NUM_THREADS=1 taskset -c 14 python3 - ../v040 <<'PY'
from hashlib import sha256
from pathlib import Path
from statistics import median
from subprocess import run
from tempfile import TemporaryDirectory
from time import perf_counter
import re, sys

exe = Path("_build/native/release/build/cmd/moondng/moondng.exe")
with TemporaryDirectory() as tmp:
    out = Path(tmp) / "image.ppm"
    for n in (2649, 873, 1376, 5961, 1033):
        src = Path.home() / f".cache/moondng/{n}.dng"
        cmds = [[cli, "develop", src, out, "--algorithm", "bilinear"]
                for cli in (Path(sys.argv[1]) / exe, exe)]
        cmds.append(["dcraw_emu", "-w", "-q", "0", "-Z", out, src])
        times, seen = [[], [], []], {}
        for i in range(7):
            for j in range(3):
                k = (i + j) % 3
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
        assert seen[0] == seen[1]
        for k in range(3):
            print(n, cmds[k][0], *seen[k], f"{median(times[k]):.3f}", times[k], flush=True)
PY
```

</details>
