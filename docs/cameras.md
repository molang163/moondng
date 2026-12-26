# Camera samples · 实测相机清单

On 2026-12-26 UTC, the native 0.4.0 candidate with the [camera fixes at 719793d](https://github.com/molang163/moondng/commit/719793dd600d0d1e5d6a1b2d5ce1c38442bcd3d6) read and developed **90 of 91** distinct CC0 DNG files. The table lists the 90 working files, grouped by brand and the model reported by `info`. Both `info` and `develop` rejected Blackmagic #7317 as expected. The same camera also produced #7316, which worked. Coverage is specific to these files and includes converted DNGs.

2026 年 12 月 26 日，用 0.4.0 候选版的原生 CLI 检查了 91 份按 SHA-256 去重的 CC0 原片。**90 份能读取信息并按默认设置输出全尺寸 RGB 图像**，分属 25 个品牌，`info` 里的机型名称去掉末尾空格后有 69 种。逐份检查了退出码、PPM 文件头和像素数据长度。[颜色与采样精度另有验证](verification.md)。

Since 0.4.0, the decoder also reads Blackmagic #7317 and two files outside this survey, #4439 and #4440. See the [12-bit JPEG checks](verification.md#blackmagic-12-位有损-jpeg).

当前源码已支持 Blackmagic #7317 及本次调查之外的 #4439、#4440。下表保留 0.4.0 的结果。数字编号对应 raw.pixls.us。点开四份清单可以查原件、授权和校验值。

| Manifest / 清单 | Files / 文件数 | Developed / 成片数 |
| --- | ---: | ---: |
| [主清单](../tools/samples.tsv) | 70 | 69 |
| [附加样片](../tools/extra_samples.tsv) | 10 | 10 |
| [JPEG XL](../tools/verify_jxl.py) | 5 | 5 |
| [HDRMerge](../tools/verify_storage.py) | 6 | 6 |

Eleven further files are tested [separately](verification.md#额外相机回归). The survey above keeps its fixed set of 91. 另有十一份[相机和扫描仪回归样片](../tools/compat_samples.tsv)，单列以便按原清单复测。

## Brands and files · 品牌与样片

| Brand / 品牌 | Model (sample IDs) / 机型（样片编号） | Files / 份数 |
| --- | --- | ---: |
| Apple | `iPhone 12 Pro` (#4264)<br>`iPhone 15 Pro` (apple15)<br>`iPhone 6s Plus` (#915)<br>`iPhone 7 Plus` (#939)<br>`iPhone 8` (#2835)<br>`iPhone XS` (#3372) | 6 |
| Autel | `XB015` (#3876) | 1 |
| Blackmagic | `Blackmagic Micro Cinema Camera` (#7316)<br>`Blackmagic Pocket Cinema Camera 4K` (#4354, #4438)<br>`Blackmagic URSA 4K` (#970) | 4 |
| Canon | `Canon EOS 5D Mark III` (#1022, #1023, #1024, #1031, #1032, #1033, #2204, #2649, fp16-deflate, fp16-plain, fp24-deflate, fp24-plain, fp32-deflate, fp32-plain)<br>`Canon EOS 60D` (#2671)<br>`Canon EOS 7D Mark II` (#7023)<br>`Canon PowerShot A540` (#1272)<br>`Canon PowerShot D10` (#1268)<br>`Canon PowerShot G1 X` (#1589)<br>`Canon PowerShot S2 IS` (#943)<br>`Canon PowerShotS3IS` (#5098) | 21 |
| DJI | `FC220` (#1052)<br>`FC4382` (#7823)<br>`FC7303` (#4898)<br>`FC9287` (#8041) | 4 |
| FIMI | `X8SE` (#2989) | 1 |
| Fujifilm | `X100S` (#2644) | 1 |
| Google | `Pixel 2 XL` (#2206)<br>`Pixel 3a` (#3496)<br>`Pixel 4 XL` (#3502)<br>`Pixel 4a` (#4176)<br>`Pixel 6 Pro` (#5961)<br>`Pixel 7 Pro` (#6168)<br>`Pixel 8 Pro` (#7751) | 7 |
| Hasselblad | `L1D-20c` (#3009)<br>`L2D-20c` (#5140) | 2 |
| Huawei | `AUM-L29` (#2919)<br>`VOG-L29` (#3060) | 2 |
| LG | `LG-H815` (#1043)<br>`LG-H850` (#3864)<br>`Nexus 5X` (#1110) | 3 |
| Leica | `LEICA CL` (#2489)<br>`LEICA M MONOCHROM (Typ 246)` (#1087)<br>`LEICA M10-R` (#7853)<br>`LEICA Q (Typ 116)` (#1797)<br>`LEICA Q2` (#3204)<br>`LEICA X2` (#882)<br>`M Monochrom` (#974)<br>`M8 Digital Camera` (#2988)<br>`M9 Digital Camera` (#753) | 9 |
| Light | `L16` (#2153) | 1 |
| Nikon | `NIKON D80` (#1988) | 1 |
| Nokia | `Lumia 930` (#2916) | 1 |
| OnePlus | `One A0001` (#1372) | 1 |
| Panasonic | `DMC-LX1` (#2640) | 1 |
| Parrot | `Bebop Drone` (#1027) | 1 |
| Pentax | `PENTAX K-3 II` (#1376)<br>`PENTAX K-3 Mark III Monochrome` (#7081)<br>`PENTAX K-5 II` (#873) | 3 |
| Raspberry Pi | `RP_imx477` (#4169) | 1 |
| Ricoh | `GR` (#996)<br>`GR II` (#1955) | 2 |
| Samsung | `Galaxy S23` (#6734)<br>`Galaxy S23 Ultra` (#7104)<br>`Galaxy S24` (sam24-14, sam24-16)<br>`SM-G935F` (#1297)<br>`SM-G998B` (#6728)<br>`SM-S901E` (#7783)<br>`SM-S908U1` (#6261) | 8 |
| Sigma | `SIGMA fp` (#7273, #7278, #7279, #7280, #7281, #7282, #7283) | 7 |
| Xiaomi | `MI MAX` (#3973) | 1 |
| YI | `YDXJ 2` (#2599) | 1 |

### 如何读这张表

- 同一机型可能用不同的编码。Blackmagic #7316 显影成功，#7317 的 12 位 CFA 在压缩值 7 下用了 DCT。后者两个命令均返回 1，提示需要无损 SOF3，未生成 PPM。
- LG #1110 的方向值 9 无法识别，程序提示后保留存储顺序，输出 4016 × 3008。Samsung #6734 有 7,489 个 LinearRaw 码值超过 SOF3 声明的精度，程序提示并保留这些值。
- 表中按机型和样片来源归类。Blackmagic 缺少 `Model`，程序读取 `UniqueCameraModel`。#2916 的厂商字段写着 `Make`，Nokia 来自样片清单。LG 包括 LG Mobile 和 LGE。#1376 和 #7081 的厂商为 Ricoh，机型为 Pentax。
- 六份 `fp*` 是 HDRMerge 对同一场景的六种存法。[四个重复编号](sources.md)只计一次。佳能 #1022–#1024 和 #1031–#1033 每组也包含同一张照片的不同存法。
- 样片包括相机、手机应用和转换软件生成的 DNG。例如 #2644 来自 Adobe DNG Converter，#7023 来自 Lightroom，#2649 来自 MLVFS，#915 来自 Camera+。表里有某台设备的样片，不代表它能直接拍摄 DNG 或所有模式都能读。

<details>
<summary>Reproduce the 0.4.0 survey · 用 0.4.0 的 CLI 复跑 91 份样片</summary>

在仓库根目录按[验证说明](../tools/README.md)准备原生程序 `$cli`、Python 环境 `$py` 和样片目录 `$cache`。首次下载需要几 GiB 空间。以下命令会先校验所有原件，逐张显影后删除临时的 PPM 文件，最后打印成功份数和不同机型名称数。

```sh
"$py" tools/verify_auxiliary_photos.py --cache "$cache" --fetch-only --all
PYTHONPATH=tools "$py" - "$cli" "$cache" <<'PY'
import json, subprocess, sys, tempfile
from pathlib import Path
from verify_raw import read_samples, sample_file
from verify_jxl import SAMPLES as jxl
from verify_storage import SAMPLES as hdr

cli, cache = sys.argv[1:]
files = read_samples() + read_samples("extra_samples.tsv") + jxl + hdr
models = set()
photos = 0
assert len(files) == len({s["sha256"] for s in files}) == 91
for s in files:
    path = sample_file(s, Path(cache), False)
    with tempfile.TemporaryDirectory() as folder:
        ppm = Path(folder) / "image.ppm"
        info = subprocess.run([cli, "info", path], capture_output=True)
        image = subprocess.run([cli, "develop", path, ppm], capture_output=True)
        if s["id"] == "7317":
            for result in (info, image):
                assert result.returncode == 1 and b"expected lossless Huffman JPEG" in result.stderr
            assert not ppm.exists()
            continue
        info.check_returncode()
        image.check_returncode()
        model = json.loads(info.stdout)["model"].rstrip(" ")
        with ppm.open("rb") as f:
            assert f.readline() == b"P6\n"
            w, h = map(int, f.readline().split())
            assert f.readline() == b"255\n"
            assert w > 0 and h > 0 and ppm.stat().st_size == f.tell() + 3*w*h
        print(s["id"], model, w, h)
        models.add(model)
        photos += 1
print(photos, len(models))  # 90 69
PY
```

</details>
