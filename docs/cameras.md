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
| Samsung Galaxy S24 | LinearRaw · 14-bit · JPEG XL · 8160×6120<br>LinearRaw · 16-bit · JPEG XL · 4000×3000, 5712×4284 | 7/7 | 7/7 | [RawDB data · 数据](https://rawdb.dnglab.org/api/sets/Samsung/S24) |
| Samsung Galaxy S24 Ultra | LinearRaw · 14-bit · JPEG XL · 8152×6112<br>LinearRaw · 16-bit · JPEG XL · 4000×3000 | 2/2 | 2/2 | [ImageMagick #8387](https://github.com/ImageMagick/ImageMagick/issues/8387) |
| Samsung Galaxy S24+ | LinearRaw · 16-bit · JPEG XL · 5712×4284 | 1/1 | 1/1 | [greycard #457](https://github.com/jessolmstead/greycard/issues/457) |
| Samsung Galaxy S25 | LinearRaw · 12-bit · LJPEG · 8160×6120 | 1/1 | 1/1 | [RawDB data · 数据](https://rawdb.dnglab.org/api/sets/Samsung/Galaxy%20S25) |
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

2026 年 12 月 27 日的清单中，扩展名不同于 `.dng` 的 CC0 样片来自 29 个品牌（合并大小写差异）。每个品牌至少尝试一份。按默认的滤阵处理方式共试了 341 份，dnglab 生成 312 份，另有 29 份转换失败。生成的文件中有 10 份原本已有 DNGVersion 标签、2 份来自扫描仪，均在主表后单列。

用 moondng 原生 CLI（`ced405dfb`，moonc 1.0.0-rc3）、LibRaw 0.22.3、Adobe DNG SDK 1.7.1（2835）核对了 **18 个品牌、281 款机型、300 份 DNG**。三方读取的 **4,701,708,002 个采样值全部一致**。另外与 LibRaw 直接解包相机原片对照，202 份逐值相同，85 份有数值差异，11 份尺寸或通道数不同，2 份原片无法用本机 LibRaw 解包。

这批主图包括 RGGB 181 份、BGGR 37 份、GBRG 25 份、GRBG 23 份、RGB 19 份、X-Trans 11 份、CYGM 2 份、Mono 1 份、RGBC 1 份。

按转换后 DNG 的品牌和机型计数，同品牌的地区别名及同一标识下的型号按 [LibRaw 机型表](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/metadata/normalize_model.cpp)合并。多份样片同列时，编号、排列和各项结果按行对应。

“原片编号”列的位深取自样片库的拍摄模式，能核实 NEF 主图位深的用文件内的值，未注明的留空。“排列”列显示 DNG 主图的滤阵或通道和存储位深。转换可能改变位深，例如 8 位 KDC 转成白电平 255 的 16 位 DNG。

“DNG”列是三方逐值对照的差异数 / 总数，“原片”列是直接读原片时的差异数 / 最大绝对差。最后一列是成片对 Adobe 的块误差中位数 / p95（0–255），方法见下。

| Brand / 品牌 | Model / 机型 | 原片编号 | 份数 | 排列 | DNG | 原片 | RGB |
| --- | --- | --- | ---: | --- | ---: | ---: | ---: |
| ARRI | `ALEXA Mini` | #3497 ARI | 1 | BGGR 16b | 0 / 7,539,648 | LibRaw 无法解包 | 0.0030 / 0.0046 |
| Canon | `EOS 1000D`<br>`EOS Kiss F` | #1616 CR2<br>#6457 CR2 | 2 | RGGB 16b<br>RGGB 16b | 0 / 10,351,656<br>0 / 10,351,656 | 相同<br>相同 | 0.0088 / 0.0140<br>0.0165 / 0.0591 |
| Canon | `EOS 10D` | #2027 CRW | 1 | RGGB 16b | 0 / 6,518,336 | 相同 | 0.0034 / 0.0090 |
| Canon | `EOS 20D` | #1018 CR2 | 1 | RGGB 16b | 0 / 8,486,560 | 相同 | 0.0162 / 0.0204 |
| Canon | `EOS 250D` | #3382 CR3 | 1 | RGGB 16b | 0 / 25,504,128 | 相同 | 0.0049 / 0.0107 |
| Canon | `EOS 300D`<br>`EOS Digital Rebel` | #3162 CRW<br>#1308 CRW | 2 | RGGB 16b<br>RGGB 16b | 0 / 6,518,336<br>0 / 6,518,336 | 相同<br>相同 | 0.0043 / 0.0088<br>0.0078 / 0.0197 |
| Canon | `EOS 30D` | #1791 CR2 | 1 | RGGB 16b | 0 / 8,486,560 | 相同 | 0.0054 / 0.0340 |
| Canon | `EOS 350D`<br>`EOS Digital Rebel XT`<br>`EOS Kiss Digital N` | #758 CR2<br>#1230 CR2<br>#1185 CR2 | 3 | RGGB 16b<br>RGGB 16b<br>RGGB 16b | 0 / 8,185,248<br>0 / 8,185,248<br>0 / 8,185,248 | 相同<br>相同<br>相同 | 0.0089 / 0.0166<br>0.0127 / 0.0235<br>0.0037 / 0.0067 |
| Canon | `EOS 400D`<br>`EOS Digital Rebel XTi` | #1764 CR2<br>#930 CR2 | 2 | RGGB 16b<br>RGGB 16b | 0 / 10,351,656<br>0 / 10,351,656 | 相同<br>相同 | 0.0026 / 0.0070<br>0.0046 / 0.0093 |
| Canon | `EOS 40D` | #2102 CR2 | 1 | RGB 16b | 0 / 7,558,272 | 7,558,272 / 25100 | 0.0078 / 0.0106 |
| Canon | `EOS 50D` | #1794 CR2 | 1 | RGB 16b | 0 / 11,290,752 | 11,290,398 / 41904 | 0.0026 / 0.0164 |
| Canon | `EOS 5D` | #1346 CR2 | 1 | RGGB 16b | 0 / 13,222,104 | 相同 | 0.0067 / 0.0262 |
| Canon | `EOS 5D Mark II` | #1595 CR2 | 1 | RGB 16b | 0 / 15,769,728 | 15,769,627 / 37853 | 0.0113 / 0.0352 |
| Canon | `EOS 5D Mark III` | #771 CR2<br>#772 CR2 | 2 | RGGB 16b<br>RGB 16b | 0 / 23,384,000<br>0 / 31,363,200 | 相同<br>31,362,564 / 36662 | 0.0053 / 0.0156<br>0.0020 / 0.0079 |
| Canon | `EOS 60D` | #995 CR2 | 1 | RGB 16b | 0 / 13,436,928 | 13,436,928 / 34152 | 0.0019 / 0.0029 |
| Canon | `EOS 6D` | #801 CR2 | 1 | RGB 16b | 0 / 14,971,392 | 14,971,284 / 36003 | 0.0035 / 0.0108 |
| Canon | `EOS 70D` | #786 CR2 | 1 | RGB 16b | 0 / 14,971,392 | 14,971,276 / 31082 | 0.0009 / 0.0023 |
| Canon | `EOS 7D` | #129 CR2 | 1 | RGB 16b | 0 / 13,436,928 | 13,436,445 / 33997 | 0.0056 / 0.0156 |
| Canon | `EOS 7D Mark II` | #1066 CR2 | 1 | RGB 16b | 0 / 14,971,392 | 14,971,392 / 27385 | 0.0004 / 0.0057 |
| Canon | `EOS D30` | #1307 CRW | 1 | RGGB 16b | 0 / 3,238,144 | 相同 | 0.0078 / 0.0241 |
| Canon | `EOS D60` | #2010 CRW | 1 | RGGB 16b | 0 / 6,518,336 | 相同 | 0.0056 / 0.0122 |
| Canon | `EOS R` | #4664 CR3 | 1 | RGGB 16b | 0 / 12,403,200 | 相同 | 0.0023 / 0.0061 |
| Canon | `EOS R10` | #5907 CR3 | 1 | RGGB 16b | 0 / 25,139,520 | 相同 | 0.0044 / 0.0082 |
| Canon | `EOS R100` | #7897 CR3 | 1 | RGGB 16b | 0 / 25,504,128 | 相同 | 0.0056 / 0.0178 |
| Canon | `EOS R5` | #4696 CR3 | 1 | RGGB 16b | 0 / 18,420,480 | 相同 | 0.0091 / 0.0349 |
| Canon | `EOS R5 Mark II` | #7884 CR3 | 1 | RGGB 16b | 0 / 19,213,824 | 相同 | 0.0095 / 0.0208 |
| Canon | `EOS R50` | #6646 CR3 | 1 | RGGB 16b | 0 / 25,139,520 | 相同 | 0.0042 / 0.0132 |
| Canon | `EOS R50 V` | #8403 CR3 | 1 | RGGB 16b | 0 / 25,139,520 | 相同 | 0.0050 / 0.0103 |
| Canon | `EOS R6` | #4659 CR3 | 1 | RGGB 16b | 0 / 8,551,424 | 相同 | 0.0056 / 0.0126 |
| Canon | `EOS R6 Mark II` | #6408 CR3 | 1 | RGGB 16b | 0 / 10,280,832 | 相同 | 0.0049 / 0.0176 |
| Canon | `EOS R6 Mark III` | #8964 CR3 | 1 | RGGB 16b | 0 / 13,508,928 | 相同 | 0.0097 / 0.0193 |
| Canon | `EOS R7` | #5634 CR3 | 1 | RGGB 16b | 0 / 33,729,696 | 相同 | 0.0036 / 0.0134 |
| Canon | `EOS R8` | #6587 CR3 | 1 | RGGB 16b | 0 / 25,494,560 | 相同 | 0.0111 / 0.0377 |
| Canon | `EOS RP` | #4671 CR3 | 1 | RGGB 16b | 0 / 10,708,992 | 相同 | 0.0073 / 0.0346 |
| Canon | `EOS-1D` | #1958 TIF | 1 | GRBG 16b | 0 / 4,148,352 | 相同 | 0.0029 / 0.0079 |
| Canon | `EOS-1D Mark II N` | #1781 CR2 | 1 | RGGB 16b | 0 / 8,486,560 | 相同 | 0.0049 / 0.0130 |
| Canon | `EOS-1D Mark III` | #2037 CR2 | 1 | RGGB 16b | 0 / 10,446,048 | 10,367,183 / 14720 | 0.0086 / 0.0250 |
| Canon | `EOS-1D Mark IV` | #4260 CR2 | 1 | RGB 16b | 0 / 11,985,408 | 11,985,407 / 29567 | 0.0014 / 0.0057 |
| Canon | `EOS-1D X Mark II` | #1060 CR2 | 1 | RGB 16b | 0 / 14,971,392 | 14,971,304 / 36038 | 0.0042 / 0.0247 |
| Canon | `EOS-1D X Mark III` | #4654 CR3 | 1 | RGGB 16b | 0 / 20,646,144 | 相同 | 0.0055 / 0.0193 |
| Canon | `EOS-1Ds` | #3194 TIF | 1 | GRBG 16b | 0 / 11,094,876 | 相同 | 0.0052 / 0.0172 |
| Canon | `PowerShot A620` | #2012 CRW<br>#2390 CRW<br>#4729 CRW<br>#5674 CRW | 4 | RGGB 16b<br>RGGB 16b<br>RGGB 16b<br>RGGB 16b | 0 / 7,375,680<br>0 / 7,375,680<br>0 / 7,375,680<br>0 / 7,375,680 | 相同<br>相同<br>相同<br>相同 | 0.0116 / 0.0285<br>0.0118 / 0.0290<br>0.0203 / 0.0263<br>0.0100 / 0.0307 |
| Canon | `PowerShot A640` | #1981 CRW 10b | 1 | RGGB 16b | 0 / 10,356,192 | 相同 | 0.0110 / 0.0170 |
| Canon | `PowerShot A720 IS` | #2881 CRW | 1 | RGGB 16b | 0 / 8,273,280 | 相同 | 0.0128 / 0.0224 |
| Canon | `PowerShot G1` | #2073 CRW | 1 | CYGM 16b | 0 / 3,344,640 | 相同 | 0.0163 / 0.0446 |
| Canon | `PowerShot G11` | #2755 CR2 | 1 | RGGB 16b | 0 / 10,423,296 | 相同 | 0.0026 / 0.0070 |
| Canon | `PowerShot G12` | #1767 CR2 | 1 | RGGB 16b | 0 / 10,423,296 | 相同 | 0.0062 / 0.0186 |
| Canon | `PowerShot G16` | #1114 CR2 | 1 | RGGB 16b | 0 / 12,835,904 | 相同 | 0.0038 / 0.0114 |
| Canon | `PowerShot G5` | #1746 CRW | 1 | RGGB 16b | 0 / 5,258,496 | 相同 | 0.0187 / 0.0231 |
| Canon | `PowerShot G6` | #4226 CRW | 1 | RGGB 16b | 0 / 7,407,040 | 相同 | 0.0075 / 0.0160 |
| Canon | `PowerShot G9` | #760 CR2 | 1 | RGGB 16b | 0 / 12,508,992 | 相同 | 0.0041 / 0.0080 |
| Canon | `PowerShot S100` | #1357 CR2 | 1 | RGGB 16b | 0 / 12,995,840 | 相同 | 0.0055 / 0.0097 |
| Canon | `PowerShot S110` | #909 CR2 | 1 | RGGB 16b | 0 / 12,995,840 | 相同 | 0.0027 / 0.0089 |
| Canon | `PowerShot S3 IS` | #1271 CRW<br>#1765 CRW | 2 | RGGB 16b<br>RGGB 16b | 0 / 6,168,768<br>0 / 6,168,768 | 相同<br>相同 | 0.0045 / 0.0103<br>0.0045 / 0.0063 |
| Canon | `PowerShot S95` | #1742 CR2 | 1 | GBRG 16b | 0 / 10,423,296 | 相同 | 0.0025 / 0.0131 |
| Canon | `PowerShot SX50 HS` | #3152 CR2 | 1 | RGGB 16b | 0 / 12,786,912 | 相同 | 0.0037 / 0.0065 |
| Canon | `PowerShot V1` | #8500 CR3 | 1 | RGGB 16b | 0 / 23,380,032 | 相同 | 0.0016 / 0.0108 |
| Epson | `R-D1` | #2680 ERF 12b | 1 | RGGB 16b | 0 / 6,152,960 | 相同 | 0.0064 / 0.0125 |
| Epson | `R-D1s` | #2834 ERF 12b | 1 | RGGB 16b | 0 / 6,152,960 | 相同 | 0.0045 / 0.0126 |
| Epson | `R-D1x` | #3158 ERF 12b | 1 | RGGB 16b | 0 / 6,152,960 | 相同 | 0.0049 / 0.0119 |
| Fujifilm | `FinePix S2Pro` | #3562 RAF | 1 | RGB 16b | 0 / 38,719,488 | 通道不同 | 0.0024 / 0.0073 |
| Fujifilm | `FinePix S5000` | #2726 RAF | 1 | RGB 16b | 0 / 19,077,120 | 通道不同 | 0.0018 / 0.0091 |
| Fujifilm | `FinePix S5200` | #1970 RAF | 1 | RGB 16b | 0 / 31,713,024 | 通道不同 | 0.0012 / 0.0027 |
| Fujifilm | `FinePix S5500` | #1769 RAF | 1 | RGGB 16b | 0 / 4,008,960 | 相同 | 0.0018 / 0.0066 |
| Fujifilm | `FinePix S6000fd`<br>`FinePix S6500fd` | #5549 RAF<br>#3122 RAF | 2 | RGB 16b<br>RGB 16b | 0 / 37,945,344<br>0 / 37,945,344 | 通道不同<br>通道不同 | 0.0029 / 0.0152<br>0.0024 / 0.0039 |
| Fujifilm | `FinePix S7000` | #3495 RAF | 1 | RGB 16b | 0 / 37,847,040 | 通道不同 | 0.0038 / 0.0060 |
| Fujifilm | `GFX 100 II` | #7176 RAF 14b | 1 | RGGB 16b | 0 / 103,367,232 | 相同 | 0.0033 / 0.0189 |
| Fujifilm | `GFX 100RF` | #8094 RAF 14b | 1 | RGGB 16b | 0 / 103,367,232 | 相同 | 0.0038 / 0.0180 |
| Fujifilm | `GFX 100S II` | #7777 RAF 14b | 1 | RGGB 16b | 0 / 103,367,232 | 相同 | 0.0042 / 0.0291 |
| Fujifilm | `X-E5` | #8509 RAF 14b | 1 | X-Trans 16b | 0 / 40,902,912 | 相同 | 0.7740 / 1.2040 |
| Fujifilm | `X-H2` | #6001 RAF 14b | 1 | X-Trans 16b | 0 / 40,902,912 | 相同 | 0.7622 / 1.6593 |
| Fujifilm | `X-H2S` | #6009 RAF 14b | 1 | X-Trans 16b | 0 / 26,535,168 | 相同 | 0.7854 / 1.3798 |
| Fujifilm | `X-M5` | #7749 RAF 14b | 1 | X-Trans 16b | 0 / 26,497,152 | 相同 | 1.3045 / 2.4928 |
| Fujifilm | `X-S10` | #4190 RAF 14b | 1 | X-Trans 16b | 0 / 26,697,888 | 相同 | 0.7332 / 1.4063 |
| Fujifilm | `X-S20` | #6668 RAF 14b | 1 | X-Trans 16b | 0 / 26,497,152 | 相同 | 1.3086 / 4.8534 |
| Fujifilm | `X-T30 II` | #5064 RAF 14b | 1 | X-Trans 16b | 0 / 26,697,888 | 相同 | 0.6576 / 2.2235 |
| Fujifilm | `X-T30 III` | #8771 RAF 14b | 1 | X-Trans 16b | 0 / 26,497,152 | 相同 | 0.8512 / 1.3881 |
| Fujifilm | `X-T5` | #7271 RAF 14b | 1 | X-Trans 16b | 0 / 31,834,368 | 相同 | 0.4257 / 1.8121 |
| Fujifilm | `X-T50` | #7807 RAF 14b | 1 | X-Trans 16b | 0 / 40,902,912 | 相同 | 1.1629 / 2.7844 |
| Fujifilm | `X100VI` | #7302 RAF 14b | 1 | X-Trans 16b | 0 / 40,902,912 | 相同 | 0.8678 / 1.8498 |
| Hasselblad | `H4D-H3D` | #2851 3FR 16b | 1 | RGGB 16b | 0 / 39,621,472 | 相同 | 0.0024 / 0.0095 |
| Hasselblad | `H5D-40` | #1640 FFF 16b | 1 | RGGB 16b | 0 / 41,392,260 | 相同 | 0.0030 / 0.0108 |
| Hasselblad | `Lunar` | #4051 ARW 12b | 1 | RGGB 16b | 0 / 24,337,152 | 17,640,577 / 2 | 0.0091 / 0.0241 |
| Hasselblad | `X2D 100C` | #6568 FFF 16b | 1 | RGGB 16b | 0 / 105,255,168 | 相同 | 0.0054 / 0.0192 |
| Kodak | `DC120` | #2338 KDC 8b | 1 | GRBG 16b | 0 / 827,648 | 相同 | 0.0336 / 0.3164 |
| Kodak | `DCS Pro 14nx` | #2319 DCR 12b | 1 | GRBG 16b | 0 / 13,602,192 | 13,602,192 / 5 | 0.0038 / 0.0066 |
| Kodak | `DCS Pro SLR/n` | #2635 DCR 12b | 1 | GRBG 16b | 0 / 13,602,192 | 13,601,465 / 1 | 0.0077 / 0.0272 |
| Kodak | `DCS520C` | #2573 TIF 12b | 1 | GRBG 16b | 0 / 2,013,760 | 1,435,042 / 15 | 0.0048 / 0.0097 |
| Kodak | `DCS760C` | #1347 DCR 12b | 1 | GRBG 16b | 0 / 6,128,640 | 6,128,640 / 1 | 0.0045 / 0.0103 |
| Kodak | `EOS DCS 3` | #2465 TIF 8b | 1 | GRBG 16b | 0 / 1,310,720 | 1,217,430 / 23 | 0.0108 / 0.0176 |
| Kodak | `P712` | #2345 KDC | 1 | BGGR 16b | 0 / 7,133,280 | 相同 | 0.0048 / 0.0241 |
| Kodak | `P880` | #2339 KDC | 1 | BGGR 16b | 0 / 8,049,120 | 相同 | 0.0061 / 0.0250 |
| Leaf | `Aptus 22` | #3196 MOS 16b | 1 | RGGB 16b | 0 / 21,418,752 | 相同 | 0.0019 / 0.0204 |
| Leaf | `Credo 40` | #2014 IIQ | 1 | RGGB 16b | 0 / 40,811,392 | 40,811,389 / 1170 | 0.0126 / 0.0206 |
| Leica | `C (Typ 112)` | #4963 RWL | 1 | RGGB 16b | 0 / 11,139,072 | 相同 | 0.0051 / 0.0077 |
| Leica | `D-LUX (Typ 109)` | #807 RWL | 1 | BGGR 16b | 0 / 10,081,792 | 相同 | 0.0043 / 0.0107 |
| Leica | `D-LUX 4` | #2646 RWL | 1 | BGGR 16b | 0 / 9,735,768 | 相同 | 0.0080 / 0.0315 |
| Leica | `D-LUX 5` | #2811 RWL | 1 | GRBG 16b | 0 / 8,173,872 | 相同 | 0.0039 / 0.0149 |
| Leica | `D-LUX 6` | #6011 RWL | 1 | GRBG 16b | 0 / 9,315,712 | 相同 | 0.0040 / 0.0116 |
| Minolta | `Alpha Sweet Digital`<br>`Dynax 5D` | #8070 MRW<br>#4246 MRW | 2 | RGGB 16b<br>RGGB 16b | 0 / 6,056,128<br>0 / 6,056,128 | 相同<br>相同 | 0.0048 / 0.0317<br>0.0108 / 0.0495 |
| Minolta | `Alpha-7 Digital`<br>`Dynax 7D`<br>`Maxxum 7D` | #3919 MRW<br>#1826 MRW<br>#3365 MRW | 3 | RGGB 16b<br>RGGB 16b<br>RGGB 16b | 0 / 6,056,128<br>0 / 6,056,128<br>0 / 6,056,128 | 相同<br>相同<br>相同 | 0.0044 / 0.0103<br>0.0060 / 0.0112<br>0.0031 / 0.0087 |
| Minolta | `DiMAGE 5` | #7795 MRW | 1 | RGGB 16b | 0 / 3,174,464 | 相同 | 0.0041 / 0.0074 |
| Minolta | `DiMAGE A2` | #4419 MRW | 1 | RGGB 16b | 0 / 8,036,032 | 相同 | 0.0022 / 0.0050 |
| Nikon | `1 AW1` | #1171 NEF 12b | 1 | RGGB 16b | 0 / 14,248,080 | 9,524,887 / 756 末行 | 0.0125 / 0.0196 |
| Nikon | `1 J1` | #2956 NEF 12b | 1 | RGGB 16b | 0 / 10,173,824 | 7,417,981 / 6 抖动 | 0.0047 / 0.0154 |
| Nikon | `1 J2` | #923 NEF 12b | 1 | RGGB 16b | 0 / 10,173,824 | 7,738,375 / 4 抖动 | 0.0021 / 0.0158 |
| Nikon | `1 J3` | #1814 NEF 12b | 1 | RGGB 16b | 0 / 14,248,080 | 10,111,097 / 1621 末行 | 0.0077 / 0.0265 |
| Nikon | `1 S1` | #5661 NEF 12b | 1 | RGGB 16b | 0 / 10,280,592 | 6,353,518 / 822 末行 | 0.0081 / 0.0191 |
| Nikon | `1 V1` | #2210 NEF 12b | 1 | RGGB 16b | 0 / 10,173,824 | 6,484,154 / 6 抖动 | 0.0110 / 0.0234 |
| Nikon | `1 V2` | #1693 NEF 12b | 1 | RGGB 16b | 0 / 14,248,080 | 10,067,591 / 507 末行 | 0.0050 / 0.0101 |
| Nikon | `Coolpix E8800` | #2769 NEF 12b | 1 | BGGR 16b | 0 / 8,049,120 | 相同 | 0.0071 / 0.0161 |
| Nikon | `Coolpix P1000` | #3381 NRW 12b | 1 | RGGB 16b | 0 / 16,045,280 | 相同 | 0.0043 / 0.0069 |
| Nikon | `Coolpix P1100` | #7689 NRW 12b | 1 | RGGB 16b | 0 / 16,045,280 | 相同 | 0.0028 / 0.0048 |
| Nikon | `D100` | #2996 NEF 12b | 1 | GRBG 16b | 0 / 6,152,960 | 相同 | 0.0047 / 0.0121 |
| Nikon | `D1H` | #5364 NEF 12b | 1 | BGGR 16b | 0 / 2,663,888 | 相同 | 0.0049 / 0.0103 |
| Nikon | `D1X` | #1785 NEF 12b | 1 | BGGR 16b | 0 / 5,333,072 | 4,038,199 / 6 | 0.0349 / 0.1802 |
| Nikon | `D200` | #8079 NEF 12b | 1 | GRBG 16b | 0 / 10,212,864 | 8,151,697 / 8 抖动 | 0.0035 / 0.0050 |
| Nikon | `D2H` | #5227 NEF 12b | 1 | GBRG 16b | 0 / 4,113,408 | 3,418,982 / 8 | 0.0027 / 0.0153 |
| Nikon | `D2Hs` | #2852 NEF 12b | 1 | GBRG 16b | 0 / 4,113,408 | 相同 | 0.0058 / 0.0090 |
| Nikon | `D2X` | #9065 NEF 12b | 1 | RGGB 16b | 0 / 12,389,760 | 9,451,919 / 7 抖动 | 0.0037 / 0.0084 |
| Nikon | `D2Xs` | #9066 NEF 12b | 1 | RGGB 16b | 0 / 12,389,760 | 9,704,643 / 8 抖动 | 0.0140 / 0.1078 |
| Nikon | `D3` | #3516 NEF 12b | 1 | RGGB 16b | 0 / 12,195,072 | 9,614,284 / 7 抖动 | 0.0032 / 0.0098 |
| Nikon | `D300` | #928 NEF 12b | 1 | RGGB 16b | 0 / 12,481,536 | 10,403,672 / 5 抖动 | 0.0017 / 0.0145 |
| Nikon | `D3000` | #2161 NEF 12b | 1 | GBRG 16b | 0 / 10,212,864 | 8,356,774 / 127 末行 | 0.0053 / 0.0123 |
| Nikon | `D300S` | #3055 NEF 12b | 1 | RGGB 16b | 0 / 12,481,536 | 8,645,918 / 6 抖动 | 0.0029 / 0.0148 |
| Nikon | `D3100` | #4229 NEF 12b | 1 | GBRG 16b | 0 / 14,408,448 | 9,250,506 / 3 抖动 | 0.0052 / 0.0092 |
| Nikon | `D3S` | #5207 NEF 12b | 1 | RGGB 16b | 0 / 12,195,072 | 8,214,806 / 4 抖动 | 0.0026 / 0.0089 |
| Nikon | `D40` | #3618 NEF 12b | 1 | BGGR 16b | 0 / 6,122,560 | 4,941,920 / 8 抖动 | 0.0035 / 0.0100 |
| Nikon | `D40X` | #804 NEF 12b | 1 | GBRG 16b | 0 / 10,212,864 | 7,934,892 / 121 末行 | 0.0033 / 0.0110 |
| Nikon | `D4S` | #2221 NEF 12b | 1 | RGGB 16b | 0 / 16,229,568 | 10,711,041 / 2 抖动 | 0.0047 / 0.0135 |
| Nikon | `D50` | #1282 NEF 12b | 1 | BGGR 16b | 0 / 6,122,560 | 4,742,380 / 7 抖动 | 0.0055 / 0.0122 |
| Nikon | `D500` | #2518 NEF 12b | 1 | RGGB 16b | 0 / 11,726,400 | 8,791,995 / 1 抖动 | 0.0065 / 0.0111 |
| Nikon | `D5000` | #1341 NEF 12b | 1 | GBRG 16b | 0 / 12,481,536 | 8,362,536 / 5 抖动 | 0.0073 / 0.0198 |
| Nikon | `D6` | #4723 NEF 12b | 1 | RGGB 16b | 0 / 11,709,648 | 8,777,860 / 1 抖动 | 0.0032 / 0.0058 |
| Nikon | `D60` | #3698 NEF 12b | 1 | GBRG 16b | 0 / 10,212,864 | 8,104,819 / 127 末行 | 0.0053 / 0.0172 |
| Nikon | `D70` | #2060 NEF 12b | 1 | BGGR 16b | 0 / 6,122,560 | 4,731,007 / 8 抖动 | 0.0044 / 0.0126 |
| Nikon | `D700` | #2255 NEF 12b | 1 | RGGB 16b | 0 / 12,195,072 | 9,611,059 / 7 抖动 | 0.0065 / 0.0259 |
| Nikon | `D7000` | #961 NEF 12b | 1 | RGGB 16b | 0 / 16,373,760 | 10,609,662 / 6 抖动 | 0.0021 / 0.0051 |
| Nikon | `D70s` | #1117 NEF 12b | 1 | BGGR 16b | 0 / 6,122,560 | 4,995,730 / 7 抖动 | 0.0064 / 0.0149 |
| Nikon | `D80` | #2104 NEF 12b | 1 | GBRG 16b | 0 / 10,212,864 | 8,024,436 / 112 末行 | 0.0057 / 0.0083 |
| Nikon | `D90` | #1325 NEF 12b | 1 | GBRG 16b | 0 / 12,481,536 | 8,181,952 / 3 抖动 | 0.0052 / 0.0101 |
| Nikon | `Df` | #1386 NEF 12b | 1 | RGGB 16b | 0 / 16,433,664 | 11,800,318 / 6 抖动 | 0.0027 / 0.0129 |
| Nikon | `E5700` | #4456 NEF 12b | 1 | CYGM 16b | 0 / 4,956,224 | 相同 | 0.0445 / 0.1817 |
| Nikon | `E8400` | #2082 NEF 12b | 1 | BGGR 16b | 0 / 8,049,120 | 相同 | 0.0066 / 0.0125 |
| Nikon | `Z 30` | #5812 NEF 12b | 1 | RGGB 16b | 0 / 20,876,800 | 15,656,783 / 1 抖动 | 0.0096 / 0.0194 |
| Nikon | `Z 5 II` | #7745 NEF 14b | 1 | RGGB 16b | 0 / 24,498,560 | 18,375,539 / 1 抖动 | 0.0176 / 0.0428 |
| Nikon | `Z 50 II` | #7765 NEF 14b | 1 | RGGB 16b | 0 / 13,897,984 | 10,427,299 / 1 抖动 | 0.0034 / 0.0120 |
| Nikon | `Z 6` | #3587 NEF 12b | 1 | RGGB 16b | 0 / 13,780,440 | 10,336,589 / 1 抖动 | 0.0067 / 0.0362 |
| Nikon | `Z 6 3` | #7818 NEF 14b | 1 | RGGB 16b | 0 / 10,688,000 | 8,010,977 / 1 抖动 | 0.0044 / 0.0101 |
| Nikon | `Z f` | #6885 NEF 14b | 1 | RGGB 16b | 0 / 24,498,560 | 18,374,730 / 1 抖动 | 0.0037 / 0.0082 |
| Nikon | `Z fc` | #4813 NEF 12b | 1 | RGGB 16b | 0 / 20,876,800 | 15,658,358 / 1 抖动 | 0.0044 / 0.0214 |
| Olympus | `C5060WZ` | #1799 ORF 12b | 1 | RGGB 16b | 0 / 5,082,992 | 尺寸不同 | 0.0026 / 0.0069 |
| Olympus | `C7070WZ` | #780 ORF 12b | 1 | RGGB 16b | 0 / 7,130,192 | 尺寸不同 | 0.0067 / 0.0118 |
| Olympus | `E-1` | #1800 ORF 16b | 1 | GRBG 16b | 0 / 5,158,784 | 相同 | 0.0038 / 0.0138 |
| Olympus | `E-10` | #5424 ORF 16b | 1 | RGGB 16b | 0 / 3,799,104 | 3,799,104 / 2481 | 0.0041 / 0.0092 |
| Olympus | `E-3` | #1803 ORF 16b | 1 | RGGB 16b | 0 / 10,416,000 | 相同 | 0.0052 / 0.0127 |
| Olympus | `E-300` | #2878 ORF 16b | 1 | RGGB 16b | 0 / 8,413,440 | 相同 | 0.0017 / 0.0055 |
| Olympus | `E-330` | #3624 ORF 16b | 1 | RGGB 16b | 0 / 8,036,000 | 相同 | 0.0040 / 0.0085 |
| Olympus | `E-410` | #1173 ORF 16b | 1 | RGGB 16b | 0 / 10,416,000 | 相同 | 0.0034 / 0.0078 |
| Olympus | `E-420` | #2150 ORF 16b | 1 | RGGB 16b | 0 / 10,416,000 | 相同 | 0.0036 / 0.0079 |
| Olympus | `E-450` | #5782 ORF 16b | 1 | RGGB 16b | 0 / 10,416,000 | 相同 | 0.0096 / 0.0221 |
| Olympus | `E-5` | #2152 ORF 16b | 1 | BGGR 16b | 0 / 12,644,400 | 相同 | 0.0049 / 0.0132 |
| Olympus | `E-500` | #3540 ORF 16b | 1 | RGGB 16b | 0 / 8,413,440 | 相同 | 0.0033 / 0.0064 |
| Olympus | `E-510` | #5449 ORF 16b | 1 | RGGB 16b | 0 / 10,416,000 | 相同 | 0.0045 / 0.0079 |
| Olympus | `E-620` | #1805 ORF 16b | 1 | BGGR 16b | 0 / 12,644,400 | 相同 | 0.0061 / 0.0142 |
| Olympus | `E-M5 Mark II` | #2857 ORI 16b | 1 | RGGB 16b | 0 / 16,110,080 | 相同 | 0.0051 / 0.0158 |
| Olympus | `E-P1` | #5099 ORF 16b | 1 | RGGB 16b | 0 / 12,644,400 | 相同 | 0.0049 / 0.0132 |
| Olympus | `E-P2` | #2430 ORF 16b | 1 | RGGB 16b | 0 / 12,644,400 | 相同 | 0.0015 / 0.0073 |
| Olympus | `E-P3` | #241 ORF 16b | 1 | RGGB 16b | 0 / 12,403,200 | 相同 | 0.0082 / 0.0157 |
| Olympus | `E-P5` | #1090 ORF 16b | 1 | RGGB 16b | 0 / 16,110,080 | 相同 | 0.0048 / 0.0161 |
| Olympus | `E-PL1` | #1754 ORF 16b | 1 | RGGB 16b | 0 / 12,644,400 | 相同 | 0.0191 / 0.0492 |
| Olympus | `E-PL2` | #1788 ORF 16b | 1 | RGGB 16b | 0 / 12,644,400 | 相同 | 0.0045 / 0.0079 |
| Olympus | `E-PL3` | #1330 ORF 16b | 1 | RGGB 16b | 0 / 12,403,200 | 相同 | 0.0053 / 0.0367 |
| Olympus | `E-PL5` | #1776 ORF 16b | 1 | RGGB 16b | 0 / 16,110,080 | 相同 | 0.0054 / 0.0124 |
| Olympus | `E-PL8` | #1752 ORF 16b | 1 | RGGB 16b | 0 / 16,110,080 | 相同 | 0.0061 / 0.0099 |
| Olympus | `E-PM1` | #1079 ORF 16b | 1 | RGGB 16b | 0 / 12,403,200 | 相同 | 0.0079 / 0.0189 |
| Olympus | `SP510UZ` | #2420 ORF 12b | 1 | GBRG 16b | 0 / 7,130,192 | 尺寸不同 | 0.0058 / 0.0140 |
| Olympus | `SP550UZ` | #8609 ORF 12b | 1 | BGGR 16b | 0 / 7,130,192 | 尺寸不同 | 0.0034 / 0.0074 |
| Olympus | `Stylus1`<br>`Stylus1s` | #3331 ORF 16b<br>#2602 ORF 16b | 2 | RGGB 16b<br>RGGB 16b | 0 / 11,968,000<br>0 / 11,968,000 | 相同<br>相同 | 0.0056 / 0.0135<br>0.0063 / 0.0153 |
| Olympus | `TG-5` | #1723 ORF 16b | 1 | GRBG 16b | 0 / 12,184,640 | 相同 | 0.0051 / 0.0207 |
| Olympus | `TG-6` | #3210 ORF 16b | 1 | GRBG 16b | 0 / 12,184,640 | 相同 | 0.0033 / 0.0091 |
| Olympus | `XZ-1` | #1759 ORF 16b | 1 | RGGB 16b | 0 / 10,156,800 | 相同 | 0.0040 / 0.0102 |
| OM Digital Solutions | `OM-1` | #5287 ORI 16b | 1 | RGGB 16b | 0 / 20,420,640 | 相同 | 0.0038 / 0.0089 |
| OM Digital Solutions | `OM-1 Mark II` | #7262 ORF 16b | 1 | RGGB 16b | 0 / 20,420,640 | 相同 | 0.0052 / 0.0225 |
| OM Digital Solutions | `OM-3` | #7796 ORF 16b | 1 | RGGB 16b | 0 / 20,420,640 | 相同 | 0.0053 / 0.0193 |
| OM Digital Solutions | `OM-5` | #6343 ORF 16b | 1 | RGGB 16b | 0 / 20,498,880 | 相同 | 0.0056 / 0.0106 |
| OM Digital Solutions | `OM-5 Mark II` | #8554 ORI 16b | 1 | RGGB 16b | 0 / 20,498,880 | 相同 | 0.0060 / 0.0244 |
| OM Digital Solutions | `TG-7` | #6946 ORF 16b | 1 | GRBG 16b | 0 / 12,184,640 | 相同 | 0.0034 / 0.0135 |
| Panasonic | `DC-G100D` | #7999 RW2 | 1 | BGGR 16b | 0 / 20,550,656 | 相同 | 0.0050 / 0.0122 |
| Panasonic | `DC-G9 II` | #7003 RW2 | 1 | RGGB 16b | 0 / 25,125,696 | 相同 | 0.0039 / 0.0087 |
| Panasonic | `DC-G95D` | #6334 RW2 | 1 | BGGR 16b | 0 / 20,550,656 | 相同 | 0.0080 / 0.0136 |
| Panasonic | `DC-G97` | #7971 RW2 | 1 | BGGR 16b | 0 / 20,550,656 | 相同 | 0.0071 / 0.0173 |
| Panasonic | `DC-GH6` | #5879 RW2 | 1 | RGGB 16b | 0 / 25,206,784 | 相同 | 0.0042 / 0.0163 |
| Panasonic | `DC-GH7` | #8064 RW2 | 1 | RGGB 16b | 0 / 25,206,784 | 相同 | 0.0044 / 0.0148 |
| Panasonic | `DC-S1M2` | #8790 RW2 | 1 | RGGB 16b | 0 / 24,080,064 | 相同 | 0.0058 / 0.0160 |
| Panasonic | `DC-S1M2ES` | #8630 RW2 | 1 | RGGB 16b | 0 / 24,160,256 | 相同 | 0.0035 / 0.0085 |
| Panasonic | `DC-S1RM2` | #7723 RW2 | 1 | RGGB 16b | 0 / 44,281,664 | 相同 | 0.0031 / 0.0081 |
| Panasonic | `DC-S5M2` | #7792 RW2 12b | 1 | RGGB 16b | 0 / 24,080,064 | 相同 | 0.0055 / 0.0164 |
| Panasonic | `DC-S5M2X` | #6811 RW2 | 1 | RGGB 16b | 0 / 24,080,064 | 相同 | 0.0032 / 0.0066 |
| Panasonic | `DC-S9` | #7702 RW2 | 1 | RGGB 16b | 0 / 24,160,256 | 相同 | 0.0052 / 0.0178 |
| Panasonic | `DC-TZ200D`<br>`DC-ZS200D` | #6553 RW2<br>#6710 RW2 | 2 | GBRG 16b<br>GBRG 16b | 0 / 20,108,032<br>0 / 20,108,032 | 相同<br>相同 | 0.0096 / 0.0186<br>0.0086 / 0.0218 |
| Panasonic | `DC-TZ95D` | #7252 RW2 | 1 | GBRG 16b | 0 / 20,550,656 | 相同 | 0.0058 / 0.0202 |
| Panasonic | `DMC-FX150` | #7412 RW2 | 1 | BGGR 16b | 0 / 11,260,984 | 相同 | 0.0112 / 0.0296 |
| Panasonic | `DMC-FZ100` | #5467 RW2 | 1 | GBRG 16b | 0 / 11,104,128 | 相同 | 0.0028 / 0.0084 |
| Panasonic | `DMC-FZ150` | #2666 RW2 | 1 | GBRG 16b | 0 / 9,382,016 | 相同 | 0.0064 / 0.0187 |
| Panasonic | `DMC-FZ200` | #4186 RW2 | 1 | GBRG 16b | 0 / 9,382,016 | 相同 | 0.0147 / 0.0268 |
| Panasonic | `DMC-FZ28` | #7330 RW2 | 1 | BGGR 16b | 0 / 7,723,576 | 相同 | 0.0121 / 0.0363 |
| Panasonic | `DMC-FZ35`<br>`DMC-FZ38` | #2700 RW2<br>#1779 RW2 | 2 | BGGR 16b<br>BGGR 16b | 0 / 9,199,960<br>0 / 9,199,960 | 相同<br>相同 | 0.0067 / 0.0140<br>0.0091 / 0.0439 |
| Panasonic | `DMC-FZ45` | #3846 RW2 | 1 | GBRG 16b | 0 / 10,787,784 | 相同 | 0.0027 / 0.0150 |
| Panasonic | `DMC-FZ8` | #2282 RAW | 1 | BGGR 16b | 0 / 7,258,470 | 相同 | 0.0054 / 0.0092 |
| Panasonic | `DMC-G10` | #4009 RW2 | 1 | GBRG 16b | 0 / 9,191,840 | 相同 | 0.0060 / 0.0139 |
| Panasonic | `DMC-G2` | #6242 RW2 | 1 | GBRG 16b | 0 / 9,191,840 | 相同 | 0.0025 / 0.0053 |
| Panasonic | `DMC-G3` | #2108 RW2 | 1 | GRBG 16b | 0 / 12,337,920 | 相同 | 0.0046 / 0.0130 |
| Panasonic | `DMC-G6` | #1094 RW2 | 1 | BGGR 16b | 0 / 12,054,784 | 相同 | 0.0020 / 0.0291 |
| Panasonic | `DMC-G7`<br>`DMC-G70` | #1962 RW2<br>#6138 RW2 | 2 | BGGR 16b<br>BGGR 16b | 0 / 11,943,680<br>0 / 11,943,680 | 相同<br>相同 | 0.0059 / 0.0118<br>0.0048 / 0.0142 |
| Panasonic | `DMC-GF1` | #1478 RW2 | 1 | GBRG 16b | 0 / 9,191,840 | 相同 | 0.0211 / 0.0412 |
| Panasonic | `DMC-GF2` | #6264 RW2 | 1 | GBRG 16b | 0 / 9,255,232 | 相同 | 0.0083 / 0.0154 |
| Panasonic | `DMC-GF6` | #742 RW2 | 1 | GRBG 16b | 0 / 11,943,680 | 相同 | 0.0072 / 0.0174 |
| Panasonic | `DMC-GF7` | #2461 RW2 | 1 | BGGR 16b | 0 / 11,943,680 | 相同 | 0.0055 / 0.0121 |
| Panasonic | `DMC-GF8` | #6514 RW2 | 1 | BGGR 16b | 0 / 11,943,680 | 相同 | 0.0059 / 0.0139 |
| Panasonic | `DMC-GH1` | #1320 RW2 | 1 | GBRG 16b | 0 / 9,180,416 | 相同 | 0.0104 / 0.0303 |
| Panasonic | `DMC-GH3` | #2564 RW2 | 1 | GBRG 16b | 0 / 12,054,784 | 相同 | 0.0043 / 0.0193 |
| Panasonic | `DMC-GH4` | #2568 RW2 | 1 | BGGR 16b | 0 / 12,054,784 | 相同 | 0.0063 / 0.0159 |
| Panasonic | `DMC-GM1`<br>`DMC-GM1S` | #5836 RW2<br>#6821 RW2 | 2 | BGGR 16b<br>BGGR 16b | 0 / 11,943,680<br>0 / 11,943,680 | 相同<br>相同 | 0.0046 / 0.0097<br>0.0063 / 0.0137 |
| Panasonic | `DMC-GM5` | #1853 RW2 | 1 | BGGR 16b | 0 / 11,943,680 | 相同 | 0.0046 / 0.0110 |
| Panasonic | `DMC-LF1` | #1030 RW2 | 1 | RGGB 16b | 0 / 11,139,072 | 相同 | 0.0063 / 0.0106 |
| Panasonic | `DMC-LX100` | #1139 RW2 | 1 | BGGR 16b | 0 / 10,081,792 | 相同 | 0.0054 / 0.0142 |
| Panasonic | `DMC-LX3` | #1395 RW2 | 1 | BGGR 16b | 0 / 7,788,312 | 相同 | 0.0049 / 0.0142 |
| Panasonic | `DMC-LX7` | #7008 RW2 | 1 | GRBG 16b | 0 / 2,015,104 | 相同 | 0.0064 / 0.0122 |
| Panasonic | `DMC-TZ70` | #935 RW2 | 1 | RGGB 16b | 0 / 9,382,016 | 相同 | 0.0040 / 0.0078 |
| Pentax | `*ist D` | #1843 PEF 12b | 1 | RGGB 16b | 0 / 6,152,960 | 相同 | 0.0031 / 0.0049 |
| Pentax | `*ist DL` | #1083 PEF 12b | 1 | RGGB 16b | 0 / 6,152,960 | 相同 | 0.0051 / 0.0127 |
| Pentax | `*ist DS` | #4392 PEF 12b | 1 | RGGB 16b | 0 / 6,152,960 | 相同 | 0.0040 / 0.0158 |
| Pentax | `K-3 Mark III Monochrome` | #7082 PEF 14b | 1 | Mono 16b | 0 / 26,628,096 | 相同 | 28.6497 / 46.1689 |
| Pentax | `K-r` | #8171 PEF 12b | 1 | BGGR 16b | 0 / 12,481,536 | 相同 | 0.0031 / 0.0066 |
| Pentax | `K-x` | #831 PEF 12b | 1 | BGGR 16b | 0 / 12,481,536 | 相同 | 0.0158 / 0.0175 |
| Pentax | `K100D` | #2262 PEF 12b | 1 | RGGB 16b | 0 / 6,152,960 | 相同 | 0.0037 / 0.0070 |
| Pentax | `K100D Super` | #5804 PEF 12b | 1 | RGGB 16b | 0 / 6,152,960 | 相同 | 0.0047 / 0.0103 |
| Pentax | `K10D` | #2239 PEF 12b | 1 | RGGB 16b | 0 / 10,328,064 | 相同 | 0.0069 / 0.0126 |
| Pentax | `K110D` | #1309 PEF 12b | 1 | RGGB 16b | 0 / 6,152,960 | 相同 | 0.0027 / 0.0140 |
| Pentax | `K2000` | #5239 PEF 12b | 1 | RGGB 16b | 0 / 10,328,064 | 相同 | 0.0041 / 0.0092 |
| Pentax | `K200D` | #5247 PEF 12b | 1 | RGGB 16b | 0 / 10,328,064 | 相同 | 0.0029 / 0.0107 |
| Pentax | `KF` | #6664 PEF 14b | 1 | RGGB 16b | 0 / 24,709,120 | 相同 | 0.0052 / 0.0155 |
| Phase One | `IQ140` | #2023 TIF | 1 | RGGB 16b | 0 / 10,363,904 | 10,363,099 / 1178 | 0.0021 / 0.0084 |
| Phase One | `P20+` | #4367 IIQ | 1 | GBRG 16b | 0 / 17,065,152 | 17,065,025 / 19627 | 0.0027 / 0.0118 |
| Phase One | `P40+` | #8010 IIQ | 1 | RGGB 16b | 0 / 10,363,904 | 10,363,844 / 65508 | 0.0074 / 0.0201 |
| Phase One | `P65+` | #2767 IIQ | 1 | RGGB 16b | 0 / 15,522,304 | 15,521,809 / 65532 | 0.0065 / 0.0178 |
| Samsung | `EK-GN120` | #6880 SRW 12b | 1 | GRBG 16b | 0 / 20,597,844 | 相同 | 0.0055 / 0.0128 |
| Samsung | `GX-1L` | #8115 PEF 12b | 1 | RGGB 16b | 0 / 6,152,960 | 相同 | 0.0046 / 0.0082 |
| Samsung | `NX500` | #3668 SRW 12b | 1 | GRBG 16b | 0 / 28,166,656 | 相同 | 0.0040 / 0.0072 |
| Sinar | `eVolution 75` | #6942 STI 16b | 1 | GRBG 16b | 0 / 33,286,656 | 相同 | 0.0113 / 0.0289 |
| Sony | `DSC-F828` | #1351 SRF | 1 | RGBC 16b | 0 / 8,265,600 | 相同 | 0.0452 / 0.6635 |
| Sony | `DSC-R1` | #3221 SR2 14b | 1 | GRBG 16b | 0 / 10,390,272 | 相同 | 0.0056 / 0.0311 |
| Sony | `DSC-RX100M7A` | #8096 ARW 12b | 1 | RGGB 16b | 0 / 20,210,688 | 13,288,175 / 8 抖动 | 0.0097 / 0.0255 |
| Sony | `DSC-RX1RM3` | #8547 ARW | 1 | RGB 16b | 0 / 55,050,240 | 29,358,599 / 11952 | 0.0704 / 0.1463 |
| Sony | `DSLR-A100` | #2346 ARW | 1 | RGGB 16b | 0 / 10,119,040 | 尺寸不同 | 0.0068 / 0.0350 |
| Sony | `DSLR-A200` | #2271 ARW 12b | 1 | RGGB 16b | 0 / 10,119,040 | 相同 | 0.0165 / 0.0365 |
| Sony | `DSLR-A230` | #2448 ARW 12b | 1 | RGGB 16b | 0 / 10,119,040 | 相同 | 0.0063 / 0.0107 |
| Sony | `DSLR-A290` | #2730 ARW 12b | 1 | RGGB 16b | 0 / 14,131,200 | 相同 | 0.0056 / 0.0162 |
| Sony | `DSLR-A390` | #2497 ARW 12b | 1 | RGGB 16b | 0 / 14,131,200 | 相同 | 0.0071 / 0.0119 |
| Sony | `DSLR-A450` | #2349 ARW 12b | 1 | RGGB 16b | 0 / 14,155,776 | 10,456,650 / 2 抖动 | 0.0094 / 0.0214 |
| Sony | `DSLR-A500` | #2088 ARW 12b | 1 | RGGB 16b | 0 / 12,255,104 | 8,415,573 / 8 抖动 | 0.0034 / 0.0149 |
| Sony | `DSLR-A700` | #2521 ARW 8b | 1 | RGGB 16b | 0 / 12,246,528 | 9,019,464 / 8 抖动 | 0.0096 / 0.0278 |
| Sony | `ILCE-1M2` | #7835 ARW 14b | 1 | RGGB 16b | 0 / 21,341,952 | 14,417,982 / 6 抖动 | 0.0030 / 0.0067 |
| Sony | `ILCE-6400A` | #7826 ARW 14b | 1 | RGGB 16b | 0 / 24,337,152 | 17,805,600 / 8 抖动 | 0.0055 / 0.0145 |
| Sony | `ILCE-6700` | #6735 ARW 14b | 1 | RGGB 16b | 0 / 26,141,696 | 18,934,985 / 8 抖动 | 0.0074 / 0.0472 |
| Sony | `ILCE-7CM2` | #6869 ARW 14b | 1 | RGGB 16b | 0 / 14,833,152 | 10,911,776 / 8 抖动 | 0.0088 / 0.0452 |
| Sony | `ILCE-7CR` | #7036 ARW 14b | 1 | RGGB 16b | 0 / 26,350,720 | 19,441,635 / 4 抖动 | 0.0070 / 0.0124 |
| Sony | `ILCE-7M4` | #6936 ARW 14b | 1 | RGGB 16b | 0 / 14,833,152 | 10,651,751 / 8 抖动 | 0.0056 / 0.0131 |
| Sony | `ILCE-7M5` | #8849 ARW 14b | 1 | RGGB 16b | 0 / 14,328,320 | LibRaw 无法解包 | 0.0044 / 0.0129 |
| Sony | `ILCE-7RM3` | #2045 ARW 14b | 1 | RGGB 16b | 0 / 42,560,000 | 29,545,005 / 3 | 0.0032 / 0.0175 |
| Sony | `ILCE-7RM5` | #6239 ARW 14b | 1 | RGGB 16b | 0 / 26,350,720 | 19,019,873 / 8 抖动 | 0.0038 / 0.0132 |
| Sony | `ILCE-7S` | #1582 ARW 14b | 1 | RGGB 16b | 0 / 5,271,552 | 3,832,143 / 8 | 0.0040 / 0.0151 |
| Sony | `ILCE-7SM2` | #1080 ARW 12b | 1 | RGGB 16b | 0 / 12,212,224 | 9,397,069 / 8 抖动 | 0.0069 / 0.0229 |
| Sony | `ILCE-9M3` | #7367 ARW 14b | 1 | RGGB 16b | 0 / 10,507,264 | 7,491,172 / 8 抖动 | 0.0042 / 0.0107 |
| Sony | `ILME-FX2` | #8811 ARW | 1 | RGB 16b | 0 / 27,525,120 | 13,782,398 / 16139 | 0.0015 / 0.0041 |
| Sony | `ILME-FX3` | #6874 ARW 14b | 1 | RGGB 16b | 0 / 12,212,224 | 9,160,839 / 2 抖动 | 0.0089 / 0.0221 |
| Sony | `ILME-FX30` | #6499 ARW 12b | 1 | RGGB 16b | 0 / 26,141,696 | 19,708,336 / 8 抖动 | 0.0046 / 0.0185 |
| Sony | `ZV-1M2` | #8461 ARW 12b | 1 | RGGB 16b | 0 / 20,210,688 | 14,091,835 / 8 抖动 | 0.0051 / 0.0128 |
| Sony | `ZV-E1` | #6813 ARW 14b | 1 | RGGB 16b | 0 / 14,155,776 | 相同 | 0.0118 / 0.0289 |
| Sony | `ZV-E10M2` | #8022 ARW 12b | 1 | RGGB 16b | 0 / 26,141,696 | 19,714,093 / 8 抖动 | 0.0051 / 0.0132 |

以下文件的扩展名虽然不是 `.dng`，但原片已经有 DNGVersion 标签。改写结果单列，不计入上表。

| 品牌与机型 | 原片编号 | 原片版本 | 改写后排列 | DNG | 原片 | RGB |
| --- | --- | --- | --- | ---: | ---: | ---: |
| GoPro `HERO5 Black` | #936 GPR 16b | 1.3.0.0 | RGGB 16b | 0 / 12,000,000 | LibRaw 无法解包 | 0.0176 / 0.1075 |
| Canon `PowerShot S2 IS` | #941 CR2 10b | 1.1.0.0 | RGGB 10b | 0 / 5,258,496 | 相同 | 0.0045 / 0.0084 |
| GoPro `HERO6 Black` | #2557 GPR 16b | 1.3.0.0 | RGGB 16b | 0 / 12,000,000 | LibRaw 无法解包 | 0.0218 / 0.0311 |
| GoPro `HERO7 Black` | #2908 GPR 16b | 1.3.0.0 | RGGB 16b | 0 / 12,000,000 | LibRaw 无法解包 | 0.0039 / 0.0135 |
| GoPro `HERO8 Black` | #3949 GPR 16b | 1.3.0.0 | RGGB 16b | 0 / 12,000,000 | LibRaw 无法解包 | 0.0047 / 0.0150 |
| GoPro `HERO9 Black` | #4483 GPR 16b | 1.3.0.0 | RGGB 16b | 0 / 23,251,968 | LibRaw 无法解包 | 0.0047 / 0.0107 |
| Canon `Canon PowerShot A610` | #4811 CRW 10b | 1.3.0.0 | RGGB 10b | 0 / 5,258,496 | 相同 | 0.0026 / 0.2866 |
| GoPro `HERO10 Black` | #4883 GPR 16b | 1.3.0.0 | GBRG 16b | 0 / 23,251,968 | LibRaw 无法解包 | 0.0070 / 0.0189 |
| GoPro `HERO11 Black` | #7319 GPR 16b | 1.3.0.0 | GBRG 16b | 0 / 27,127,296 | LibRaw 无法解包 | 0.0052 / 0.0206 |
| GoPro `FUSION` | #7371 GPR 16b | 1.3.0.0 | RGGB 16b | 0 / 9,312,000 | LibRaw 无法解包 | 0.0324 / 0.1829 |

**保留 Super CCD 交错排列。** 对上表中用 Super CCD 拍摄的 RAF 另加 `--staggered keep`，保留单通道滤阵。6 份共 34,269,824 个采样与原片及两套 DNG 参照逐值相同，单列结果，不重复计入相机和样片数。Adobe SDK 对错位感光点作双线性插值，moondng [按物理位置拟合邻域](../pattern.mbt)，成片误差与默认输出的三通道图分别报告。

| 原片与机型 | CFALayout | 主图 | DNG | 原片 | RGB |
| --- | ---: | --- | ---: | ---: | ---: |
| #1970 FinePix S5200 | 4 | 1904 × 2776 | 0 / 5,285,504 | 相同 | 0.1626 / 1.1011 |
| #2726 FinePix S5000 | 4 | 1472 × 2160 | 0 / 3,179,520 | 相同 | 0.4312 / 2.3417 |
| #3122 FinePix S6500fd | 2 | 4224 × 1544 | 0 / 6,521,856 | 相同 | 0.2350 / 0.8719 |
| #3495 FinePix S7000 | 4 | 2048 × 3080 | 0 / 6,307,840 | 相同 | 0.2236 / 0.9555 |
| #3562 FinePix S2Pro | 2 | 2944 × 2192 | 0 / 6,453,248 | 相同 | 0.0830 / 0.8398 |
| #5549 FinePix S6000fd | 2 | 4224 × 1544 | 0 / 6,521,856 | 相同 | 0.9601 / 2.2308 |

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
- Canon Powershot A620（CRW，#2889）。未找到对应解码器。
- Nikon Z6_3（NEF，#7810、#7808、#7809、#7811）。不支持高效率压缩。
- Nikon Z6_3（NEF，#7814、#7812）。不支持高效率★压缩。
- RaspberryPi RP_imx219（RAW，#4200）。未找到对应解码器。
- Light L16（LRI，#4445）。未找到对应解码器。
- Sigma SD14（X3F，#4462）。缺少 TIFF Make 标签。
- Nikon Z f（NEF，#6887）。不支持高效率压缩。

### 逐份说明

- **#941、#4811**。Canon PowerShot S2 IS 的 CR2 和 PowerShot A610 的 CRW 实际是 CHDK 写出的 DNG 1.1 和 1.3。两份原片各有 5,258,496 个 10 位采样，重写后都逐个相同。
- **#1271、#1765**。两份 CHDK 原始数据都是 7,710,960 字节。样片库分别写作 PowerShot A540 和 S3 IS，[dnglab 按文件大小匹配无文件头的原始数据](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/mod.rs#L1061-L1069)，两份都写成 S3 IS。每份的 6,168,768 个值都和原片一致，只计 S3 IS 一款，不能据此确认 A540 的相机配置。
- **#1307、#1746、#1981**。Canon EOS D30、PowerShot G5 和 PowerShot A640 也缺少拍摄白平衡。采用 D55 回退后，三份都能按默认白平衡显影。#1981 是 CHDK 的 10 位原始数据，转成 16 位 DNG 后白电平为 1023，10,356,192 个采样和原片相同。
- **#1347**。Kodak DCS760C 的 DCR 由 [LibRaw 直接查表](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/kodak_decoders.cpp#L420-L440)。[dnglab 的 DCR 解码](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/dcr.rs#L181-L198)以 0 初始化[抖动函数](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/bits.rs#L209-L249)，状态一直为 0，取每个表项的下界。本片 6,128,640 个值全部比直接查表低 1。
- **#2319**。Kodak DCS Pro 14nx 的 DCR 同样按 #1347 取查表下界。下界由相邻表项的间距决定，转换后比直接查表低 1、2、3、4、5 的采样依次有 12,463,937、1,137,546、603、55、51 个。用原片 1,024 项线性化表逐值重算，13,602,192 个值全同。例如 (x, y) = (2545, 259) 所在的连续三个表项依次为 2656、2665、2675，直接查表得到 2665，dnglab 下调 5 得到 2660。
- **#2635**。Kodak DCS Pro SLR/n 的 DCR 也走 #1347 的查表路径。原片中 727 个零保持为零，其余 13,601,465 个值各减 1。把原片各值减 1 后限制在非负范围，逐个重现了 DNG 的 13,602,192 个值。
- **#1351**。Sony DSC-F828 的四色滤阵由红、青、绿、蓝组成。与 #2338 相同，转换后缺少拍摄白平衡。修复版输出 3264 × 2448，原片、DNG 和两套参照的 8,265,600 个值都相同。裁剪区的 7,990,272 个感光点经黑白电平校正后仍与 SDK 全同，差异出现在去马赛克时。用同色相邻点做双线性插值，逐值复现 SDK 四个通道的 31,961,088 个值。moondng 按[实际位置对邻点加权拟合](../pattern.mbt)，诊断图输出的红、绿、蓝三通道在各自实测位置均与 SDK 相同，在插值位置有差异。用 SDK 校正后的感光点按距离的四次方倒数加权重算，和 moondng 的三个通道最多差 1 个 16 位码值。
- **#1785**。Nikon D1X 的旧式 MakerNote 存有 567 点线性化曲线。用种子 3473259 按 #5227 的方法重放抖动，5,333,072 个值全部吻合。
- Olympus ORF 中，[dnglab 按图像高度解包](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/orf.rs#L228-L246)，[LibRaw 对 Olympus 高度向上取偶数](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/metadata/identify.cpp#L2239-L2262)，下列原片直读会多一行。按 DNG 尺寸核对，重叠部分逐值相同。#1799 C5060WZ（2608 × 1949，5,082,992 个值）、#780 C7070WZ（3088 × 2309，7,130,192 个值）、#2420 SP510UZ（3088 × 2309，7,130,192 个值）、#8609 SP550UZ（3088 × 2309，7,130,192 个值）。
- **#2012、#2390、#4729、#5674**。样片库分别列作 A570 IS、PowerShot A550、PowerShot A620 和 IXUS 75，原片均为 9,219,600 字节。与 #1271 的情况相同，dnglab 将四份都认成 PowerShot A620。各有 7,375,680 个原值与原片相同，按转换后的配置计一款。
- **#2014、#2023**。Leaf Credo 40 的 IIQ Sv2 和 Phase One IQ140 的 IIQ Sv2 Sensor+ 都与 #8010 一样，在不同阶段做传感器校正。两份 DNG 的黑电平均为 0。与解包原片相比，最常见的差分别是 −1022（2,832,442 处）和 −1026（64,176 处）。#2014 在 (x, y) = (3156, 2160) 达到最大差 1,170，LibRaw 读出 14,580，`dnglab analyze --raw-pixel` 读出 13,410，后者与 DNG 的 40,811,392 个值全部一致。
- **#2037**。Canon EOS-1D Mark III 的 CR2 宽 3984 像素。[LibRaw 解包时将每个采样的写入位置提前两个像素](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/decoders_dcraw.cpp#L588-L595)，有效区[从第 76 列开始](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/metadata/identify.cpp#L233)（从 0 数），DNG 从第 78 列开始。跳过 DNG 开头的 264、1104 和 LibRaw 末尾的两个零，剩余 10,446,046 个采样逐个相同。表中列出未对齐时的差异。
- **#2045**。Sony ILCE-7RM3 的压缩 ARW 中，曲线标签 28688 的四个值为 8000、10400、12900、14100。右移两位得到 #1582 的四个拐点，按行重放抖动后 42,560,000 个采样全同。直接查表时能复现 29,545,005 处差异，最大差为 3。
- **#2073**。Canon PowerShot G1 的 2 × 2 滤色阵列有绿、品红、黄、青四种颜色，白电平为 1023。CRW 与 DNG 的 3,344,640 个采样值逐个相同。
- **佳能 sRAW1 / sRAW2**。原片是降采样的 YCbCr，两个解码器都先还原成 RGB。[dnglab](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/cr2.rs#L786-L860) 与 [LibRaw](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/decoders_dcraw.cpp#L723-L753) 的[白平衡系数处理](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/metadata/canon.cpp#L779-L789)和定标不同，乘积分别右移 8 位和 10 位。表中列出全部差异数，下面以首个像素为例，箭头从直读原片指向 DNG。
  - #2102 EOS 40D sRAW2。(878, 1103, 465) → (3080, 3866, 1631)。
  - #1794 EOS 50D sRAW2。(383, 764, 502) → (1338, 2691, 1747)。
  - #1595 EOS 5D Mark II sRAW2。(569, 778, 219) → (1998, 2719, 774)。
  - #772 EOS 5D Mark III sRAW1。(308, 404, 134) → (817, 1240, 504)。
  - #995 EOS 60D sRAW2。(514, 742, 352) → (1810, 2591, 1244)。
  - #801 EOS 6D sRAW2。(2947, 7027, 5525) → (8940, 21540, 17158)。
  - #786 EOS 70D sRAW2。(766, 2071, 1678) → (2551, 6348, 4682)。
  - #129 EOS 7D sRAW2。(86, 87, 40) → (293, 315, 137)。
  - #1066 EOS 7D Mark II sRAW2。(1273, 2687, 1723) → (3912, 8240, 5277)。
  - #4260 EOS-1D Mark IV sRAW2。(1665, 3638, 2277) → (5839, 12737, 7987)。
  - #1060 EOS-1D X Mark II sRAW2。(264, 765, 761) → (811, 2344, 2340)。
- **#2338**。Kodak DC120 的原片是 8 位 KDC，DNG 用 16 位存放，白电平仍为 255。DNG 没写拍摄白平衡，SDK 给出警告并使用 D55，原生版 `42b9030` 读对了全部采样，默认显影却报错。从 `99781e5` 起回退到 D55，本次原生版输出 1280 × 960。另用一对 32 × 32 的测试图对照缺省白平衡和显式白点 (0.3324, 0.3474)，SDK 的两幅成片相同，修复版的两幅也逐字节相同。DNG 的横向缩放使 832 × 960 的裁剪区输出为 1280 × 960。在转换后的 DNG 副本里只把横向 `DefaultScale` 从 80/52 改为 1，成片块误差 p95 从 0.3164 降到 0.0027。
- **#2346**。Sony DSLR-A100 的 ARW 从右向左逐列解码。[dnglab](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/arw.rs#L335-L342) 写出 3880 × 2608，[LibRaw 额外解出左侧一列并减去一行](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/metadata/identify.cpp#L3182-L3194)。跳过原片的第一列，前 2607 行共 10,115,160 个值全部一致。[LibRaw 只写入调整后高度内的行](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/decoders_dcraw.cpp#L1371-L1383)，缓冲区末行是 0，DNG 末行范围为 70–2631。
- **#2465**。Kodak EOS DCS 3 的 TIFF 含有 [256 项灰度表](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/dcs.rs#L57-L68)。以每行前 4 个字节为种子，按 [dnglab 的解包步骤](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decompressors/packed.rs#L308-L337)重放抖动，1,310,720 个值和 DNG 完全相同。直接查表可重现 1,217,430 处差异和最大差 23。这份 DNG 也缺拍摄白平衡。
- **#2573**。Kodak DCS520C 的 12 位 TIFF 采用无损 JPEG，[dnglab 用 CR2 解码器处理它](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/mod.rs#L1151-L1155)。用原片 4096 项灰度表和第一个码值 482 作种子，[重放抖动](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/cr2.rs#L119-L132)后 2,013,760 个值与 DNG 全相同，直接查表可重现 1,435,042 处差异和最大差 15。
- **Fujifilm Super CCD**。LibRaw 读 RAF 时返回单通道交错采样。[dnglab 默认先去马赛克](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/dng/convert.rs#L401-L414)，输出三通道 LinearRaw，原值无法按同一坐标逐个对比。按交错方向把有效区的宽或高扩为两倍，尺寸按旋转前的宽 × 高列出。#5549 和 #3122 的 `ActiveArea` 都从左右各去掉 64 列。这两份的机型名是[同机地区别名](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/metadata/normalize_model.cpp#L415)，合计一款。#3562 FinePix S2Pro（2944 × 2192 → 2944 × 4384）、#2726 FinePix S5000（1472 × 2160 → 2944 × 2160）、#1970 FinePix S5200（1904 × 2776 → 3808 × 2776）、#5549 FinePix S6000fd（4224 × 1544 → 有效区 4096 × 1544 → 4096 × 3088）、#3122 FinePix S6500fd（4224 × 1544 → 有效区 4096 × 1544 → 4096 × 3088）、#3495 FinePix S7000（2048 × 3080 → 4096 × 3080）。
- **#2851**。原片清单把本机列作 Hasselblad H3D，表中用转换后 DNG 的 Model 字段 `H4D-H3D`，只计一款。
- **#2908**。GoPro HERO7 Black 的 GPR 已带 DNG 1.3 文件头，主图压缩编号为 9。与重写表中其余标明无法解包的 GPR 一样，本机 LibRaw 0.22.3 对原片返回“不支持的格式”。重写后 #2908 的 1200 万个 DNG 采样可全部核对。#4883 HERO10 Black 的重写文件缺拍摄白平衡，改用 D55 回退后可显影，23,251,968 个采样也与两套参照一致。
- **#3497**。ARRI ALEXA Mini 的 ARI 原片在 LibRaw 打开阶段就报格式不支持。转成 BGGR 的 DNG 后，三方读出的 7,539,648 个值全相同。
- **#4051**。Hasselblad Lunar 的 ARW 与 #1582 用同一套曲线拐点。用同样的方法逐行重放抖动，24,337,152 个值全部匹配。跳过抖动则可重现相对原片的 17,640,577 处差异，最大差为 2。
- **#4190、#5064、#6001、#6009、#6668、#7271、#7302、#7749、#7807、#8509、#8771**。这些 Fujifilm 机型的 6 × 6 X-Trans 采用[绿色拟合和色差插值](verification.md)，与 SDK 去马赛克后的成片存在差异。各份原片和 DNG 的采样都逐值相同，成片块误差见上表。
- **#4367**。Phase One P20+ 的 IIQ S 在转换时扣去 1024 的黑电平，修复坏列并做平场校正，DNG 黑电平为 0。与直读原片差异最大的位置 (x, y) = (3180, 20) 落在 dnglab 日志标明的三条坏列之一。LibRaw 读出 29,468，写入前的 `dnglab analyze --raw-pixel` 已给出 9,841，全部 17,065,152 个值均与 DNG 相同。
- **#4456**。Nikon E5700 的 NEF 有绿、品红、黄、青四种滤色片，和 #2073 的 2 × 2 排列相同。4,956,224 个原值均与原片一致。
- **#7082**。Pentax K-3 Mark III Monochrome 的 26,628,096 个原值逐个相同。成片中位差 28.6497，原因是[单色显示曲线](verification.md)不同。用 256 × 256 的单色灰阶图测量 SDK 对全部 65,536 个输入值的响应，应用到 moondng 的 RGB16 线性输出。6192 × 4128 成片的 99,846 个完整块的平均 RGB 与 SDK 全部一致。表中仍列两边原来的显示结果。
- **#7745、#7765、#7818**。样片库把这些 NEF 标为 8 位，主图实际为 14 位。以 #7745 为例，这个压缩版本用[恒等表再加抖动](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/nef.rs#L688-L763)，24,498,560 个值中有 18,375,539 个比直接解包低 1，其余相同。
- **#8010**。Phase One P40+ 的 IIQ S 经 [dnglab](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/iiq.rs#L592-L649) 做过包括黑电平在内的传感器校正，DNG 的黑电平标为 0。[LibRaw 的这一步](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/preprocessing/raw2image.cpp#L62-L79)在解包后的 raw2image 阶段。这份原片最常见的差为 −1024，有 184,860 个采样，不能用固定偏移消除所有差异。绝对差超过 32,767 的 27 个值在写入前已经变成 0。最大差出现在 (x, y) = (1568, 2582)，LibRaw 给出 65,508，`dnglab analyze --raw-pixel` 给出 0，后者全部 10,363,904 个值与 DNG 相同。
- **#2767**。Phase One P65+ 的 IIQ S 同样在转换时做传感器校正，DNG 黑电平为 0。与直读原片相比，最常见的差为 −968（121,759 处），绝对差超过 32,767 的 4 个点在转换时均变成 0。以峰值处为例，按零起点的 (x, y) = (3404, 3203)，LibRaw 给出 65,532，写入前的 `dnglab analyze --raw-pixel` 已给出 0。该命令的全部 15,522,304 个值和 DNG 相同。
- **#8849**。Sony ILCE-7M5 的 14 位 ARW 主图压缩值为 32766，[dnglab 按 ARW6 处理](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/arw.rs#L148-L160)，本机 LibRaw 0.22.3 在打开阶段报格式不支持。转成 4640 × 3088 的 DNG 后，14,328,320 个采样与两套参照逐个相同。
- 原片列标“末行”的 NEF，LibRaw 对[D40X、D60、D80、D3000](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/metadata/identify.cpp#L2083-L2090)和[Nikon 1 系列](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/metadata/identify.cpp#L2198-L2205)分别扣去 3 行和 2 行，[解码只写到调整后的高度](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/decoders_dcraw.cpp#L918-L943)。直读原片的缓冲区末尾全为 0，DNG 保存了这些行。其余各行按 #5227 重放抖动后逐个相同。
  - #1171 末 2 行取值 6–756，其余 14,238,840 个值重放前最大差 5，种子 16261095。
  - #1814 末 2 行取值 0–1621（其中 70 个值为 0），其余 14,238,840 个值重放前最大差 5，种子 16341554。
  - #5661 末 2 行取值 13–822，其余 10,272,696 个值重放前最大差 5，种子 16369463。
  - #1693 末 2 行取值 0–507（其中 198 个值为 0），其余 14,238,840 个值重放前最大差 4，种子 16293861。
  - #2161 末 3 行取值 97–127，其余 10,201,152 个值重放前最大差 7，种子 14317366。
  - #804 末 3 行取值 89–121，其余 10,201,152 个值重放前最大差 8，种子 13562246。
  - #3698 末 3 行取值 97–127，其余 10,201,152 个值重放前最大差 8，种子 5845743。
  - #2104 末 3 行取值 96–112，其余 10,201,152 个值重放前最大差 7，种子 15384243。
- 原片列带“抖动”的 NEF 也按 #5227 的方法逐份重算，每份都重现了 DNG 的全部采样。按曲线分组，括号内是每份原片的种子。
  - 257 点，#923（9234830）、#928（2862521）、#961（16577784）、#1325（12841467）、#1341（16315361）、#1386（16332772）、#2210（16318436）、#2221（13067262）、#2255（16376807）、#2956（13275386）、#3055（16579576）、#3516（16377831）、#4229（16366567）、#5207（16333797）。
  - 683 点，#1117（5679575）、#1282（13956975）、#2060（16605949）、#3618（16424940）、#8079（16285504）、#9065（16568060）、#9066（922324）。
  - 恒等表，#2518（15361967）、#3587（15559610）、#4723（13994659）、#4813（13794655）、#5812（13634827）、#6885（15507955）、#7745（13902500）、#7765（15532531）、#7818（13963906）。
- **#5227**。Nikon D2H 的有损 NEF 带有 683 点线性化曲线。[LibRaw 直接查表](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/decoders_dcraw.cpp#L918-L943)，[dnglab 解压时还加抖动](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/nef.rs#L701-L763)。取压缩流开头的 24 位作种子（16372498），用原片曲线重算，4,113,408 个值都与转换结果相同。
- 下列 ARW 按 #1582 的方法，用原片曲线和各行开头的 16 位种子逐点重算，全部复现了转换后 DNG 的原值。按曲线拐点分组。
  - #1080、#2088、#2349、#2521、#6239、#6499、#6735、#6869、#6874、#6936、#7036、#7367、#7826、#7835、#8022、#8096、#8461，拐点为 2000、2600、3225、3525。
- **#1582**。Sony ILCE-7S 的压缩 ARW 也有[查表](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/decoders_dcraw.cpp#L1461-L1489)和[按行抖动](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/arw.rs#L422-L454)之别。用 DNG 的码值分布反推曲线拐点，再重放抖动，5,271,552 个值都与 DNG 相同。直接查表也重现了原片对照的差异个数和最大差。
- **#5424**。Olympus E-10 的大端 16 位原始字，dnglab 取高 12 位，LibRaw 取高 10 位。逐个验证，DNG 码值右移 2 位后全相同，其中 3 个原始字在这两位上有非零信息。
- **#8811、#8547**。Sony ILME-FX2 和 DSC-RX1RM3 的小尺寸 ARW 存放水平色度抽样的 YCbCr。[LibRaw](https://github.com/LibRaw/LibRaw/blob/0.22.3/src/decoders/sonycc.cpp#L211-L231) 复制相邻色度，[dnglab](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/decoders/arw.rs#L557-L567) 在 512 像素宽的块内做水平插值，两者的 [RGB 换算系数](https://github.com/dnglab/dnglab/blob/v0.9.0/rawler/src/imgop/yuv.rs#L10-L57) 也有差别。从同一组 YCbCr 重算，能逐值复现两边的 RGB。两份原片各有 13,782,398 处和 29,358,599 处差异，重算后全部对上。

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
- 浮点马赛克和三通道浮点 LinearRaw 直接比较 LibRaw 解包后的单精度值，关闭自动转整数。若通过 `--libraw-compare` 指定已有的对照程序，请用本版源码重新编译以支持浮点输出。
- 每个 CFA 感光点有两路整数读数时，LibRaw 通过 `shot_select` 分两次解包。脚本在 `readings` 里分别列出两路结果，外层是合计。
- `original` 直接和 LibRaw 解包原片的值比较，要求行列数和通道数相同。转换器若裁切、缩放或改过数值，不能把差异归到 DNG 解码器。
- 成片用 [项目的 Adobe 对照设置](../tools/verify_display.py)，忽略增强附图、关闭 SDK 自动黑场，缺少曲线时在临时副本里给双方加恒等曲线。比较 16 位 sRGB 成片中完整 16 × 16 块的平均 RGB，按块取三个通道中最大的绝对差，以 0–255 为单位报告中位数和第 95 百分位。边缘不满一块的区域只参加原值对照。统计值没有设合格线。不同的去马赛克、色彩处理和量化都会影响成片数值。

## Adobe DNG SDK 重写 · Rewritten DNGs

用 `dng_validate` 1.7.1 (2835) 对 22 份 CC0 输入及下述合成用例做了 89 次测试。写出 **81 份 DNG**，另有 6 次只输出预览、2 次写出失败。这里按选项计数，同一文件多次重写会重复计入采样数，不计入上面的机型统计。

- 68 份主图的 689,523,984 个采样与 LibRaw 和 Adobe 阶段 1 全部一致，包括两份原本就用有损 JPEG 的 DNG。
- 13 份有损 JPEG XL 主图的 10,416,128 个采样中，**51,260 个相差 1 级**。LibRaw 在这里调用 Adobe SDK。另用 `djxl` 0.13.0 逐块解为 16 位并还原行列交错，结果与 Adobe 逐值相同。[有损 JPEG XL 的误差](jpeg-xl-limits.md)只适用于本批样本和构建。上面的目录脚本会为这些文件返回 1。

用 #2671 的有损马赛克和额外一张 48×27 缩略图分开检查浮点重建与取整。与 libjxl 的浮点结果相比，量化前的最大绝对差分别折合 0.03125 和 0.05078 级。用单精度缩放并按最近值取整（正中间取偶数），libjxl 的两张结果与 Adobe 全同。只把 moondng 的最后一步换成这种取整，差异数从 2,882、35 降到 2,704、30。两步都会影响最终码值。额外缩略图不计入上面的总数。

例如，将 #2671 重写成有损马赛克 DNG 后重测。使用已链接 Adobe SDK 的 LibRaw 对照程序，构建说明见上文。

```sh
mkdir -p rewritten
dng_validate -lossyMosaicJXL -dng rewritten/2671.dng input/2671.dng
python3 tools/compare_cameras.py rewritten --libraw-compare /path/to/libraw_compare
```

“主图”按实际写出的标签列出排列、位深和压缩方式。LJPEG 为无损 JPEG，JXL 后的数字是 JXLDistance。“DNG”是各自对两套参照的差异数 / 总数，均包括存储边缘。“输入”对照 LibRaw 解包重写前的 DNG，列差异数 / 最大绝对差。成片仍按上文的统一 sRGB 设置重做，忽略增强图。附图另行比较。

| 输入编号 | 写出选项 | 主图 | 附图 | DNG | 输入 | RGB |
| --- | --- | --- | --- | ---: | ---: | ---: |
| #2671 | 默认 | CFA 16b · LJPEG | — | 0 / 518,400 | 相同 | 0.0063 / 0.0111 |
| #2671 | `-losslessJXL` | CFA 16b · JXL 0 | — | 0 / 518,400 | 相同 | 0.0063 / 0.0111 |
| #2671 | `-lossyMosaicJXL` | CFA 16b · JXL 0.2 | — | 2,882 / 518,400 | 518,400 / 61,728 | 0.0065 / 0.0118 |
| #2671 | `-proxy 384` | RGB 16b · JXL 1 | — | 1,989 / 248,832 | 缩至 384×216 | 0.0009 / 0.0020 |
| #2671 | `-b4` | CFA 16b · LJPEG | — | 0 / 518,400 | 相同 | 0.0061 / 0.0186 |
| #2671 | `-s 0` | CFA 16b · LJPEG | — | 0 / 518,400 | 相同 | 0.0063 / 0.0111 |
| #2671 | `-proxy 384 -losslessJXL` | RGB 16b · JXL 1 | — | 1,989 / 248,832 | 缩至 384×216 | 0.0009 / 0.0020 |
| #7279 | 默认 | CFA 16b · LJPEG | — | 0 / 2,110,240 | 相同 | 0.0241 / 0.1162 |
| #7279 | `-losslessJXL` | CFA 16b · JXL 0 | — | 0 / 2,110,240 | 相同 | 0.0241 / 0.1162 |
| #7279 | `-lossyMosaicJXL` | CFA 16b · JXL 0.2 | — | 9,499 / 2,162,560 | 2,110,229 / 64,521 | 0.0204 / 0.1049 |
| #7279 | `-proxy 384` | RGB 16b · JXL 1 | — | 1,605 / 248,832 | 缩至 384×216 | 0.0188 / 0.1039 |
| #7280 | 默认 | CFA 8b · LJPEG | — | 0 / 2,110,240 | 相同 | 0.0267 / 0.1125 |
| #7280 | `-losslessJXL` | CFA 8b · LJPEG | — | 0 / 2,110,240 | 相同 | 0.0267 / 0.1125 |
| #7280 | `-lossyMosaicJXL` | CFA 16b · JXL 0.2 | — | 9,389 / 2,162,560 | 2,110,221 / 65,280 | 0.0204 / 0.1026 |
| #7280 | `-proxy 384` | RGB 16b · JXL 1 | — | 1,548 / 248,832 | 缩至 384×216 | 0.0187 / 0.1037 |
| #2204 | 默认 | CFA 16b · LJPEG | — | 0 / 1,570,560 | 相同 | 0.0120 / 0.0304 |
| #2204 | `-losslessJXL` | CFA 16b · JXL 0 | — | 0 / 1,570,560 | 相同 | 0.0120 / 0.0304 |
| #2204 | `-lossyMosaicJXL` | CFA 16b · JXL 0.2 | — | 5,863 / 1,570,560 | 1,570,519 / 51,664 | 0.0128 / 0.0312 |
| #2204 | `-proxy 384` | RGB 16b · JXL 1 | — | 935 / 188,928 | 缩至 384×164 | 0.0050 / 0.0126 |
| #2649 | 默认 | CFA 16b · LJPEG | — | 0 / 2,073,600 | 相同 | 0.0114 / 0.0209 |
| #2649 | `-losslessJXL` | CFA 16b · JXL 0 | — | 0 / 2,073,600 | 相同 | 0.0114 / 0.0209 |
| #2649 | `-lossyMosaicJXL` | CFA 16b · JXL 0.2 | — | 10,632 / 2,073,600 | 2,073,600 / 63,156 | 0.0100 / 0.0165 |
| #2649 | `-proxy 384` | RGB 16b · JXL 1 | — | 1,440 / 247,680 | 缩至 384×215 | 0.0014 / 0.0031 |
| #2649 | `-b4` | CFA 16b · LJPEG | — | 0 / 2,073,600 | 相同 | 0.0157 / 0.0574 |
| #2649 | `-s 0` | CFA 16b · LJPEG | — | 0 / 2,073,600 | 相同 | 0.0114 / 0.0209 |
| #2649 | `-proxy 384 -losslessJXL` | RGB 16b · JXL 1 | — | 1,440 / 247,680 | 缩至 384×215 | 0.0014 / 0.0031 |
| #883 | 默认 | CFA 浮点 32b · Deflate | — | 0 / 23,384,000 | 相同 | 0.0015 / 0.0040 |
| #884 | 默认 | CFA 浮点 24b · Deflate | — | 0 / 23,384,000 | 相同 | 0.0015 / 0.0039 |
| #885 | 默认 | CFA 浮点 16b · Deflate | — | 0 / 23,384,000 | 相同 | 0.0015 / 0.0040 |
| #4178 | 默认 | CFA 浮点 32b · Deflate | — | 0 / 23,384,000 | 相同 | 0.0015 / 0.0040 |
| #4181 | 默认 | CFA 浮点 16b · Deflate | — | 0 / 23,384,000 | 相同 | 0.0015 / 0.0040 |
| #4183 | 默认 | CFA 浮点 24b · Deflate | — | 0 / 23,384,000 | 相同 | 0.0015 / 0.0040 |
| #1087 | 默认 | 单色 16b · LJPEG | — | 0 / 23,936,000 | 相同 | 12.2185 / 45.8504 |
| #1087 | `-losslessJXL` | 单色 16b · JXL 0 | — | 0 / 23,936,000 | 相同 | 12.2185 / 45.8504 |
| #7081 | 默认 | 单色 16b · LJPEG | — | 0 / 26,628,096 | 相同 | 32.4891 / 51.9673 |
| #7081 | `-losslessJXL` | 单色 16b · JXL 0 | — | 0 / 26,628,096 | 相同 | 32.4891 / 51.9673 |
| #6584 | 默认 | RGB 16b · LJPEG | — | 0 / 1,244,208 | 相同 | 0.0006 / 0.0022 |
| #6584 | `-losslessJXL` | RGB 16b · JXL 0 | — | 0 / 1,244,208 | 相同 | 0.0006 / 0.0022 |
| #1032 | 默认 | RGB 16b · LJPEG | — | 0 / 31,363,200 | 相同 | 0.0152 / 0.0367 |
| #1032 | `-losslessJXL` | RGB 16b · JXL 0 | — | 0 / 31,363,200 | 相同 | 0.0152 / 0.0367 |
| #1022 | 默认 | CFA 16b · LJPEG | — | 0 / 23,384,000 | 相同 | 0.0215 / 0.0395 |
| #1024 | 默认 | CFA 16b · LJPEG | — | 0 / 23,384,000 | 相同 | 0.0215 / 0.0395 |
| #1031 | 默认 | RGB 16b · LJPEG | — | 0 / 31,363,200 | 相同 | 0.0152 / 0.0367 |
| #1023 | 默认 | RGB 8b · JPEG | — | 0 / 66,355,200 | 相同 | 0.0155 / 0.0353 |
| #1033 | 默认 | RGB 8b · JPEG | — | 0 / 31,363,200 | 相同 | 0.0156 / 0.0368 |
| #7023 | 默认 | CFA 16b · LJPEG | 增强 | 0 / 20,646,144 | 相同 | 0.0061 / 0.0091 |
| #7023 | `-losslessJXL` | CFA 16b · JXL 0 | 增强 | 0 / 20,646,144 | 相同 | 0.0061 / 0.0091 |
| #7023 | `-ignoreEnhanced` | CFA 16b · LJPEG | — | 0 / 20,646,144 | 相同 | 0.0061 / 0.0091 |
| #7023 | `-ignoreEnhanced -losslessJXL` | CFA 16b · JXL 0 | — | 0 / 20,646,144 | 相同 | 0.0061 / 0.0091 |
| #2671 合成 | 默认 | CFA 16b · LJPEG | 透明度、深度、增强、语义 | 0 / 518,400 | 相同 | 95.4553 / 183.6219 |
| #2671 合成 | `-ignoreEnhanced` | CFA 16b · LJPEG | 透明度、深度、语义 | 0 / 518,400 | 相同 | 95.4553 / 183.6219 |
| #2671 合成 | `-losslessJXL` | CFA 16b · JXL 0 | 透明度、深度、增强、语义 | 0 / 518,400 | 相同 | 95.4553 / 183.6219 |
| #2671 合成 | `-proxy 384` | RGB 16b · JXL 1 | 透明度、深度、语义 | 2,049 / 248,832 | 缩至 384×216 | 106.4468 / 201.6503 |
| #2671 合成 | `-transparency alpha -depthMap depth` | CFA 16b · LJPEG | 透明度、深度、增强、语义 | 0 / 518,400 | 相同 | 95.4553 / 183.6219 |
| #2671 合成 | `-transparency alpha -depthMap depth -losslessJXL` | CFA 16b · JXL 0 | 透明度、深度、增强、语义 | 0 / 518,400 | 相同 | 95.4553 / 183.6219 |
| #4264 换遮罩编码 | 默认 | RGB 16b · LJPEG | 语义 | 0 / 36,578,304 | 相同 | 0.0081 / 0.0460 |
| #4264 换遮罩编码 | `-losslessJXL` | RGB 16b · JXL 0 | 语义 | 0 / 36,578,304 | 相同 | 0.0081 / 0.0460 |

### 写出选项与原片差异

- **马赛克与缩略图。** #2671 是 Canon EOS 60D，#2204、#2649 是 EOS 5D Mark III，#7279、#7280 是 SIGMA fp。`-lossyMosaicJXL` 先把黑、白电平调整到 0、65535，做非线性变换，在 OpcodeList2 中写回多项式，再以 2×2 行列交错编码。因此输入列出现大差值。两份 SIGMA 还各向左右补了 24 列，表中该列按 ActiveArea 与原来的 1936×1090 个值比较。`-proxy 384` 生成缩小的线性 RGB，无法逐点对应原滤阵。#2671、#2649 再加 `-losslessJXL`，两次生成的主图压缩数据分别相同，仍是 JXLDistance 1。#7280 的 8 位索引图单用 `-losslessJXL` 仍写成无损 JPEG。
- **颜色与预览。** #2671、#2649 用 `-b4` 或 `-s 0` 重写后，主图压缩数据都与各自默认值一致，四通道插值的成片略有变化。另有 **20 份**输出与各自默认行的主图压缩数据、逐值结果和成片统计全部相同，表中省去重复行。#2671、#2649 分别带 `-tif preview` 测了 `-cs1`、`-cs2 -16`、`-cs3 -32`、`-cs4`、`-cs5 -16`、`-cs6 -32`、`-csP3`、`-cs2020 -16`，各再测 `-v -d 4 -1 one -2 two -3 three`。#2649 和 EOS-1D X 的 #6584 各带 `-tif preview -profile`，分别选 `Canon EOS 5D Mark III`、`Adobe Standard`。这些参数控制配套 TIFF 或诊断输出。`-size`、`-min`、`-max` 分别设 384 时，SDK 只写预览 TIFF。#2671 依次为 480×270、960×540、480×270，#2649 为 480×268、1904×1064、480×268。
- **双读数。** 另用[合成双读数 CFA](../tools/verify_multicolor.py)去掉 ExtraSamples 标签，测 `-s 0`、`-s 1`，各再加一次 `-losslessJXL`。四份都写成无损 JPEG，128×96×2 共 24,576 个值逐份与已知输入和两套参照相同。选读数会改变阶段 3，未丢掉另一路。每份默认成片为 0.1296 / 0.1564，双方都显式选第二路时为 0.0325 / 0.0367。
- **能追溯到 CR2 的 Adobe DNG Converter 9.8 文件。** EOS 5D Mark III 的原文件名、拍摄时间、快门和焦距与 #771、#772 分别对应。#771（`5G4A9394.CR2`）对 #1022、#1024 各 23,384,000 个值完全相同。#1023 从 5920×3950 单通道转成 5760×3840 RGB8，无法逐点对应。#772（`5G4A9395.CR2`）是 sRAW1，LibRaw 与 Adobe 分别把亮度和色差信号转成 RGB。#1031、#1032 的三个线性输出逐值相同，但与直读 CR2 比各有 31,351,201 / 31,363,200 个值不同，最大差 9,515。首像素由 (308, 404, 134) 变为 (331, 311, 277)，全图峰值由 17,548 变为 16,383。#1033 还做了 8 位有损 JPEG 编码，直接比较码值有 31,356,211 个不同，最大差 17,293。按文件中的多项式展开到 16 位后为 31,362,381 个，最大差 59,978。#1023、#1033 的 JPEG 压缩数据在 SDK 重写前后都相同。
- **浮点。** 六份 HDRMerge 0.5.0 的 16、24、32 位样片都写成 Deflate，原有位深和数值不变。它们与 #771 的拍摄时间和曝光参数相符，但没有原文件名，不能确认来自同一张 CR2。作为补充对照，#883、#884、#885、#4178、#4181、#4183 与 #771 分别有 23,327,959、23,233,225、17,981,075、12,600,538、17,981,181、12,600,538 个值不同。有效区域最大差依次为 24、24、26、24、26、24。全幅最大差均为 213，位于有效区域外，浮点文件在这里写入 2047 或 2048，CR2 仍有 1882–2260 的读数。
- **单色成片。** Leica M Monochrom (Typ 246) #1087 和 PENTAX K-3 Mark III Monochrome #7081 的差异集中在灰阶曲线。用 65,536 级灰阶测出 Adobe 的响应，再将它应用到 moondng 的线性图，分别有 92,877 和 99,846 个完整图块，块均值全部相同。#7081 的 BaselineExposure 重写前为 −33177/65536，写回后为 −51/100。测曲线时用写回值，生成线性图时加 0.51 EV 抵消基线曝光。

### 增强图和遮罩

- Canon EOS 7D Mark II #7023 的增强图用有损 JXL（距离 0.01）。两份保留增强图的文件中，`moondng extract` 与 tifffile / imagecodecs 各有 157,503 / 60,510,960 个值相差 1。`-ignoreEnhanced` 去掉这层，同一种编码下的主图压缩数据未变。
- iPhone 12 Pro #4264 的 2016×1512 天空遮罩用一条 JPEG 存储。SDK 把遮罩放大到 4032×3024 后，默认和 `-losslessJXL` 都在写出时报告 `Compressed tile count mismatch`。在副本中只把遮罩改为未压缩的相同像素，核实输入遮罩 3,048,192 个值和主图压缩数据一致后重试。两份都能写出，放大后的遮罩各 12,192,768 个值与独立读取的 TIFF 像素相同。
- **#2671 合成**以原始阶段 1 为主图，附上亮度减半的阶段 3、绿色通道高 8 位的语义遮罩、水平透明度和垂直深度渐变。六次写出的所有附图均与 tifffile / imagecodecs 逐值一致。两次 `-transparency` 和 `-depthMap` 还各对照了导出的 TIFF，透明度和深度各 518,400 点全同。
- 合成样本的 RGB 列比较默认主图与 Adobe 的白底图。Adobe 在显示编码后合成白底，moondng 默认输出主图，`--mask 1 --background white` 在线性光下合成。显式选白底时，五份原尺寸图为 24.8648 / 41.5753，缩略图为 33.1111 / 49.1142。另将 moondng 的 16 位成片按 Adobe 的顺序合成，即每通道取 `65535 − (65535 − 码值) × 透明度 / 255` 再取整，误差分别降至 0.0030 / 0.0071 和 0.0005 / 0.0016。

## Google HDR+ 连拍 DNG · Burst photography

[Google HDR+ 数据集](https://storage.googleapis.com/hdrplusdata/README.html)的 20171106_subset 中，6 款手机共 12 组，每组抽两帧和一份合成图。36 份 DNG 主图共 **437,036,544 个采样，全部与 LibRaw 和 Adobe 阶段 1 逐值相同**。这 6 款机型单独统计。

取 `bursts/<组号>/payload_N<三位帧号>.dng` 中由 `reference_frame.txt` 标记的帧（从 0 开始）和另一帧，再取 `results_20171023/<组号>/merged.dng`。按[安卓官方设备表](https://source.android.com/docs/setup/reference/build-numbers)把 marlin 归为 Pixel XL、bullhead 归为 Nexus 5X。5a9e 的输入缺厂商和型号，Nexus 5 来自同组合成图。

帧号、DNG 差异数 / 总数、成片块误差中位数 / p95 均按参考帧、另一帧、合成图排列。“DNG”列对照同一文件的主图。另将合成图与 LibRaw 直接解包的参考帧比较。两边尺寸相同时用全幅，否则取合成图的 ActiveArea，与输入帧尺寸和滤阵相同。偏移为合成图左、上两侧跳过的像素数。

参考帧白电平是 1023，合成图是 16368。“合成与参考”列列出未缩放时的差异数、参考帧乘 16 后的差异数，以及后者的绝对差中位数 / p95（换回参考帧码值）。HDR+ 会配准并合并多帧，乘 16 仅统一白电平，多帧合成仍会改动原值。

| 手机 | 组号 | 帧号 | DNG | RGB | 偏移 (x, y) | 合成与参考 |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| Nexus 6P | `0030_20151214_101221_477` | 000<br>007<br>merged | 0 / 12,192,768<br>0 / 12,192,768<br>0 / 12,354,240 | 0.0272 / 0.0532<br>0.0126 / 0.0430<br>0.0364 / 0.0889 | 48, 2 | 12,192,768<br>11,832,433<br>0.6250 / 2.8125 |
| Pixel XL | `0127_20161107_171749_524` | 003<br>008<br>merged | 0 / 12,322,112<br>0 / 12,322,112<br>0 / 12,322,112 | 0.0106 / 0.0426<br>0.0104 / 0.0430<br>0.0121 / 0.0352 | 0, 0 | 12,322,112<br>12,228,946<br>2.3750 / 12.4375 |
| Pixel XL | `0047_20160609_133132_746` | 002<br>006<br>merged | 0 / 12,289,728<br>0 / 12,289,728<br>0 / 12,322,112 | 0.0134 / 0.0214<br>0.0134 / 0.0214<br>0.0478 / 0.0898 | 0, 8 | 12,289,728<br>12,188,003<br>2.0625 / 7.4375 |
| Pixel | `0132_20160917_175200_202` | 001<br>002<br>merged | 0 / 12,289,728<br>0 / 12,289,728<br>0 / 12,322,112 | 0.0057 / 0.0149<br>0.0057 / 0.0149<br>0.0046 / 0.0126 | 0, 8 | 12,289,728<br>12,062,767<br>1.0000 / 4.5000 |
| Nexus 6 | `33TJ_20150612_201525_012` | 000<br>009<br>merged | 0 / 13,128,960<br>0 / 13,128,960<br>0 / 13,128,960 | 0.0416 / 0.2220<br>0.0692 / 0.2501<br>0.0154 / 0.0920 | 0, 0 | 13,128,960<br>12,892,238<br>1.0000 / 5.2500 |
| Nexus 6 | `33TJ_20150606_224837_294` | 000<br>009<br>merged | 0 / 13,128,960<br>0 / 13,128,960<br>0 / 13,128,960 | 0.0038 / 0.0174<br>0.0067 / 0.0229<br>0.0254 / 0.0467 | 0, 0 | 13,128,960<br>13,095,630<br>6.4375 / 19.3125 |
| Nexus 5 | `5a9e_20141006_102246_788` | 000<br>005<br>merged | 0 / 8,081,920<br>0 / 8,081,920<br>0 / 8,081,920 | 0.0026 / 0.0061<br>0.0025 / 0.0061<br>0.0026 / 0.0068 | 0, 0 | 8,081,920<br>8,012,931<br>2.0625 / 7.8125 |
| Nexus 6P | `0030_20151121_161242_822` | 002<br>004<br>merged | 0 / 12,192,768<br>0 / 12,192,768<br>0 / 12,354,240 | 0.0243 / 0.1830<br>0.0239 / 0.1868<br>0.0107 / 0.0209 | 48, 2 | 12,192,768<br>11,966,477<br>0.9375 / 4.8750 |
| Nexus 6P | `5066_20151225_152852_273` | 003<br>002<br>merged | 0 / 12,192,768<br>0 / 12,192,768<br>0 / 12,354,240 | 0.0076 / 0.0396<br>0.0075 / 0.0364<br>0.0105 / 0.0305 | 48, 2 | 12,192,768<br>11,952,885<br>0.9375 / 4.8125 |
| Nexus 5X | `4742_20150918_130425_235` | 000<br>007<br>merged | 0 / 12,192,768<br>0 / 12,192,768<br>0 / 12,354,240 | 0.0164 / 0.2414<br>0.0272 / 0.2394<br>0.0114 / 0.0472 | 48, 2 | 12,192,768<br>11,936,783<br>0.8750 / 4.8750 |
| Pixel XL | `0127_20161018_111029_303` | 002<br>006<br>merged | 0 / 12,289,728<br>0 / 12,289,728<br>0 / 12,322,112 | 0.0121 / 0.0226<br>0.0115 / 0.0225<br>0.0307 / 0.0611 | 0, 8 | 12,289,728<br>12,216,476<br>2.8125 / 9.1875 |
| Nexus 6 | `33TJ_20150607_135208_428` | 000<br>009<br>merged | 0 / 13,128,960<br>0 / 13,128,960<br>0 / 13,128,960 | 0.5242 / 0.6438<br>0.5219 / 0.6404<br>0.0247 / 0.0293 | 0, 0 | 13,128,960<br>13,053,426<br>3.0000 / 9.6250 |

Nexus 6 的 `33TJ_20150607_135208_428` 两帧成片误差最大。两边去马赛克后的 16 位值最多相差 1 级。随后 SDK 会对两个光源各自的 ColorMatrix 做归一化并保留四位小数，moondng 直接插值文件中的矩阵。对照实验只在临时副本中按 SDK 处理两张矩阵，D50 白点映射后的最大分量分别从 0.9620、1.0684 调到约 1。两张 Adobe 成片各 37,992,192 个值均未变化，moondng 对 Adobe 的 p95 从 0.6438、0.6404 降到 0.0376、0.0374。

另三组输入帧也有相同现象。仅处理颜色矩阵，六张 Adobe 成片均逐值不变。按表中帧序，Nexus 6 的 `33TJ_20150612` 两帧 p95 降为 0.0221、0.0180，Nexus 5X 的 `4742` 两帧降为 0.0374、0.0541，Nexus 6P 的 `0030_20151121` 两帧降为 0.0225、0.0177。后两组没有裁去传感器边缘，去马赛克阶段超过 1 个 16 位码值的差异都在最外一圈像素内。

样片由 Samuel W. Hasinoff、Dillon Sharlet、Ryan Geiss、Andrew Adams、Jonathan T. Barron、Florian Kainz、Jiawen Chen 和 Marc Levoy 提供，见[论文与数据集](https://www.hdrplusdata.org/)，许可为 [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)。这里仅列测量结果。
