# moondng

[打开在线暗房](https://molang163.github.io/moondng/) · [下载离线版（含一张原片）](https://github.com/molang163/moondng/releases/latest/download/moondng-example.html) · [English](README.md) · [Mooncakes](https://mooncakes.io/docs/molang163/moondng) · [使用指南](docs/guide.zh-CN.md)

用纯 MoonBit 把相机或手机拍的 DNG 原片显影成照片。打开暗房，点一张样片，调曝光，再导出 JPEG。自己的照片也在本机处理，无需上传。

[0.5.2 实测](docs/cameras.md#phones-tested-with-052)中，命令行能显影全部 167 份手机原片，其中 165 份的传感器原值与 Adobe DNG SDK 逐个相同。

![暗房，电脑上调整照片，手机上查看感光点的读数](docs/darkroom.jpg)

图中是 LG H815 拍的 [CC0 样片 #1043](tools/samples.tsv)。在线暗房、离线下载和 Mooncakes 当前是 **0.5.2**。[一月版新功能](#一月版功能仅源码)需要 **`next/0.6` 源码**。

## 先显影一张真实照片

装好 Git 和 [MoonBit](https://www.moonbitlang.com/download/)，确认 `moonc` 不低于 **1.0.0-rc3**。在空目录里用 Bash 或 PowerShell 运行。首次需要联网，[这个示例](examples/develop/main.mbt)无需 C 编译器或 Python。

```sh
moon version --all
git clone --branch next/0.6 --depth 1 https://github.com/molang163/moondng.git
cd moondng
moon update
moon run examples/develop --target wasm --release -- examples/7280.dng _build/fp.png
```

打开 `_build/fp.png`，能看到红光下的自行车和色卡。仓库自带的[适马 fp 原片](docs/sources.md)按相机记录的范围裁成 1920 × 1080。重复运行请换输出文件名。

## 库调用示例

已有 MoonBit 工程只需最后一条安装命令。要用仓库里的原片试跑，请从仓库根目录开始，在旁边新建工程。Mooncakes 包里不含原片。

```sh
cd ..
moon new rawdemo
cd rawdemo
moon update
moon add molang163/moondng@0.5.2
```

把 `cmd/main/moon.pkg` 替换为

```moonbit
import {
  "molang163/moondng" @dng,
  "moonbitlang/core/async/fs",
}

supported_targets = "native+wasm"

pkgtype(kind: "executable")
```

把 `cmd/main/main.mbt` 替换为

```moonbit
async fn main {
  let raw = @dng.decode(@fs.read_binary("../moondng/examples/7280.dng"))
  let image = raw.develop(exposure=-0.5, bits=16)
  @fs.write_binary("fp16.png", image.png(), create_mode=CreateNew)
}
```

运行后，`rawdemo/fp16.png` 是曝光降低半档的 16 位成片。第二行回到源码仓库。

```sh
moon run cmd/main --target wasm --release
cd ../moondng
```

[读取拍摄信息、制作缩略图、逐行调色](examples/README.md) · [库接口和文件读写](docs/guide.zh-CN.md#库调用示例) · [场景接口](docs/guide.zh-CN.md#用仓库里的原片试跑场景接口)

## 命令行

在仓库根目录依次查看拍摄信息、检查兼容性和图像摘要、导出未裁剪的原值、显影成 16 位 PNG。

```sh
moon run cmd/moondng --target wasm --release -- info examples/7280.dng
moon run cmd/moondng --target wasm --release -- check examples/7280.dng
moon run cmd/moondng --target wasm --release -- raw examples/7280.dng _build/fp.raw
moon run cmd/moondng --target wasm --release -- develop examples/7280.dng _build/fp16.png --bits 16 --exposure -0.5
```

`check` 的 `image_digest.status` 显示 `absent`，表示这张适马原片没存图像摘要。有摘要的文件即使[改动一位](docs/verification.md#元数据与原件)后仍能出图，也可能检出 `mismatch`。

[原值格式](docs/guide.zh-CN.md#原值格式) · [全部显影选项](docs/guide.zh-CN.md#显影选项) · [原生编译与 PowerShell](docs/guide.zh-CN.md#用原生命令行查看压缩原片) · [与 TIFF 库对照](docs/guide.zh-CN.md#同一张照片tiff-库读到了什么)

## 在浏览器里使用暗房

下载后直接打开 `moondng-example.html`，断网也能用。选**调整**修图，或到**信息 → 显影过程**按 **1–4** 查看拜耳阵列、补色、白平衡和成片。可以导出 JPEG、PNG、PPM 或未经裁剪的 RAW 原值。

要用一月版，在仓库根目录运行下面的命令，再打开 `_build/moondng.html`。本页两处 `python3` 都需要 Python 3，Windows 上可用 `python`。[操作与快捷键](docs/guide.zh-CN.md#在浏览器里使用暗房) · [暗房原理](docs/studio.md)

```sh
python3 studio/build.py _build/moondng.html
```

## 一月版功能（仅源码）

点预设里的**[“相机”按钮](docs/camera-look.md)**，就能从内嵌预览的颜色和明暗开始微调。下面的命令下载佳能样片并打印调整参数，找不到可靠匹配时返回 `null`。

```sh
python3 tools/verify_raw.py --fetch-only --sample 2649 --cache "$HOME/.cache/moondng"
moon run cmd/moondng --target wasm --release -- camera-look "$HOME/.cache/moondng/2649.dng"
```

上面的佳能样片允许导出**[相机配置](docs/camera-profiles.md#standalone-dcp--外部相机配置)**。先存成 `.dcp`，再用它显影，也可以换成适合这台相机的其他配置文件。

```sh
moon run cmd/moondng --target wasm --release -- export-profile "$HOME/.cache/moondng/2649.dng" _build/canon.dcp
moon run cmd/moondng --target wasm --release -- develop "$HOME/.cache/moondng/2649.dng" _build/canon.png --camera-profile _build/canon.dcp
```

导出 JPEG 时把**高光**设为 **HDR**，就能得到一张 **[HDR 照片](docs/ultra-hdr.md)**。支持 HDR 的软件和屏幕能显示更亮的高光，其他设备仍能看普通 JPEG。

```sh
moon run cmd/moondng --target wasm --release -- develop examples/7280.dng _build/hdr.jpg --exposure 1 --ultra-hdr
```

调好一张，在导出面板点**存配方**，就能把这套调整用于单张照片或**[批量导出](docs/batch.md)**整个目录。下面两条命令会得到相同的 JPEG。

```sh
moon run cmd/moondng --target wasm --release -- develop examples/7280.dng _build/one.jpg --recipe examples/light.moondng.json
moon run cmd/moondng --target wasm --release -- batch examples _build/photos --recipe examples/light.moondng.json
```

**[写出 DNG](docs/writing.md)** 时，第一条命令把调整和新预览写进副本，保留原值。第二条用有损压缩给 DNG **瘦身**，[不保证更小](docs/writing-phones.md)，请留好原片。

```sh
moon run cmd/moondng --target wasm --release -- convert examples/7280.dng _build/copy.dng --recipe examples/edits.json
moon run cmd/moondng --target wasm --release -- convert examples/7280.dng _build/small.dng --lossy
```

**[连拍合成](docs/burst.md)** 能减少噪点，合成后仍可调白平衡。请自备同一场景、相同曝光的三张拜耳 DNG，按下面的路径放好。包围曝光需加 `--bracket`。

```sh
moon run cmd/moondng --target wasm --release -- burst shots/a.dng shots/b.dng shots/c.dng _build/night.dng
```

## 支持边界

库、命令行和暗房共用解码器。能读拜耳、X-Trans、单色和 LinearRaw DNG，不能直接读 CR3、NEF 或 ARW。尚未覆盖 DNG 1.7.1.0 的全部组合。见[标准覆盖表](docs/dng-coverage.md)、[实测机型](docs/cameras.md)和 [JPEG XL 限制](docs/jpeg-xl-limits.md)。

每张输入图及补齐边界后的每个图块最多 2.56 亿像素、5.12 亿个通道采样。浏览器单文件上限 256 MiB，命令行累计读取上限 512 MiB。内存不足时，更小的文件也可能打不开。

[详细范围](docs/guide.zh-CN.md#支持边界) · [元数据与原件](docs/metadata.md) · [预览、深度图与蒙版](docs/auxiliary-images.md) · [实现原理](docs/implementation.md)

## 如何验证

[![CI](https://github.com/molang163/moondng/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molang163/moondng/actions/workflows/ci.yml)

[持续集成](.github/workflows/ci.yml)在 Linux、macOS 和 Windows 上运行首页示例，逐字节比较 Wasm 和原生命令行的 PNG。[原值](docs/verification.md#传感器原值)与 LibRaw 等解码器逐个核对，[成片颜色](docs/verification.md#显影白点与基准曝光)与 Adobe DNG SDK 分块比较。[复现命令](tools/README.md) · [变更记录](CHANGELOG.md)

## 许可

[Apache-2.0](LICENSE) · [NOTICE](NOTICE) · [技术资料与样片许可](docs/sources.md)

[JPEG XL 解码器](internal/jxl/README.md)基于 [suica/jxl 0.1.1](docs/sources.md#jpeg-xl)（[MIT](internal/jxl/LICENSE-MIT)）。编码器使用了 libjxl-tiny 的部分代码（BSD-3-Clause）。

**This product includes DNG technology under license by Adobe.**

**This product includes Gain Map technology under license by Adobe.**
