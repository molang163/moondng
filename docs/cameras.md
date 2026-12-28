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

<a id="phones-tested-with-052"></a>

## 0.5.2 实测过的手机

我们用原生 CLI（[ec4e2e0](https://github.com/molang163/moondng/commit/ec4e2e04d1519244768914797f68149212f33224)）测试了 112 款手机在拍摄时直接写出的 167 份 DNG，全部能打开并按默认设置显影，其中 99 份带主预览，均能提取。将 `raw` 与 Adobe DNG SDK 1.7.1 的 `-ignoreEnhanced -1` 输出逐值比较，165 份的全幅原值完全相同。表中分数按文件计，尺寸为主图存储宽高，LJPEG 指无损 JPEG。

At default settings, the native CLI ([ec4e2e0](https://github.com/molang163/moondng/commit/ec4e2e04d1519244768914797f68149212f33224)) opened and developed all 167 DNGs saved at capture time by camera apps on 112 phones and extracted all 99 available primary previews. In 165 files, `raw` matched Adobe DNG SDK 1.7.1 (`-ignoreEnhanced -1`) at every sample. Fractions count files per model, dimensions give the stored width and height, and LJPEG means lossless JPEG.

<details>
<summary>Apple · 16 款 / 16 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| Apple iPhone 6s Plus | Bayer · 16-bit · LJPEG · 4032×3024 | 1/1 | 1/1 | [raw.pixls.us #915](https://raw.pixls.us/) |
| Apple iPhone 7 Plus | Bayer · 16-bit · LJPEG · 4032×3024 | 1/1 | 1/1 | [raw.pixls.us #939](https://raw.pixls.us/) |
| Apple iPhone 8 | Bayer · 16-bit · LJPEG · 4032×3024 | 1/1 | 1/1 | [raw.pixls.us #2835](https://raw.pixls.us/) |
| Apple iPhone 11 | Bayer · 16-bit · LJPEG · 4032×3024 | 1/1 | 1/1 | [LibRaw](https://www.libraw.org/node/2679) |
| Apple iPhone 12 mini | Bayer · 16-bit · LJPEG · 4032×3024 | 1/1 | 1/1 | [Adobe #908031](https://community.adobe.com/questions-680/adaptative-color-profile-not-working-908031) |
| Apple iPhone 12 Pro | Bayer · 16-bit · LJPEG · 4032×3024<br>LinearRaw · 12-bit · LJPEG · 4032×3024 | 2/2 | 2/2 | [raw.pixls.us #4264](https://raw.pixls.us/)<br>[PIXLS #45186/1](https://discuss.pixls.us/t/45186/1) |
| Apple iPhone 12 Pro Max | LinearRaw · 12-bit · LJPEG · 4032×3024 | 2/2 | 2/2 | [darktable #9725](https://github.com/darktable-org/darktable/issues/9725)<br>[ImageMagick #5326](https://github.com/ImageMagick/ImageMagick/issues/5326) |
| Apple iPhone 13 | Bayer · 16-bit · LJPEG · 4032×3024 | 1/1 | 1/1 | [darktable #19464](https://github.com/darktable-org/darktable/issues/19464) |
| Apple iPhone 13 Pro Max | Bayer · 16-bit · LJPEG · 4032×3024 | 2/2 | 2/2 | [PIXLS #50470/6](https://discuss.pixls.us/t/50470/6)<br>[PIXLS #45221/7](https://discuss.pixls.us/t/45221/7) |
| Apple iPhone 15 Pro | LinearRaw · 10-bit · LJPEG · 4032×3024 | 2/2 | 2/2 | [ImageMagick #5183](https://github.com/ImageMagick/ImageMagick/issues/5183#issuecomment-1895959739)<br>[immich #12600](https://github.com/immich-app/immich/issues/12600) |
| Apple iPhone 15 Pro Max | LinearRaw · 10-bit · LJPEG · 4032×3024 | 1/1 | 1/1 | [JuzaPhoto](https://www.juzaphoto.com/topic2.php?l=en&show=10&t=5104019) |
| Apple iPhone 16 Pro | LinearRaw · 10-bit · LJPEG · 8064×6048 | 1/1 | 1/1 | [Adobe #931669](https://community.adobe.com/questions-680/color-temp-adjustments-broken-on-proraw-files-931669) |
| Apple iPhone 16 Pro Max | LinearRaw · 10-bit · LJPEG · 4032×3024 | 2/2 | 2/2 | [darktable #18791](https://github.com/darktable-org/darktable/issues/18791)<br>[chromaforge #1391](https://github.com/emmertex/chromaforge/issues/1391) |
| Apple iPhone 17 Pro Max | Bayer · 16-bit · LJPEG · 4224×3024<br>LinearRaw · 10-bit · LJPEG · 4032×3024<br>LinearRaw · 10-bit · JPEG XL · 4032×3024 | 4/4 | 4/4 | [LibRaw #723](https://github.com/LibRaw/LibRaw/issues/723)<br>[Adobe #907947](https://community.adobe.com/announcements-678/p-introducing-the-project-indigo-camera-app-907947/index7.html)<br>[PIXLS #57830/1](https://discuss.pixls.us/t/57830/1) |
| Apple iPhone SE | Bayer · 16-bit · LJPEG · 4032×3024 | 1/1 | 1/1 | [raw.pixls.us #1207](https://raw.pixls.us/) |
| Apple iPhone XS | Bayer · 16-bit · LJPEG · 4032×3024 | 1/1 | 1/1 | [raw.pixls.us #3372](https://raw.pixls.us/) |

</details>

<details>
<summary>ASUS · 2 款 / 2 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| ASUS ZenFone 4 | Bayer · 16-bit · Uncompressed · 3916×2936 | 1/1 | 1/1 | [raw.pixls.us #2915](https://raw.pixls.us/) |
| ASUS ZenFone 6 | Bayer · 16-bit · Uncompressed · 4224×3136 | 1/1 | 1/1 | [raw.pixls.us #3418](https://raw.pixls.us/) |

</details>

<details>
<summary>bq · 1 款 / 1 model</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| bq Aquaris U Plus | Bayer · 16-bit · Uncompressed · 4640×3480 | 1/1 | 1/1 | [raw.pixls.us #3489](https://raw.pixls.us/) |

</details>

<details>
<summary>Fairphone · 2 款 / 2 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| Fairphone 3 | Bayer · 16-bit · Uncompressed · 4032×3024 | 1/1 | 1/1 | [PIXLS #32178/19](https://discuss.pixls.us/t/32178/19) |
| Fairphone 4 | Bayer · 16-bit · Uncompressed · 4000×3000 | 1/1 | 1/1 | [PIXLS #27296/76](https://discuss.pixls.us/t/27296/76) |

</details>

<details>
<summary>Google · 14 款 / 14 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| Google Nexus 5X | Bayer · 16-bit · Uncompressed · 4080×3028 | 1/1 | 1/1 | [raw.pixls.us #1110](https://raw.pixls.us/) |
| Google Nexus 6 | Bayer · 16-bit · Uncompressed · 4208×3120 | 1/1 | 1/1 | [raw.pixls.us #1103](https://raw.pixls.us/) |
| Google Pixel 2 XL | Bayer · 16-bit · Uncompressed · 4032×3032 | 1/1 | 1/1 | [raw.pixls.us #2206](https://raw.pixls.us/) |
| Google Pixel 3a | Bayer · 16-bit · LJPEG · 4032×3024 | 1/1 | 1/1 | [raw.pixls.us #3496](https://raw.pixls.us/) |
| Google Pixel 4 XL | Bayer · 16-bit · LJPEG · 3700×2774, 4032×3024 | 2/2 | 2/2 | [raw.pixls.us #3502](https://raw.pixls.us/)<br>[PIXLS #33942/26](https://discuss.pixls.us/t/33942/26) |
| Google Pixel 4a | Bayer · 16-bit · LJPEG · 4032×3024 | 1/1 | 1/1 | [raw.pixls.us #4176](https://raw.pixls.us/) |
| Google Pixel 6 | Bayer · 16-bit · LJPEG · 4080×3072 | 1/1 | 1/1 | [PIXLS #43292/1](https://discuss.pixls.us/t/43292/1) |
| Google Pixel 6 Pro | Bayer · 16-bit · LJPEG · 4080×3072 | 1/1 | 1/1 | [raw.pixls.us #5961](https://raw.pixls.us/) |
| Google Pixel 6a | Bayer · 16-bit · LJPEG · 4032×3024 | 1/1 | 1/1 | [PIXLS #27296/95](https://discuss.pixls.us/t/27296/95) |
| Google Pixel 7 | Bayer · 16-bit · LJPEG · 2606×1954 | 1/1 | 1/1 | [PIXLS #38455/1](https://discuss.pixls.us/t/38455/1) |
| Google Pixel 7 Pro | Bayer · 16-bit · LJPEG · 3882×2924 | 1/1 | 1/1 | [raw.pixls.us #6168](https://raw.pixls.us/) |
| Google Pixel 8 Pro | Bayer · 16-bit · LJPEG · 8160×6144 | 1/1 | 1/1 | [raw.pixls.us #7751](https://raw.pixls.us/) |
| Google Pixel 9 Pro XL | Bayer · 16-bit · LJPEG · 4080×3072 | 2/2 | 2/2 | [TuttoAndroid](https://www.tuttoandroid.net/speciale/confronti/migliori-camera-phone-2025-1078889/) |
| Google Pixel 10 Pro | Bayer · 16-bit · LJPEG · 4080×3072 | 4/4 | 4/4 | [Reddit 1n3u9y4](https://www.reddit.com/r/Android/comments/1n3u9y4/) |

</details>

<details>
<summary>HONOR · 5 款 / 5 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| HONOR 6A | Bayer · 16-bit · Uncompressed · 4208×3120 | 1/1 | 1/1 | [raw.pixls.us #1877](https://raw.pixls.us/) |
| HONOR 7A | Bayer · 16-bit · Uncompressed · 4208×3120 | 1/1 | 1/1 | [raw.pixls.us #2919](https://raw.pixls.us/) |
| HONOR 8 | Bayer · 16-bit · Uncompressed · 3968×2976 | 1/1 | 1/1 | [raw.pixls.us #2597](https://raw.pixls.us/) |
| HONOR 10 Lite | Bayer · 16-bit · Uncompressed · 4160×3120 | 1/1 | 1/1 | [raw.pixls.us #3108](https://raw.pixls.us/) |
| HONOR Magic7 Pro | Bayer · 16-bit · Uncompressed · 4096×3072 | 2/2 | 2/2 | [TuttoAndroid](https://www.tuttoandroid.net/speciale/confronti/migliori-camera-phone-2025-1078889/) |

</details>

<details>
<summary>HTC · 1 款 / 1 model</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| HTC 10 | Bayer · 16-bit · Uncompressed · 4104×3046 | 1/1 | 1/1 | [raw.pixls.us #1265](https://raw.pixls.us/) |

</details>

<details>
<summary>Huawei · 13 款 / 13 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| Huawei Mate 8 | Bayer · 16-bit · Uncompressed · 4608×3456 | 1/1 | 1/1 | [raw.pixls.us #3128](https://raw.pixls.us/) |
| Huawei Mate 10 Pro | Bayer · 16-bit · Uncompressed · 3968×2976 | 1/1 | 1/1 | [raw.pixls.us #2293](https://raw.pixls.us/) |
| Huawei Mate 20 lite | Bayer · 16-bit · Uncompressed · 5120×3840 | 1/1 | 1/1 | [raw.pixls.us #3616](https://raw.pixls.us/) |
| Huawei P8 lite (2017) | Bayer · 16-bit · Uncompressed · 3968×2976 | 1/1 | 1/1 | [raw.pixls.us #2457](https://raw.pixls.us/) |
| Huawei P9 | Bayer · 16-bit · Uncompressed · 3968×2976 | 2/2 | 2/2 | [raw.pixls.us #1093, #1822](https://raw.pixls.us/) |
| Huawei P10 | Bayer · 16-bit · Uncompressed · 3968×2976 | 1/1 | 1/1 | [raw.pixls.us #2408](https://raw.pixls.us/) |
| Huawei P10 lite | Bayer · 16-bit · Uncompressed · 3968×2976 | 1/1 | 1/1 | [raw.pixls.us #2525](https://raw.pixls.us/) |
| Huawei P10 Plus | Bayer · 16-bit · Uncompressed · 3968×2976 | 1/1 | 1/1 | [raw.pixls.us #2601](https://raw.pixls.us/) |
| Huawei P20 | Bayer · 16-bit · Uncompressed · 3968×2976 | 2/2 | 2/2 | [raw.pixls.us #3084, #3127](https://raw.pixls.us/) |
| Huawei P20 lite | Bayer · 16-bit · Uncompressed · 4608×3456 | 1/1 | 1/1 | [raw.pixls.us #4099](https://raw.pixls.us/) |
| Huawei P20 Pro | Bayer · 16-bit · Uncompressed · 7296×5472 | 1/1 | 1/1 | [raw.pixls.us #3472](https://raw.pixls.us/) |
| Huawei P30 Pro | Bayer · 16-bit · Uncompressed · 3264×2448, 5120×3840, 7296×5472 | 5/5 | 5/5 | [raw.pixls.us #3060](https://raw.pixls.us/)<br>[PIXLS #33151/1](https://discuss.pixls.us/t/33151/1)<br>[exiv2 #1054](https://github.com/Exiv2/exiv2/issues/1054) |
| Huawei Pura 70 Pro | Bayer · 16-bit · Uncompressed · 4096×3072 | 1/1 | 1/1 | [4PDA](https://4pda.to/forum/index.php?showtopic=1088659&st=4080) |

</details>

<details>
<summary>LG · 5 款 / 5 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| LG G3 | Bayer · 16-bit · Uncompressed · 4164×3120 | 1/1 | 1/1 | [raw.pixls.us #1607](https://raw.pixls.us/) |
| LG G4 | Bayer · 10-bit · Uncompressed · 5312×2988 | 1/1 | 1/1 | [raw.pixls.us #1043](https://raw.pixls.us/) |
| LG G5 | Bayer · 16-bit · Uncompressed · 3264×2448 | 1/1 | 1/1 | [raw.pixls.us #3864](https://raw.pixls.us/) |
| LG G6 | Bayer · 10-bit · Uncompressed · 4160×3120 | 1/1 | 1/1 | [raw.pixls.us #2685](https://raw.pixls.us/) |
| LG V20 | Bayer · 10-bit · Uncompressed · 4656×3492<br>Bayer · 16-bit · Uncompressed · 4656×3492 | 4/4 | 4/4 | [raw.pixls.us #1193, #1677, #1950, #3600](https://raw.pixls.us/) |

</details>

<details>
<summary>Motorola · 3 款 / 3 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| Motorola moto g 5G (2022) | Bayer · 16-bit · Uncompressed · 4080×3072 | 1/1 | 1/1 | [PIXLS #45620/1](https://discuss.pixls.us/t/45620/1) |
| Motorola Moto G (5S) Plus | Bayer · 16-bit · Uncompressed · 4208×3120 | 1/1 | 1/1 | [raw.pixls.us #2456](https://raw.pixls.us/) |
| Motorola moto g(7) play | Bayer · 16-bit · Uncompressed · 4208×3120 | 1/1 | 1/1 | [raw.pixls.us #3554](https://raw.pixls.us/) |

</details>

<details>
<summary>Nokia · 2 款 / 2 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| Nokia 7 plus | Bayer · 16-bit · Uncompressed · 4032×3024 | 1/1 | 1/1 | [raw.pixls.us #3232](https://raw.pixls.us/) |
| Nokia Lumia 930 | Bayer · 10-bit · Uncompressed · 5376×3024 | 1/1 | 1/1 | [raw.pixls.us #2916](https://raw.pixls.us/) |

</details>

<details>
<summary>OnePlus · 7 款 / 7 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| OnePlus 5 | Bayer · 16-bit · Uncompressed · 4656×3496 | 1/1 | 1/1 | [raw.pixls.us #2130](https://raw.pixls.us/) |
| OnePlus 6 | Bayer · 16-bit · Uncompressed · 4656×3496 | 1/1 | 1/1 | [raw.pixls.us #4128](https://raw.pixls.us/) |
| OnePlus 10 Pro 5G | Bayer · 16-bit · Uncompressed · 4080×3072 | 1/1 | 1/1 | [PIXLS #35074/13](https://discuss.pixls.us/t/35074/13) |
| OnePlus 13 | Bayer · 16-bit · Uncompressed · 4096×3072 | 1/1 | 1/1 | [TuttoAndroid](https://www.tuttoandroid.net/speciale/confronti/migliori-camera-phone-2025-1078889/) |
| OnePlus A3003 | Bayer · 16-bit · Uncompressed · 4656×3496 | 1/1 | 1/1 | [raw.pixls.us #1328](https://raw.pixls.us/) |
| OnePlus Nord | Bayer · 16-bit · LJPEG · 4000×3000 | 2/2 | 2/2 | [PIXLS #27296/21](https://discuss.pixls.us/t/27296/21)<br>[PIXLS #25660/15](https://discuss.pixls.us/t/25660/15) |
| OnePlus One | Bayer · 10-bit · Uncompressed · 4212×3120 | 1/1 | 1/1 | [raw.pixls.us #1372](https://raw.pixls.us/) |

</details>

<details>
<summary>OPPO · 2 款 / 2 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| OPPO Find X8 Pro | Bayer · 16-bit · Uncompressed · 4096×3072 | 2/2 | 2/2 | [TuttoAndroid](https://www.tuttoandroid.net/speciale/confronti/migliori-camera-phone-2025-1078889/) |
| OPPO Find X9 Ultra | Bayer · 16-bit · LJPEG · 4096×3072 | 1/1 | 1/1 | [TuttoAndroid](https://www.tuttoandroid.net/speciale/confronti/vivo-x300-ultra-vs-oppo-find-x9-ultra-vs-xiaomi-17-ultra-il-confronto-tra-i-veri-camera-phone-2026-1150819) |

</details>

<details>
<summary>POCO · 4 款 / 4 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| POCO M3 | Bayer · 16-bit · Uncompressed · 4000×3000 | 1/1 | 1/1 | [raw.pixls.us #4233](https://raw.pixls.us/) |
| POCO X2 | Bayer · 16-bit · Uncompressed · 4624×3472 | 1/1 | 1/1 | [PIXLS #24854/6](https://discuss.pixls.us/t/24854/6) |
| POCO X4 Pro 5G | Bayer · 16-bit · Uncompressed · 4000×3000 | 1/1 | 1/1 | [PIXLS #54735/1](https://discuss.pixls.us/t/54735/1) |
| POCO X8 Pro | Bayer · 16-bit · Uncompressed · 4096×3072 | 1/1 | 1/1 | [PIXLS #59713/1](https://discuss.pixls.us/t/59713/1) |

</details>

<details>
<summary>realme · 1 款 / 1 model</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| realme 3 Pro | Bayer · 16-bit · Uncompressed · 4656×3496 | 1/1 | 1/1 | [raw.pixls.us #3466](https://raw.pixls.us/) |

</details>

<details>
<summary>Samsung · 22 款 / 22 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| Samsung Galaxy S7 | Bayer · 16-bit · Uncompressed · 4032×2268, 4032×3024 | 3/3 | 3/3 | [raw.pixls.us #2190, #2619, #3818](https://raw.pixls.us/) |
| Samsung Galaxy S7 edge | Bayer · 16-bit · Uncompressed · 4032×2268 | 1/1 | 1/1 | [raw.pixls.us #1297](https://raw.pixls.us/) |
| Samsung Galaxy S8 | Bayer · 16-bit · Uncompressed · 4032×2268, 4032×3024 | 2/2 | 2/2 | [raw.pixls.us #1815, #2645](https://raw.pixls.us/) |
| Samsung Galaxy S8+ | Bayer · 16-bit · Uncompressed · 4032×3024 | 1/1 | 1/1 | [raw.pixls.us #2310](https://raw.pixls.us/) |
| Samsung Galaxy S9 | Bayer · 16-bit · Uncompressed · 4032×3024 | 1/1 | 1/1 | [raw.pixls.us #3563](https://raw.pixls.us/) |
| Samsung Galaxy S9+ | Bayer · 16-bit · Uncompressed · 4032×3024 | 1/1 | 1/1 | [raw.pixls.us #2738](https://raw.pixls.us/) |
| Samsung Galaxy S10 | Bayer · 16-bit · Uncompressed · 4032×3024 | 1/1 | 1/1 | [raw.pixls.us #3552](https://raw.pixls.us/) |
| Samsung Galaxy S21 | Bayer · 16-bit · Uncompressed · 4032×3024<br>LinearRaw · 16-bit · LJPEG · 4032×3024 | 2/2 | 2/2 | [PIXLS #28692/3](https://discuss.pixls.us/t/28692/3)<br>[PIXLS #28692/8](https://discuss.pixls.us/t/28692/8) |
| Samsung Galaxy S21 Ultra | LinearRaw · 16-bit · LJPEG · 4000×3000 | 1/1 | 1/1 | [raw.pixls.us #6728](https://raw.pixls.us/) |
| Samsung Galaxy S22 | LinearRaw · 12-bit · LJPEG · 3648×2736, 4032×3024<br>LinearRaw · 16-bit · LJPEG · 4000×3000<br>LinearRaw · 16-bit · JPEG XL · 4000×3000 | 6/6 | 6/6 | [raw.pixls.us #6625, #7783](https://raw.pixls.us/)<br>[PIXLS #42514/1](https://discuss.pixls.us/t/42514/1)<br>[immich #31829](https://github.com/immich-app/immich/issues/31829)<br>[PIXLS #56264/8](https://discuss.pixls.us/t/56264/8) |
| Samsung Galaxy S22 Ultra | Bayer · 16-bit · Uncompressed · 4000×3000<br>LinearRaw · 12-bit · LJPEG · 4000×2252<br>LinearRaw · 16-bit · LJPEG · 4000×3000 | 7/7 | 7/7 | [raw.pixls.us #6261](https://raw.pixls.us/)<br>[rawspeed #403](https://github.com/darktable-org/rawspeed/issues/403)<br>[PIXLS #36544/6](https://discuss.pixls.us/t/36544/6) |
| Samsung Galaxy S23 | LinearRaw · 12-bit · LJPEG · 4000×2252<br>LinearRaw · 14-bit · LJPEG · 8160×6120 | 2/2 | 2/2 | [raw.pixls.us #6697, #6734](https://raw.pixls.us/) |
| Samsung Galaxy S23 FE | Bayer · 16-bit · Uncompressed · 4080×3060 | 1/1 | 1/1 | [PIXLS #48350/1](https://discuss.pixls.us/t/48350/1) |
| Samsung Galaxy S23 Ultra | LinearRaw · 12-bit · LJPEG · 3648×2736<br>LinearRaw · 14-bit · LJPEG · 8160×6120 | 2/2 | 2/2 | [raw.pixls.us #6758, #7104](https://raw.pixls.us/) |
| Samsung Galaxy S23+ | LinearRaw · 14-bit · LJPEG · 8160×6120 | 1/1 | 1/1 | [raw.pixls.us #7150](https://raw.pixls.us/) |
| Samsung Galaxy S24 | LinearRaw · 14-bit · JPEG XL · 8160×6120<br>LinearRaw · 16-bit · JPEG XL · 4000×3000, 5712×4284 | 7/7 | 7/7 | [RawDB](https://rawdb.dnglab.org/sets/Samsung/S24) |
| Samsung Galaxy S24 Ultra | LinearRaw · 14-bit · JPEG XL · 8152×6112<br>LinearRaw · 16-bit · JPEG XL · 4000×3000 | 2/2 | 2/2 | [ImageMagick #8387](https://github.com/ImageMagick/ImageMagick/issues/8387) |
| Samsung Galaxy S24+ | LinearRaw · 16-bit · JPEG XL · 5712×4284 | 1/1 | 1/1 | [greycard #457](https://github.com/jessolmstead/greycard/issues/457) |
| Samsung Galaxy S25 | LinearRaw · 12-bit · LJPEG · 8160×6120 | 1/1 | 1/1 | [RawDB](https://rawdb.dnglab.org/sets/Samsung/Galaxy%20S25) |
| Samsung Galaxy S25 Ultra | LinearRaw · 12-bit · LJPEG · 4000×3000<br>LinearRaw · 16-bit · JPEG XL · 5712×4284 | 3/3 | 2/3<br>JPEG XL · 37,657 / 73,410,624 个值相差 1 / samples off by 1 | [Reddit 1wyz33v](https://www.reddit.com/r/snapseed/comments/1wyz33v/)<br>[TuttoAndroid](https://www.tuttoandroid.net/speciale/confronti/migliori-camera-phone-2025-1078889/) |
| Samsung Galaxy S26 Ultra | LinearRaw · 12-bit · LJPEG · 2736×2736<br>LinearRaw · 16-bit · JPEG XL · 4000×3000 | 2/2 | 2/2 | [Reddit 1xm3v7u](https://www.reddit.com/r/Astro_mobile/comments/1xm3v7u/)<br>[PIXLS #59401/1](https://discuss.pixls.us/t/59401/1) |
| Samsung Galaxy Z Fold4 | LinearRaw · 12-bit · JPEG XL · 4000×3000 | 1/1 | 0/1<br>SDK 输出缩回 12 位后全同 / Exact after rescaling SDK output to 12 bits | [Adobe #930954](https://community.adobe.com/questions-680/p-samsung-expert-raw-dng-output-shows-green-over-exposed-photo-in-lightroom-930954) |

</details>

<details>
<summary>vivo · 2 款 / 2 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| vivo X200 Pro | Bayer · 16-bit · Uncompressed · 4000×3000, 8000×6000 | 2/2 | 2/2 | [TuttoAndroid](https://www.tuttoandroid.net/speciale/confronti/migliori-camera-phone-2025-1078889/) |
| vivo X300 Ultra | Bayer · 16-bit · Uncompressed · 4080×3064 | 1/1 | 1/1 | [TuttoAndroid](https://www.tuttoandroid.net/speciale/confronti/vivo-x300-ultra-vs-oppo-find-x9-ultra-vs-xiaomi-17-ultra-il-confronto-tra-i-veri-camera-phone-2026-1150819) |

</details>

<details>
<summary>Xiaomi · 10 款 / 10 models</summary>

| 品牌与机型 / Phone | 主图 / RAW (W×H) | 读取并显影 / Developed | 原值全同 / SDK match | 来源 / Source |
| --- | --- | ---: | ---: | --- |
| Xiaomi 14 Ultra | Bayer · 16-bit · LJPEG · 4096×3072 | 3/3 | 3/3 | [TuttoAndroid](https://www.tuttoandroid.net/speciale/approfondimenti/xiaomi-14-ultra-prova-fotografica-1049370/)<br>[4PDA](https://4pda.to/forum/index.php?showtopic=1082993&st=1380) |
| Xiaomi 15 Ultra | Bayer · 16-bit · LJPEG · 4096×3072 | 1/1 | 1/1 | [JuzaPhoto](https://www.juzaphoto.com/topic2.php?l=en&show=2&t=5003331) |
| Xiaomi 17 Ultra | Bayer · 16-bit · LJPEG · 4080×3072 | 1/1 | 1/1 | [TuttoAndroid](https://www.tuttoandroid.net/speciale/confronti/vivo-x300-ultra-vs-oppo-find-x9-ultra-vs-xiaomi-17-ultra-il-confronto-tra-i-veri-camera-phone-2026-1150819) |
| Xiaomi Mi 8 | Bayer · 16-bit · LJPEG · 4032×2268 | 1/1 | 1/1 | [raw.pixls.us #3662](https://raw.pixls.us/) |
| Xiaomi Mi 9 Lite | Bayer · 16-bit · Uncompressed · 4000×3000 | 1/1 | 1/1 | [raw.pixls.us #3816](https://raw.pixls.us/) |
| Xiaomi Mi 11 Ultra | Bayer · 16-bit · Uncompressed · 4080×3072 | 1/1 | 1/1 | [Gallery #239](https://github.com/FossifyOrg/Gallery/issues/239) |
| Xiaomi Mi Max | Bayer · 10-bit · Uncompressed · 4672×3504 | 1/1 | 1/1 | [raw.pixls.us #3973](https://raw.pixls.us/) |
| Xiaomi Redmi Note 4G | Bayer · 10-bit · Uncompressed · 4208×3120 | 1/1 | 1/1 | [raw.pixls.us #3974](https://raw.pixls.us/) |
| Xiaomi Redmi Note 7 | Bayer · 16-bit · Uncompressed · 4000×3000 | 1/1 | 1/1 | [raw.pixls.us #3228](https://raw.pixls.us/) |
| Xiaomi Redmi Note 8T | Bayer · 16-bit · Uncompressed · 4000×3000 | 1/1 | 1/1 | [raw.pixls.us #4003](https://raw.pixls.us/) |

</details>

## Converted DNGs · 经转换器生成的 DNG

This is a separate survey of [CC0 source files](https://raw.pixls.us/) converted by [dnglab 0.9.0](https://github.com/dnglab/dnglab/releases/tag/v0.9.0). The two raw comparisons answer different questions. Does moondng read the **DNG** exactly as LibRaw and Adobe do? How do those values compare with LibRaw unpacking the **original camera file**? Only the first checks moondng’s DNG decoder.

这批由 dnglab 把相机原片转成 DNG，单独计数。同一机型可能也在前面的历史清单里。样片编号指向 [raw.pixls.us 清单](https://raw.pixls.us/json/getrepository.php?set=all)中的原片，逐份校验 SHA-256，转换时关闭嵌入原片。结果只覆盖列出的文件和拍摄模式。

用 moondng 原生 CLI（`42b9030`，#1307、#1351、#1746、#1981、#2338、#2465、#4883 的成片用 D55 回退修复版 `95e22a3` 的 Wasm CLI 复测）、LibRaw 0.22.3、Adobe DNG SDK 1.7.1（2835）核对了 **18 个品牌、43 款机型、43 份 DNG**。三方读取的 **467,270,640 个采样值全部一致**。另外与 LibRaw 直接解包相机原片对照，25 份逐值相同，16 份有数值差异，1 份尺寸或通道数不同，1 份原片无法用本机 LibRaw 解包。

“原片编号”列的位深取自样片库的拍摄模式，未注明的留空。“排列”列显示 DNG 主图的滤阵或通道和存储位深。转换可能改变位深，例如 8 位 KDC 转成白电平 255 的 16 位 DNG。

“DNG”列是三方逐值对照的差异数 / 总数，“原片”列是直接读原片时的差异数 / 最大绝对差。最后一列是成片对 Adobe 的块误差中位数 / p95（0–255），方法见下。

| Brand / 品牌 | Model / 机型 | 原片编号 | 份数 | 排列 | DNG | 原片 | RGB |
| --- | --- | --- | ---: | --- | ---: | ---: | ---: |
| ARRI | `ALEXA Mini` | #3497 ARI | 1 | BGGR 16b | 0 / 7,539,648 | LibRaw 无法解包 | 0.0030 / 0.0046 |
| Canon | `EOS 40D` | #2102 CR2 | 1 | RGB 16b | 0 / 7,558,272 | 7,558,272 / 25100 | 0.0078 / 0.0106 |
| Canon | `EOS D30` | #1307 CRW | 1 | RGGB 16b | 0 / 3,238,144 | 相同 | 0.0078 / 0.0241 |
| Canon | `EOS Digital Rebel XT` | #1230 CR2 | 1 | RGGB 16b | 0 / 8,185,248 | 相同 | 0.0127 / 0.0235 |
| Canon | `EOS R6` | #4659 CR3 | 1 | RGGB 16b | 0 / 8,551,424 | 相同 | 0.0056 / 0.0126 |
| Canon | `EOS-1D` | #1958 TIF | 1 | GRBG 16b | 0 / 4,148,352 | 相同 | 0.0029 / 0.0079 |
| Canon | `PowerShot A640` | #1981 CRW 10b | 1 | RGGB 16b | 0 / 10,356,192 | 相同 | 0.0110 / 0.0170 |
| Canon | `PowerShot G1` | #2073 CRW | 1 | CYGM 16b | 0 / 3,344,640 | 相同 | 0.0163 / 0.0446 |
| Canon | `PowerShot G5` | #1746 CRW | 1 | RGGB 16b | 0 / 5,258,496 | 相同 | 0.0187 / 0.0231 |
| Epson | `R-D1` | #2680 ERF 12b | 1 | RGGB 16b | 0 / 6,152,960 | 相同 | 0.0064 / 0.0125 |
| Fujifilm | `FinePix S5000` | #2726 RAF | 1 | RGB 16b | 0 / 19,077,120 | 通道不同 | 0.0018 / 0.0091 |
| Fujifilm | `X-S10` | #4190 RAF 14b | 1 | X-Trans 16b | 0 / 26,697,888 | 相同 | 0.7332 / 1.4063 |
| Hasselblad | `H4D-H3D` | #2851 3FR 16b | 1 | RGGB 16b | 0 / 39,621,472 | 相同 | 0.0024 / 0.0095 |
| Hasselblad | `Lunar` | #4051 ARW 12b | 1 | RGGB 16b | 0 / 24,337,152 | 17,640,577 / 2 | 0.0091 / 0.0241 |
| Kodak | `DC120` | #2338 KDC 8b | 1 | GRBG 16b | 0 / 827,648 | 相同 | 0.0336 / 0.3164 |
| Kodak | `DCS520C` | #2573 TIF 12b | 1 | GRBG 16b | 0 / 2,013,760 | 1,435,042 / 15 | 0.0048 / 0.0097 |
| Kodak | `DCS760C` | #1347 DCR 12b | 1 | GRBG 16b | 0 / 6,128,640 | 6,128,640 / 1 | 0.0045 / 0.0103 |
| Kodak | `EOS DCS 3` | #2465 TIF 8b | 1 | GRBG 16b | 0 / 1,310,720 | 1,217,430 / 23 | 0.0108 / 0.0176 |
| Leaf | `Aptus 22` | #3196 MOS 16b | 1 | RGGB 16b | 0 / 21,418,752 | 相同 | 0.0019 / 0.0204 |
| Leaf | `Credo 40` | #2014 IIQ | 1 | RGGB 16b | 0 / 40,811,392 | 40,811,389 / 1170 | 0.0126 / 0.0206 |
| Leica | `D-LUX 5` | #2811 RWL | 1 | GRBG 16b | 0 / 8,173,872 | 相同 | 0.0039 / 0.0149 |
| Minolta | `DiMAGE 5` | #7795 MRW | 1 | RGGB 16b | 0 / 3,174,464 | 相同 | 0.0041 / 0.0074 |
| Nikon | `Coolpix P1000` | #3381 NRW 12b | 1 | RGGB 16b | 0 / 16,045,280 | 相同 | 0.0043 / 0.0069 |
| Nikon | `D1H` | #5364 NEF 12b | 1 | BGGR 16b | 0 / 2,663,888 | 相同 | 0.0049 / 0.0103 |
| Nikon | `D1X` | #1785 NEF 12b | 1 | BGGR 16b | 0 / 5,333,072 | 4,038,199 / 6 | 0.0349 / 0.1802 |
| Nikon | `D2H` | #5227 NEF 12b | 1 | GBRG 16b | 0 / 4,113,408 | 3,418,982 / 8 | 0.0027 / 0.0153 |
| Nikon | `D40` | #3618 NEF 12b | 1 | BGGR 16b | 0 / 6,122,560 | 4,941,920 / 8 抖动 | 0.0035 / 0.0100 |
| Nikon | `D50` | #1282 NEF 12b | 1 | BGGR 16b | 0 / 6,122,560 | 4,742,380 / 7 抖动 | 0.0055 / 0.0122 |
| Nikon | `D70` | #2060 NEF 12b | 1 | BGGR 16b | 0 / 6,122,560 | 4,731,007 / 8 抖动 | 0.0044 / 0.0126 |
| Nikon | `D70s` | #1117 NEF 12b | 1 | BGGR 16b | 0 / 6,122,560 | 4,995,730 / 7 抖动 | 0.0064 / 0.0149 |
| Olympus | `E-10` | #5424 ORF 16b | 1 | RGGB 16b | 0 / 3,799,104 | 3,799,104 / 2481 | 0.0041 / 0.0092 |
| Olympus | `E-M5 Mark II` | #2857 ORI 16b | 1 | RGGB 16b | 0 / 16,110,080 | 相同 | 0.0051 / 0.0158 |
| OM Digital Solutions | `TG-7` | #6946 ORF 16b | 1 | GRBG 16b | 0 / 12,184,640 | 相同 | 0.0034 / 0.0135 |
| Panasonic | `DMC-LX7` | #7008 RW2 | 1 | GRBG 16b | 0 / 2,015,104 | 相同 | 0.0064 / 0.0122 |
| Pentax | `K10D` | #2239 PEF 12b | 1 | RGGB 16b | 0 / 10,328,064 | 相同 | 0.0069 / 0.0126 |
| Phase One | `IQ140` | #2023 TIF | 1 | RGGB 16b | 0 / 10,363,904 | 10,363,099 / 1178 | 0.0021 / 0.0084 |
| Phase One | `P40+` | #8010 IIQ | 1 | RGGB 16b | 0 / 10,363,904 | 10,363,844 / 65508 | 0.0074 / 0.0201 |
| Samsung | `GX-1L` | #8115 PEF 12b | 1 | RGGB 16b | 0 / 6,152,960 | 相同 | 0.0046 / 0.0082 |
| Samsung | `NX500` | #3668 SRW 12b | 1 | GRBG 16b | 0 / 28,166,656 | 相同 | 0.0040 / 0.0072 |
| Sinar | `eVolution 75` | #6942 STI 16b | 1 | GRBG 16b | 0 / 33,286,656 | 相同 | 0.0113 / 0.0289 |
| Sony | `DSC-F828` | #1351 SRF | 1 | RGBC 16b | 0 / 8,265,600 | 相同 | 0.0452 / 0.6635 |
| Sony | `DSC-R1` | #3221 SR2 14b | 1 | GRBG 16b | 0 / 10,390,272 | 相同 | 0.0056 / 0.0311 |
| Sony | `ILCE-7S` | #1582 ARW 14b | 1 | RGGB 16b | 0 / 5,271,552 | 3,832,143 / 8 | 0.0040 / 0.0151 |

以下文件的扩展名虽然不是 `.dng`，但原片已经有 DNGVersion 标签。改写结果单列，不计入上表。

| 品牌与机型 | 原片编号 | 原片版本 | 改写后排列 | DNG | 原片 | RGB |
| --- | --- | --- | --- | ---: | ---: | ---: |
| GoPro `HERO5 Black` | #936 GPR 16b | 1.3.0.0 | RGGB 16b | 0 / 12,000,000 | LibRaw 无法解包 | 0.0176 / 0.1075 |
| Canon `PowerShot S2 IS` | #941 CR2 10b | 1.1.0.0 | RGGB 10b | 0 / 5,258,496 | 相同 | 0.0045 / 0.0084 |
| GoPro `HERO6 Black` | #2557 GPR 16b | 1.3.0.0 | RGGB 16b | 0 / 12,000,000 | LibRaw 无法解包 | 0.0218 / 0.0311 |
| GoPro `HERO7 Black` | #2908 GPR 16b | 1.3.0.0 | RGGB 16b | 0 / 12,000,000 | LibRaw 无法解包 | 0.0039 / 0.0135 |
| GoPro `HERO8 Black` | #3949 GPR 16b | 1.3.0.0 | RGGB 16b | 0 / 12,000,000 | LibRaw 无法解包 | 0.0047 / 0.0150 |
| Canon `Canon PowerShot A610` | #4811 CRW 10b | 1.3.0.0 | RGGB 10b | 0 / 5,258,496 | 相同 | 0.0026 / 0.2866 |
| GoPro `HERO10 Black` | #4883 GPR 16b | 1.3.0.0 | GBRG 16b | 0 / 23,251,968 | LibRaw 无法解包 | 0.0070 / 0.0189 |
| GoPro `FUSION` | #7371 GPR 16b | 1.3.0.0 | RGGB 16b | 0 / 9,312,000 | LibRaw 无法解包 | 0.0324 / 0.1829 |

以下是胶片扫描仪，单独对照，不计入上表的相机数。

- #4282 Nikon Coolscan IV ED。NEF 转为 RGB 16b，三方 DNG 差异 0 / 1,545,951，原片对照1,352,840 / 54784，成片中位数 / p95 为 0.0004 / 0.0011。LibRaw 把 8 位码扩展到 16 位，DNG 却保留 8 位的数值范围。逐点验证，原片右移 8 位后全相同。DNG 白电平为 65535，实测最大值仅 214，双方按这份 DNG 显影都会偏暗。
- #4269 Nikon Coolscan V ED。NEF 转为 RGB 16b，三方 DNG 差异 0 / 1,339,884，原片对照相同，成片中位数 / p95 为 0.0011 / 0.0024。

以下原片未能用 dnglab 0.9.0 转成 DNG，未计入上表。

- Sigma DP1（X3F，#1116）。缺少 TIFF Make 标签。
- Casio QV-11（CAM，#4140）。未找到对应解码器。
- Minolta RD 175（MDC，#4510）。未找到对应解码器。
- RaspberryPi RP_ov5647（RAW，#4199、#4197）。未找到对应解码器。
- GITUP GIT2（RAW，#738、#737）。未找到对应解码器。
- ImBack ImB35mm（RAW，#6785）。未找到对应解码器。
- Paralenz Dive Camera（RAW，#2167）。未找到对应解码器。
- SJCAM SJ6 LEGEND（RAW，#2201、#2200、#2199）。未找到对应解码器。
- Xiaomi Yi（RAW，#778）。未找到对应解码器。
- Xiro Xplorer V（RAW，#3130）。未找到对应解码器。
- Casio QV-5000SX（CAM，#4141）。未找到对应解码器。
- Nikon Z5_2（NEF，#7737、#7735）。不支持高效率压缩。
- Nikon Z5_2（NEF，#7742）。不支持高效率★压缩。

### 逐份说明

- **#941、#4811**。Canon PowerShot S2 IS 的 CR2 和 PowerShot A610 的 CRW 实际是 CHDK 写出的 DNG 1.1 和 1.3。两份原片各有 5,258,496 个 10 位采样，重写后都逐个相同。
- **#1307、#1746、#1981**。Canon EOS D30、PowerShot G5 和 PowerShot A640 也缺少拍摄白平衡。采用 D55 回退后，三份都能按默认白平衡显影。#1981 是 CHDK 的 10 位原始数据，转成 16 位 DNG 后白电平为 1023，10,356,192 个采样和原片相同。
- **#1347**。Kodak DCS760C 的 DCR 由 [LibRaw 直接查表](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/kodak_decoders.cpp#L420-L440)。[dnglab 的 DCR 解码](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/dcr.rs#L181-L198)以 0 初始化[抖动函数](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/bits.rs#L209-L249)，状态一直为 0，取每个表项的下界。本片 6,128,640 个值全部比直接查表低 1。
- **#1351**。Sony DSC-F828 的四色滤阵由红、青、绿、蓝组成。与 #2338 相同，转换后缺少拍摄白平衡。修复版输出 3264 × 2448，原片、DNG 和两套参照的 8,265,600 个值都相同。
- **#1785**。Nikon D1X 的旧式 MakerNote 存有 567 点线性化曲线。用种子 3473259 按 #5227 的方法重放抖动，5,333,072 个值全部吻合。
- **#2014、#2023**。Leaf Credo 40 的 IIQ Sv2 和 Phase One IQ140 的 IIQ Sv2 Sensor+ 都与 #8010 一样，在不同阶段做传感器校正。两份 DNG 的黑电平均为 0。与解包原片相比，最常见的差分别是 −1022（2,832,442 处）和 −1026（64,176 处）。
- **#2073**。Canon PowerShot G1 的 2 × 2 滤色阵列有绿、品红、黄、青四种颜色，白电平为 1023。CRW 与 DNG 的 3,344,640 个采样值逐个相同。
- **#2102**。Canon EOS 40D 的 sRAW2 存的是降采样的 YCbCr，两个解码器都先还原成 RGB。[dnglab](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/cr2.rs#L786-L860) 与 [LibRaw](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/decoders_dcraw.cpp#L723-L753) 的白平衡系数处理和定标不同，乘积分别右移 8 位和 10 位。实测第一个像素分别为 (3080, 3866, 1631) 和 (878, 1103, 465)，转换后的三方读数一致。
- **#2338**。Kodak DC120 的原片是 8 位 KDC，DNG 用 16 位存放，白电平仍为 255。DNG 没写拍摄白平衡，SDK 给出警告并使用 D55，原生版 `42b9030` 读对了全部采样，默认显影却报错。修复版输出 1280 × 960。另用一对 32 × 32 的测试图对照缺省白平衡和显式白点 (0.3324, 0.3474)，SDK 的两幅成片相同，修复版的两幅也逐字节相同。
- **#2465**。Kodak EOS DCS 3 的 TIFF 含有 [256 项灰度表](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/dcs.rs#L57-L68)。以每行前 4 个字节为种子，按 [dnglab 的解包步骤](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decompressors/packed.rs#L308-L337)重放抖动，1,310,720 个值和 DNG 完全相同。直接查表可重现 1,217,430 处差异和最大差 23。这份 DNG 也缺拍摄白平衡。
- **#2573**。Kodak DCS520C 的 12 位 TIFF 采用无损 JPEG，[dnglab 用 CR2 解码器处理它](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/mod.rs#L1151-L1155)。用原片 4096 项灰度表和第一个码值 482 作种子，[重放抖动](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/cr2.rs#L119-L132)后 2,013,760 个值与 DNG 全相同，直接查表可重现 1,435,042 处差异和最大差 15。
- **#2726**。Fujifilm FinePix S5000 的 RAF 经 LibRaw 解包是 1472 × 2160 单通道，dnglab 已转成 2944 × 2160 三通道 LinearRaw，两边没有一一对应的采样位置。
- **#2851**。原片清单把本机列作 Hasselblad H3D，表中用转换后 DNG 的 Model 字段 `H4D-H3D`，只计一款。
- **#2908**。GoPro HERO7 Black 的 GPR 已带 DNG 1.3 文件头，主图压缩编号为 9。与重写表中其余标明无法解包的 GPR 一样，本机 LibRaw 0.22.3 对原片返回“不支持的格式”。重写后 #2908 的 1200 万个 DNG 采样可全部核对。#4883 HERO10 Black 的重写文件缺拍摄白平衡，改用 D55 回退后可显影，23,251,968 个采样也与两套参照一致。
- **#3497**。ARRI ALEXA Mini 的 ARI 原片在 LibRaw 打开阶段就报格式不支持。转成 BGGR 的 DNG 后，三方读出的 7,539,648 个值全相同。
- **#4051**。Hasselblad Lunar 的 ARW 与 #1582 用同一套曲线拐点。用同样的方法逐行重放抖动，24,337,152 个值全部匹配。跳过抖动则可重现相对原片的 17,640,577 处差异，最大差为 2。
- **#4190**。Fujifilm X-S10 的 6 × 6 X-Trans 采用[绿色拟合和色差插值](verification.md)，与 SDK 显影存在可测差异，块误差 p95 为 1.4063。原片和 DNG 的 26,697,888 个采样完全相同。
- **#8010**。Phase One P40+ 的 IIQ S 经 [dnglab](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/iiq.rs#L592-L649) 做过包括黑电平在内的传感器校正，DNG 的黑电平标为 0。[LibRaw 的这一步](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/preprocessing/raw2image.cpp#L62-L79)在解包后的 raw2image 阶段。这份原片最常见的差为 −1024，有 184,860 个采样，不能用固定偏移消除所有差异。
- 原片列带“抖动”的 NEF 也按 #5227 的方法逐份重算，每份都重现了 DNG 的全部采样。对应的曲线点数和种子为 #3618（683 点，种子 16424940）、#1282（683 点，种子 13956975）、#2060（683 点，种子 16605949）、#1117（683 点，种子 5679575）。
- **#5227**。Nikon D2H 的有损 NEF 带有 683 点线性化曲线。[LibRaw 直接查表](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/decoders_dcraw.cpp#L899-L907)，[dnglab 解压时还加抖动](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/nef.rs#L701-L763)。取压缩流开头的 24 位作种子（16372498），用原片曲线重算，4,113,408 个值都与转换结果相同。
- **#1582**。Sony ILCE-7S 的压缩 ARW 也有[查表](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/decoders_dcraw.cpp#L1427-L1429)和[按行抖动](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/arw.rs#L422-L454)之别。用 DNG 的码值分布反推曲线拐点，再重放抖动，5,271,552 个值都与 DNG 相同。直接查表也重现了原片对照的差异个数和最大差。
- **#5424**。Olympus E-10 的大端 16 位原始字，dnglab 取高 12 位，LibRaw 取高 10 位。逐个验证，DNG 码值右移 2 位后全相同，其中 3 个原始字在这两位上有非零信息。

### 重新对照一个目录 · Reproduce locally

在仓库根目录运行。需要 MoonBit、Python 3、NumPy、Pillow、tifffile、imagecodecs、C++ 编译器、pkg-config、LibRaw 开发包和 Adobe DNG SDK 的 `dng_validate`。准备好文件和依赖后可离线运行。dnglab 只在从原片生成测试文件时用到。

```sh
moon build --release --target native cmd/moondng
# 例如用原片 1230.CR2 生成 1230.dng
mkdir -p converted
dnglab convert --embed-raw false -j 1 originals/1230.CR2 converted/1230.dng
python3 tools/compare_cameras.py converted --originals originals > results.jsonl
```

[脚本](../tools/compare_cameras.py)递归找 `.dng` 和 `.DNG`，每份输出一行 JSON。原片可省略，给了 `--originals` 就按相对子目录和不含扩展名的文件名配对。可用 `--cli` 指定 moondng，用 `--sdk` 或环境变量 `DNG_VALIDATE` 指定 Adobe 程序。退出码 0 表示各项完成且请求的原值比较都相同，1 表示有原值差异、缺少参照或某份失败，2 表示参数或输入目录有误。遇到一个坏文件会继续检查后面的文件。若只想验证 DNG 解码，可省去 `--originals originals`。例如 #5227 的 DNG 逐值相同，加上原片比较会因抖动差异退出 1。

- `libraw` 和 `adobe.stage1` 检查 DNG 主图裁剪、旋转前的每个分量。另报 DNG 位深、白电平和行列交错因子，`OtherCFA` 还会列出阵列大小、颜色排列和颜色平面。带线性化表的整数图先让 LibRaw 用恒等表。对带三条全图多项式的有损 RGB8 JPEG，LibRaw 解包时已应用映射，所以先验证映射能区分所有 8 位码，再在映射后比较，另用 SDK 核对原码。某个参照不支持时显示错误。
- 默认编译 [LibRaw 对照程序](../tools/libraw_compare.cpp)。本机常规 LibRaw 0.22.3 不能解包 JPEG XL。若已[用 DNG SDK 构建 LibRaw](https://github.com/LibRaw/LibRaw/blob/0.22.3/README.DNGSDK.txt)，可以在相同的编译和链接设置下加 `-DMOONDNG_USE_DNGSDK` 构建该程序，用 `--libraw-compare /path/to/libraw_compare` 指定。此时 LibRaw 的 JPEG XL 解码也经过 Adobe SDK，两条参照路径并不独立。
- `original` 直接和 LibRaw 解包原片的值比较，要求行列数和通道数相同。转换器若裁切、缩放或改过数值，不能把差异归到 DNG 解码器。
- 成片用 [项目的 Adobe 对照设置](../tools/verify_display.py)，忽略增强附图、关闭 SDK 自动黑场，缺少曲线时在临时副本里给双方加恒等曲线。比较 16 位 sRGB 成片中完整 16 × 16 块的平均 RGB，按块取三个通道中最大的绝对差，以 0–255 为单位报告中位数和第 95 百分位。边缘不满一块的区域只参加原值对照。统计值没有设合格线。不同的去马赛克、色彩处理和量化都会影响成片数值。
