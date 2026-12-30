# moondng

**用纯 MoonBit 写的 RAW 照片显影工具。** 手机和相机拍下的 DNG 原片，它能读、能显影成照片，也能写回 DNG。浏览器里打开就能用，也有命令行和 MoonBit 库。

[**打开在线暗房**](https://molang163.github.io/moondng/) · [离线版](https://github.com/molang163/moondng/releases/latest/download/moondng-example.html) · [使用指南](docs/guide.zh-CN.md) · [Mooncakes](https://mooncakes.io/docs/molang163/moondng) · [English](README.md)

![暗房。电脑上调照片，手机上看感光点的读数](docs/darkroom.jpg)

- **不用安装。** 手机、电脑的浏览器打开就能用，开过一次以后断网也行。照片只在自己的设备上处理，不上传。
- **像修图软件一样调。** 曝光、白平衡、曲线、裁剪、降噪、局部画笔，边调边看。能导出 JPEG、HDR 照片、PNG 和 DNG。
- **和 Adobe 对过答案。** [112 款手机拍的 167 张原片](docs/cameras.md#phones-tested-with-052)全部能打开、能显影，其中 165 张的每个传感器数值都和 Adobe DNG SDK 读到的一样。
- **从头到尾都是 MoonBit。** TIFF、JPEG、JPEG XL、Deflate、去马赛克、色彩，连修图界面也是。没有借用 C 图像库，也没用 JavaScript 框架。

## 上手

### 在浏览器里

[打开暗房](https://molang163.github.io/moondng/)，点一张样片，拖拖滑杆。想调自己的照片，把 DNG 拖进去，手机上直接选就行。页面里写了常见手机怎么拍 RAW。

[离线版](https://github.com/molang163/moondng/releases/latest/download/moondng-example.html)是一个网页文件，自带一张样片。[操作与快捷键](docs/guide.zh-CN.md#在浏览器里使用暗房) · [暗房原理](docs/studio.md)

<a id="先显影一张真实照片"></a>

### 从源码运行

需要 Git 和 [MoonBit](https://www.moonbitlang.com/download/)，`moonc` **不低于 1.0.0-rc3**。用 `moon version --all` 查看版本，用 `moon upgrade` 升级。下面走 Wasm，不需要 C 编译器。

```sh
git clone https://github.com/molang163/moondng.git
cd moondng
moon update
moon run examples/develop --target wasm --release -- examples/7280.dng _build/fp.png
```

打开 `_build/fp.png`，是红光下的自行车和色卡，由仓库自带的[适马 fp 原片（CC0）](docs/sources.md)显影而来。这个示例不会覆盖已有文件，再跑一次请换个文件名。

想自己构建暗房，运行 `python3 studio/build.py _build/moondng.html`，再打开生成的文件。

<a id="库调用示例"></a>

### 在 MoonBit 工程里

在源码目录旁边新建一个工程，借用仓库里的样片。

```sh
cd ..
moon new rawdemo
cd rawdemo
moon add molang163/moondng
cp ../moondng/examples/7280.dng photo.dng
```

把 `cmd/main/moon.pkg` 换成

```moonbit
import {
  "molang163/moondng" @dng,
  "moonbitlang/core/async/fs",
}

supported_targets = "native+wasm"

pkgtype(kind: "executable")
```

把 `cmd/main/main.mbt` 换成

```moonbit
async fn main {
  let raw = @dng.decode(@fs.read_binary("photo.dng"))
  let image = raw.develop(exposure=-0.5, bits=16)
  @fs.write_binary("photo.png", image.png(), create_mode=CreateNew)
}
```

```sh
moon run cmd/main --target wasm --release
```

得到的 `photo.png` 是 16 位 PNG，比默认暗半档。[库的用法](docs/guide.zh-CN.md#库调用示例) · [更多示例](examples/README.md)

## 命令行

留在 `rawdemo` 目录里。有 C 编译器时，先安装原生命令行工具，再显影样片。

```sh
moon install molang163/moondng/cmd/moondng
moondng develop photo.dng photo.jpg --algorithm ahd
```

这张样片来自拜耳传感器。选用 AHD 可以保留更多细线，减少彩边。

没有 C 编译器时，跳过 `moon install`。把上面第二行和下表各条命令开头的 `moondng` 换成 `moon run ../moondng/cmd/moondng --target wasm --release --`。

用 `cp ../moondng/examples/*.json .` 拷来两份配方。`camera.dng`、`camera.dcp` 和三张连拍请换成自己的文件。

| 想要什么 | 命令 | 在暗房里 |
| --- | --- | --- |
| [相机直出那样的颜色](docs/camera-look.md) | `moondng camera-look camera.dng > look.json` | 预设里的**相机** |
| [带上自己的调整导出](docs/batch.md) | `moondng develop photo.dng adjusted.jpg --recipe edits.json` | **导出** |
| [整个文件夹套用同一套调整](docs/batch.md) | `moondng batch ../moondng/examples out --recipe light.moondng.json` | 导出，**存配方** |
| [HDR 照片](docs/ultra-hdr.md) | `moondng develop photo.dng hdr.jpg --ultra-hdr` | 导出，高光选 **HDR** |
| [几张连拍合成一张，噪点更少](docs/burst.md) | `moondng burst a.dng b.dng c.dng night.dng` | **合成连拍** |
| [把调整存进 DNG](docs/writing.md) | `moondng convert photo.dng edited.dng --recipe edits.json` | 导出，**DNG** |
| [更小的 DNG](docs/writing-phones.md) | `moondng convert photo.dng small.dng --lossy` | 导出，DNG，**瘦身** |
| [用相机配置文件的颜色](docs/camera-profiles.md#standalone-dcp--外部相机配置) | `moondng develop camera.dng profile.png --camera-profile camera.dcp` | |
| [传感器原值](docs/guide.zh-CN.md#原值格式) | `moondng raw photo.dng photo.raw` | 导出，**原值** |
| [检查原片好不好](docs/metadata.md) | `moondng check photo.dng` | **信息** |

[全部选项](docs/guide.zh-CN.md#显影选项) · [原生编译与 PowerShell](docs/guide.zh-CN.md#用原生命令行查看压缩原片)

## 有哪些包

| 导入 | 能做什么 |
| --- | --- |
| `molang163/moondng` | 解码和显影 DNG，读元数据、预览、深度图和传感器原值 |
| `molang163/moondng/edit` | 不改原片的调整，可以逐条渲染 |
| `molang163/moondng/write` | 写 DNG，压缩可选无损 JPEG、JPEG XL 或 Deflate |
| `molang163/moondng/burst` | 对齐并合成多张拜耳 RAW |
| `molang163/moondng/hdr` | 写带增益图的 Ultra HDR JPEG |
| `molang163/moondng/ljpeg` | 单独读写无损 JPEG 码流 |

只想读 TIFF 目录、解无损 JPEG 或者算颜色矩阵，看[这几个小例子](docs/components/README.md)。

## 怎么验证的

[![CI](https://github.com/molang163/moondng/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molang163/moondng/actions/workflows/ci.yml)

- **传感器原值。** 255 份 DNG，共约 49 亿个采样，按编码分别和 LibRaw、libjpeg、libjxl 逐个对照。[结果](docs/verification.md#全量回归)
- **颜色。** 成片和 Adobe DNG SDK 按 16 × 16 像素分块比较，差多少都公开。[结果](docs/verification.md#显影白点与基准曝光)
- **坏文件。** 200 份损坏的 DNG 各跑七条命令，核对输入文件的哈希和 1,400 个退出码，检查成功时有输出、失败时不留残片。[脚本](tools/README.md#quick-and-full-regression)
- **推送到 main 或提交拉取请求。** [CI](https://github.com/molang163/moondng/blob/main/.github/workflows/ci.yml) 在 Linux、macOS 和 Windows 上测试原生、Wasm、Wasm-GC 和 JavaScript 四种产物，另在 Linux 上用 Chromium 实际操作暗房。

[重跑这些检查](tools/README.md) · [实现原理](docs/implementation.md) · [变更记录](CHANGELOG.md)

<a id="支持边界"></a>

## 做不到的

只读 DNG。CR3、NEF、ARW 要先转换，比如用 Adobe 免费的 DNG Converter。拜耳、X-Trans、单色和 LinearRaw 都支持。DNG 1.7.1.0 里还有少数组合不支持，列在[标准覆盖表](docs/dng-coverage.md)和 [JPEG XL 限制](docs/jpeg-xl-limits.md)里。另见[实测机型](docs/cameras.md)。

一张图最多 2.56 亿像素、5.12 亿个采样。浏览器单个文件上限 256 MiB。命令行读取单张原片最多 512 MiB，能按需读取更大的 BigTIFF。设备内存不够时，更小的文件也可能打不开。[详细说明](docs/guide.zh-CN.md#支持边界)

## 许可

[Apache-2.0](LICENSE) · [NOTICE](NOTICE) · [技术资料与样片许可](docs/sources.md)

moondng 优先用自己写的 [Modular](internal/jxl_modular/README.md) 和 [VarDCT](internal/jxl_modular/VARDCT.md) 解码器读取 JPEG XL。[备用解码器](internal/jxl/README.md)基于 [suica/jxl 0.1.1](docs/sources.md#jpeg-xl)（[MIT](internal/jxl/LICENSE-MIT)）。编码器用了 libjxl-tiny 的部分代码（BSD-3-Clause）。

**This product includes DNG technology under license by Adobe.**

**This product includes Gain Map technology under license by Adobe.**
