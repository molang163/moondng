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

## Converted DNGs · 经转换器生成的 DNG

This is a separate survey of [CC0 source files](https://raw.pixls.us/) converted by [dnglab 0.9.0](https://github.com/dnglab/dnglab/releases/tag/v0.9.0). The two raw comparisons answer different questions. Does moondng read the **DNG** exactly as LibRaw and Adobe do? How do those values compare with LibRaw unpacking the **original camera file**? Only the first checks moondng’s DNG decoder.

这批由 dnglab 把相机原片转成 DNG，单独计数。同一机型可能也在前面的历史清单里。样片编号指向 [raw.pixls.us 清单](https://raw.pixls.us/json/getrepository.php?set=all)中的原片，逐份校验 SHA-256，转换时关闭嵌入原片。结果只覆盖列出的文件和拍摄模式。

用 moondng 原生 CLI（`42b9030`，#2338 成片复测版本见下）、LibRaw 0.22.3、Adobe DNG SDK 1.7.1（2835）核对了 **10 个品牌、15 款机型、15 份 DNG**。三方读取的 **127,391,872 个采样值全部一致**。其中 8 份与 LibRaw 直接解包相机原片也完全相同。

“DNG”列是三方逐值对照的差异数 / 总数，“原片”列是直接读原片时的差异数 / 最大绝对差。最后一列是成片对 Adobe 的块误差中位数 / p95（0–255），方法见下。

| Brand / 品牌 | Model / 机型 | 原片编号 | 份数 | DNG | 原片 | RGB |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| Canon | `Canon PowerShot A610` | #4811 CRW | 1 | 0 / 5,258,496 | 相同 | 0.0026 / 0.2866 |
| Canon | `EOS 40D` | #2102 CR2 | 1 | 0 / 7,558,272 | 7,558,272 / 25100 | 0.0078 / 0.0106 |
| Canon | `EOS Digital Rebel XT` | #1230 CR2 | 1 | 0 / 8,185,248 | 相同 | 0.0127 / 0.0235 |
| Canon | `EOS R6` | #4659 CR3 | 1 | 0 / 8,551,424 | 相同 | 0.0056 / 0.0126 |
| Canon | `PowerShot G1` | #2073 CRW | 1 | 0 / 3,344,640 | 相同 | 0.0163 / 0.0446 |
| Fujifilm | `FinePix S5000` | #2726 RAF | 1 | 0 / 19,077,120 | 通道不同 | 0.0018 / 0.0091 |
| Fujifilm | `X-S10` | #4190 RAF | 1 | 0 / 26,697,888 | 相同 | 0.7332 / 1.4063 |
| GoPro | `HERO7 Black` | #2908 GPR | 1 | 0 / 12,000,000 | LibRaw 无法解包 | 0.0039 / 0.0135 |
| Kodak | `DC120` | #2338 KDC | 1 | 0 / 827,648 | 相同 | 0.0336 / 0.3164 |
| Nikon | `D2H` | #5227 NEF | 1 | 0 / 4,113,408 | 3,418,982 / 8 | 0.0027 / 0.0153 |
| Olympus | `E-10` | #5424 ORF | 1 | 0 / 3,799,104 | 3,799,104 / 2481 | 0.0041 / 0.0092 |
| Panasonic | `DMC-LX7` | #7008 RW2 | 1 | 0 / 2,015,104 | 相同 | 0.0064 / 0.0122 |
| Pentax | `K10D` | #2239 PEF | 1 | 0 / 10,328,064 | 相同 | 0.0069 / 0.0126 |
| Phase One | `P40+` | #8010 IIQ | 1 | 0 / 10,363,904 | 10,363,844 / 65508 | 0.0074 / 0.0201 |
| Sony | `ILCE-7S` | #1582 ARW | 1 | 0 / 5,271,552 | 3,832,143 / 8 | 0.0040 / 0.0151 |

### 逐份说明

- **#2073**。Canon PowerShot G1 的 2 × 2 滤色阵列有绿、品红、黄、青四种颜色，白电平为 1023。CRW 与 DNG 的 3,344,640 个采样值逐个相同。
- **#2102**。Canon EOS 40D 的 sRAW2 存的是降采样的 YCbCr，两个解码器都先还原成 RGB。[dnglab](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/cr2.rs#L786-L860) 与 [LibRaw](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/decoders_dcraw.cpp#L723-L753) 的白平衡系数处理和定标不同，乘积分别右移 8 位和 10 位。实测第一个像素分别为 (3080, 3866, 1631) 和 (878, 1103, 465)，转换后的三方读数一致。
- **#2338**。Kodak DC120 的原片是 8 位 KDC，DNG 用 16 位存放，白电平仍为 255。DNG 没写拍摄白平衡，SDK 给出警告并使用 D55，原生版 `42b9030` 读对了全部采样，默认显影却报错。表中的成片数据来自 D55 回退修复版 `95e22a3` 的 Wasm CLI，输出 1280 × 960。另用一对 32 × 32 的测试图对照缺省白平衡和显式白点 (0.3324, 0.3474)，SDK 的两幅成片相同，修复版的两幅也逐字节相同。
- **#2726**。Fujifilm FinePix S5000 的 RAF 经 LibRaw 解包是 1472 × 2160 单通道，dnglab 已转成 2944 × 2160 三通道 LinearRaw，两边没有一一对应的采样位置。
- **#2908**。本机 LibRaw 0.22.3 解包 GoPro HERO7 Black 的 GPR 返回“不支持的格式”，不能做原片比较。转换后的 1200 万个 DNG 采样可全部核对。
- **#8010**。Phase One P40+ 的 IIQ S 经 [dnglab](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/iiq.rs#L592-L649) 做过包括黑电平在内的传感器校正，DNG 的黑电平标为 0。[LibRaw 的这一步](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/preprocessing/raw2image.cpp#L62-L79)在解包后的 raw2image 阶段。这份原片最常见的差为 −1024，有 184,860 个采样，不能用固定偏移消除所有差异。
- **#5227**。Nikon D2H 的有损 NEF 带有 683 点线性化曲线。[LibRaw 直接查表](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/decoders_dcraw.cpp#L899-L907)，[dnglab 解压时还加抖动](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/nef.rs#L701-L763)。取压缩流开头的 24 位作种子（16372498），用原片曲线重算，4,113,408 个值都与转换结果相同。
- **#1582**。Sony ILCE-7S 的压缩 ARW 也有[查表](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/decoders_dcraw.cpp#L1427-L1429)和[按行抖动](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/arw.rs#L422-L454)之别。用 DNG 的码值分布反推曲线拐点，再重放抖动，5,271,552 个值都与 DNG 相同。直接查表也重现了原片对照的差异个数和最大差。
- **#5424**。Olympus E-10 的大端 16 位原始字，dnglab 取高 12 位，LibRaw 取高 10 位。逐个验证，DNG 码值右移 2 位后全相同，其中 3 个原始字在这两位上有非零信息。

### 重新对照一个目录 · Reproduce locally

在仓库根目录运行。需要 MoonBit、Python 3、NumPy、Pillow、tifffile、imagecodecs、C++ 编译器、pkg-config、LibRaw 开发包和 Adobe DNG SDK 的 `dng_validate`。准备好文件和依赖后可离线运行。dnglab 只在从原片生成测试文件时用到。

```sh
moon build --release --target native cmd/moondng
# 例如用原片 5227.NEF 生成 5227.dng
mkdir -p converted
dnglab convert --embed-raw false -j 1 originals/5227.NEF converted/5227.dng
python3 tools/compare_cameras.py converted --originals originals > results.jsonl
```

[脚本](../tools/compare_cameras.py)递归找 `.dng` 和 `.DNG`，每份输出一行 JSON。原片可省略，给了 `--originals` 就按相对子目录和不含扩展名的文件名配对。可用 `--cli` 指定 moondng，用 `--sdk` 或环境变量 `DNG_VALIDATE` 指定 Adobe 程序。退出码 0 表示各项完成且请求的原值比较都相同，1 表示有原值差异、缺少参照或某份失败，2 表示参数或输入目录有误。遇到一个坏文件会继续检查后面的文件。

- `libraw` 和 `adobe.stage1` 检查 DNG 主图裁剪、旋转前的每个分量。另报 DNG 位深、白电平和行列交错因子，`OtherCFA` 还会列出阵列大小、颜色排列和颜色平面。带线性化表的整数图先让 LibRaw 用恒等表。对带三条全图多项式的有损 RGB8 JPEG，LibRaw 解包时已应用映射，所以先验证映射能区分所有 8 位码，再在映射后比较，另用 SDK 核对原码。某个参照不支持时显示错误。
- `original` 直接和 LibRaw 解包原片的值比较，要求行列数和通道数相同。转换器若裁切、缩放或改过数值，不能把差异归到 DNG 解码器。
- 成片用 [项目的 Adobe 对照设置](../tools/verify_display.py)，忽略增强附图、关闭 SDK 自动黑场，缺少曲线时在临时副本里给双方加恒等曲线。比较 16 位 sRGB 成片中完整 16 × 16 块的平均 RGB，按块取三个通道中最大的绝对差，以 0–255 为单位报告中位数和第 95 百分位。边缘不满一块的区域只参加原值对照。统计值没有设合格线。不同的去马赛克、色彩处理和量化都会影响成片数值。
