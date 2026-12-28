# moondng

用纯 MoonBit 把相机和手机拍的 DNG 原片显影成照片，也能查看拍摄信息、导出传感器原值。

[打开在线暗房](https://molang163.github.io/moondng/) · [下载离线版（含一张原片）](https://github.com/molang163/moondng/releases/latest/download/moondng-example.html) · [English](README.md) · [Mooncakes](https://mooncakes.io/docs/molang163/moondng) · [使用指南](docs/guide.zh-CN.md)

在线版和离线版都只需支持 Wasm-GC 的浏览器。照片在本机处理，无需上传。

编译需要 [MoonBit](https://www.moonbitlang.com/download/) 的 `moonc` **1.0.0-rc3 或更新版本**。用 `moon version --all` 查看，版本过低时运行 `moon upgrade`。

![暗房，电脑上调整照片，手机上查看感光点的读数](docs/darkroom.jpg)

图中用暗房给 LG H815 拍的 [CC0 样片 #1043](tools/samples.tsv) 加了「通透」预设。手机放大镜里的颜色对应各感光点前的滤镜。另见[同一曝光下的三种补色算法对照](docs/verification.md#去马赛克)。

## 先显影一张真实照片

装好 Git 和 MoonBit。[Wasm 示例](examples/develop/main.mbt)首次运行需要联网，无需 C 编译器或 Python。

```sh
git clone https://github.com/molang163/moondng.git
cd moondng
moon update
```

在仓库根目录运行这一条命令。

```sh
moon run examples/develop --target wasm --release -- examples/7280.dng _build/fp.png
```

打开 `_build/fp.png`，能看到红光下的自行车和色卡。仓库自带一张 [CC0 授权的适马 fp 原片](docs/sources.md)。程序读取 1936 × 1090 的拜耳主图，按相机建议裁成 1920 × 1080 的 PNG。已有文件不会被覆盖，重跑请换输出名。

## 库调用示例

已有项目可用 `moon add molang163/moondng` 安装。要用上面的样片试跑，从仓库根目录开始，在旁边新建项目。Mooncakes 包里不含样片。

```sh
cd ..
moon new rawdemo
cd rawdemo
moon update
moon add molang163/moondng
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

[读取拍摄信息、制作缩略图、逐行调色](examples/README.md) · [库接口和文件读写](docs/guide.zh-CN.md#库调用示例) · [0.5.0 场景接口](docs/guide.zh-CN.md#用仓库里的原片试跑场景接口)

## 命令行

在仓库根目录运行。下面依次查看文件信息、检查兼容性和图像摘要、导出未裁剪的原值、显影成 16 位 PNG。

```sh
moon run cmd/moondng --target wasm --release -- info examples/7280.dng
moon run cmd/moondng --target wasm --release -- check examples/7280.dng
moon run cmd/moondng --target wasm --release -- raw examples/7280.dng _build/fp.raw
moon run cmd/moondng --target wasm --release -- develop examples/7280.dng _build/fp16.png --bits 16 --exposure -0.5
```

用[暗房配方](docs/guide.zh-CN.md#配方和连拍)显影、转存和批量导出。前三行可直接试，最后一行需要自己的同曝光 Bayer 连拍。

```sh
moon run cmd/moondng --target wasm --release -- develop examples/7280.dng _build/one.jpg --recipe examples/light.moondng.json
moon run cmd/moondng --target wasm --release -- convert examples/7280.dng _build/copy.dng --recipe examples/edits.json
moon run cmd/moondng --target wasm --release -- batch examples _build/photos --recipe examples/light.moondng.json
moon run cmd/moondng --target wasm --release -- burst shots/*.dng _build/night.dng
```

要检查图像数据是否损坏，导出前先运行 `check`，看 `image_digest.status`。在两份带图像摘要的原片副本中[各翻转一个采样值的最低位](docs/verification.md#元数据与原件)后，照片仍能导出，结果却从 `match` 变成了 `mismatch`。附带的适马样片没有图像摘要，结果为 `absent`。

[原值格式](docs/guide.zh-CN.md#原值格式) · [全部显影选项](docs/guide.zh-CN.md#显影选项) · [原生编译与 PowerShell](docs/guide.zh-CN.md#用原生命令行查看压缩原片) · [与 TIFF 库对照](docs/guide.zh-CN.md#同一张照片tiff-库读到了什么)

## 在浏览器里使用暗房

打开下载的 `moondng-example.html`，点样片或拖入自己的 DNG。调整曝光，导出 PNG 或保存 RAW 原值。照片在本机处理，断网也能用。

在 0.5.0 的「调整」面板里修图。打开「信息 → 显影过程」，按 **1–4** 依次查看拜耳原片、补色、白平衡和成片。

要自己构建离线版，在仓库根目录运行以下命令。Windows 可用 `python` 代替 `python3`。

```sh
python3 studio/build.py _build/moondng.html
```

直接打开 `_build/moondng.html`，试用内置的适马样片。可以裁剪、局部调整，再批量导出 JPEG、PNG 或 PPM。导出 RAW 时保存的是未经裁剪的传感器原值。[快捷键、导出与部署](docs/guide.zh-CN.md#在浏览器里使用暗房) · [暗房原理](docs/studio.md)

## 支持边界

库、命令行和暗房共用一套解码器，无需安装外部编解码库。尚未覆盖 DNG 1.7.1.0 的全部组合。请查[标准覆盖表](docs/dng-coverage.md)和[实测相机](docs/cameras.md)。

[112 款手机的 167 份 DNG](docs/cameras.md#phones-tested-with-052) 都能打开并显影，其中 165 份的原始数据和 Adobe DNG SDK 逐值相同。实测机型包括 iPhone 15 Pro 和 17 Pro Max、三星 Galaxy S24 Ultra 和 S25 Ultra、Pixel 9 Pro XL 和 10 Pro、小米 14 Ultra、POCO X8 Pro、OPPO Find X8 Pro、vivo X200 Pro、荣耀 Magic7 Pro、华为 Pura 70 Pro 和一加 10 Pro 5G。

| 项目 | 支持 | 限制 |
| --- | --- | --- |
| 输入 | Bayer、X-Trans、单色、LinearRaw DNG | 不直接读 CR3、NEF 或 ARW。多帧只选一帧 |
| 压缩 | 未压缩、无损 JPEG、部分有损 JPEG、Deflate 和 JPEG XL | [JPEG XL 限制](docs/jpeg-xl-limits.md)随位深和编码方式而异 |
| 显影 | 黑白电平、白平衡、相机配置、镜头校正、裁剪和旋转 | 无法执行必选校正时会报错 |
| 输出 | 命令行可写 PNG、PPM、浮点 PFM 和 RAW 原值 | 浮点 RGB 图像和单个场景输出块各不超过 178,956,967 像素 |

**尺寸上限。** 输入图像、含填充的单块和 PNG、PPM 输出分别受限，每边最多 10 万像素，总计最多 2.56 亿像素。RAW 整图和单块各有 5.12 亿个采样的上限，三通道最多 170,666,666 像素。JPEG XL 每块另有 1 GiB 的网格缓冲区限制。浏览器单文件最多 256 MiB，命令行累计最多读取 512 MiB。内存不足时，尺寸在上限以内也可能中止。[富士 GFX 100 一亿像素实测](docs/verification.md#富士-gfx-100)

[详细范围](docs/guide.zh-CN.md#支持边界) · [元数据与原件](docs/metadata.md) · [预览、深度图与蒙版](docs/auxiliary-images.md) · [实现原理](docs/implementation.md)

## 如何验证

[![CI](https://github.com/molang163/moondng/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molang163/moondng/actions/workflows/ci.yml)

- [持续集成](.github/workflows/ci.yml)在 Linux、macOS 和 Windows 上运行上面的显影示例，逐字节比对 Wasm 和原生命令行输出的 PNG。
- 2026 年 12 月 27 日实测的 [257 份 CC0 文件](docs/verification.md#全量回归)中，252 份的 RAW 和默认 RGB8 成片与 0.4.0 逐字节一致。0.5.0 还解出了[三份 Blackmagic 原片](docs/verification.md#blackmagic-12-位有损-jpeg)，按预期拒绝了两份格式错误的文件。
- [传感器原值](docs/verification.md#传感器原值)与 LibRaw 等工具逐个核对，[成片颜色](docs/verification.md#显影白点与基准曝光)与 Adobe DNG SDK 分块比较。[复现命令](tools/README.md) · [详细结果](docs/guide.zh-CN.md#如何验证) · [变更记录](CHANGELOG.md)

## 许可

[Apache-2.0](LICENSE) · [NOTICE](NOTICE) · [技术资料与样片许可](docs/sources.md)

[内置 JPEG XL 解码器](internal/jxl/README.md)采用 [suica/jxl 0.1.1](docs/sources.md#jpeg-xl) 的 [MIT 许可](internal/jxl/LICENSE-MIT)。suica 和 jxl.mbt 贡献者将 Wonwoo Choi 等人的 jxl-oxide 0.12.6 移植到 MoonBit。moondng 增加了 [DNG 分块和样本处理](jpeg_xl.mbt)，修复了码流截断、单行滤波、浮点和颜色解码问题，并优化了熵解码和逆变换。

**This product includes DNG technology under license by Adobe.**
