# moondng

[English](README.md) · [公开接口](pkg.generated.mbti) · [DNG 标准覆盖表](docs/dng-coverage.md) · [实拍验收记录](docs/verification.md) · [性能测量](docs/benchmarks.md) · [复现实验](tools/README.md) · [变更记录](CHANGELOG.md)

[![CI](https://github.com/molang163/moondng/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molang163/moondng/actions/workflows/ci.yml)

**用纯 MoonBit 读取和显影 DNG，支持 Bayer、X-Trans、单色和多通道 LinearRaw。** 库、命令行和离线暗房共用同一套解码和双精度显影算法。可以查看相机标定、导出未裁剪的原始采样，或生成 8/16 位 PNG、PPM。运行时无需外部解码器。

**`main` 已支持，尚未发布** · 从源码构建可使用[新增传感器支持](docs/verification.md#单色与非拜耳阵列)、[高位深整数、浮点、Deflate 和 BigTIFF](docs/verification.md#浮点与分块存储)、[JPEG XL 主图](docs/verification.md#jpeg-xl-主图)、[8 位有损 JPEG 的 LinearRaw 原片](docs/verification.md#有损-jpeg-主图)、[内嵌相机配置](docs/camera-profiles.md)、[附加图像](docs/auxiliary-images.md)和[元数据、原件恢复与兼容性检查](docs/metadata.md)。Mooncakes 上的 0.3.0 仍对应前三阶段。

![离线暗房里，雪山原片的两种显影设置在同一位置对比](docs/darkroom.jpg)

LG H815 拍摄的[第 1043 号原片](tools/samples.tsv)，CC0。左侧固定第一次显影，右侧改用 Malvar 并降低 0.65 EV。另有[相同参数下三种去马赛克的局部对照](docs/verification.md#去马赛克)。

## 安装库

在自己的 MoonBit 项目根目录运行以下命令，从 Mooncakes 安装 [moondng 0.3.0](https://mooncakes.io/docs/molang163/moondng@0.3.0)。

```sh
moon add molang163/moondng@0.3.0
```

接着看[如何导入并显影出 PNG](#库调用示例)。要调试本地源码，也可以按示例配置 MoonBit 工作区。下文的 CLI、暗房和测试命令在[源码仓库](https://github.com/molang163/moondng)里运行。

## 先显影一张真实照片

安装 [MoonBit](https://www.moonbitlang.com/download/)，在仓库根目录运行下面两条命令。[Wasm 示例](examples/develop/main.mbt)直接读取仓库里的 [Sigma fp 原片](docs/sources.md)（CC0），无需安装 C 编译器或 Python。首次运行需要联网更新 Mooncakes 索引和下载依赖。

```sh
moon update
moon run examples/develop --target wasm --release -- examples/7280.dng _build/fp.png
```

打开 `_build/fp.png`，能看到红光下的自行车和色卡。示例读取 1936 × 1090 的 Bayer 主图，显影后按相机建议裁成 1920 × 1080 的 PNG。再次运行请换个输出文件名。

### 用原生命令行查看压缩原片

编译原生版本需要 C 编译器。下面用 Python 3.9+ 下载一张佳能原片并校验文件。

```sh
MOON_WORK=off moon build --release --target native
python3 tools/verify_raw.py --fetch-only --sample 2649 --cache ~/.cache/moondng
cli=_build/native/release/build/cmd/moondng/moondng.exe
photo=~/.cache/moondng/2649.dng
"$cli" info "$photo"
"$cli" check "$photo"
"$cli" extract "$photo" preview _build/preview.png
"$cli" raw "$photo" _build/sensor.raw
"$cli" develop "$photo" _build/photo.png --algorithm malvar
"$cli" develop "$photo" _build/linear.ppm --algorithm ahd --bits 16 --tone linear
MOON_WORK=off moon run examples/probe --target native --release -- "$photo"
```

这张 Canon EOS 5D Mark III 原片里有 256 × 143 的未压缩缩略图、1904 × 1064 的 JPEG 预览，以及分成 32 个无损 JPEG 块的 1920 × 1080 主图。`extract … preview` 会选较大的预览。可以直接核对输出大小。原始采样文件应为 4,147,200 字节，按相机建议裁剪的成片为 1904 × 1064。命令行会拒绝覆盖已有文件，重复运行请改输出路径。

### 同一张照片，TIFF 库读到了什么

实测上面这张[佳能原片](tools/samples.tsv#L11)，[t-ujiie-g/tiff 0.1.1](https://mooncakes.io/docs/t-ujiie-g/tiff@0.1.1) 提供 TIFF/BigTIFF 目录和栅格分块读取功能，它的 `read_tiff` 列出一张 256 × 143 的图。[moonimage 0.3.2](https://mooncakes.io/docs/moonbitstack/moonimage@0.3.2) 支持通用 TIFF 图像解码，它的 `tiff.decode` 解出了这张预览图。moondng 继续从 SubIFD 找到 1920 × 1080 的 Bayer 主图，解开无损 JPEG 分块，再按相机的黑电平、白平衡和色彩标定参数显影。

## 在浏览器里使用暗房

```sh
python3 tools/build_demo.py
```

用支持 Wasm-GC 的浏览器直接打开 `_build/moondng.html`，拖入一张 DNG 或点“选择本地文件”。解码在本地 Worker 里完成，页面可以断网使用，无需服务器，也不会上传照片。

想在电脑上离线演示，可以把四张完整的公开原片嵌入 HTML。

```sh
python3 tools/verify_raw.py --fetch-only --cache ~/.cache/moondng \
  --sample 1043 --sample 5098 --sample 2671 --sample 5961
python3 tools/build_demo.py --sample-cache ~/.cache/moondng --gallery
```

打开 `_build/moondng-gallery.html`，任选雪山、湖畔、云层或山谷。省略 `--gallery` 会生成只带湖畔原片的 `_build/moondng-example.html`。首页小图用于导航，选中后会重新解码内嵌 DNG。

- 用 **1–4** 切换 Bayer 灰度、去马赛克、白平衡和 sRGB 成片。按 **Z** 看原大，用滚轮或双指缩放，单指拖动画面平移。指向照片可查看校正前的采样值。
- 按 **C** 固定左侧 A，在右侧 B 更换去马赛克算法，拖动分界线看树枝、头发等细节。旁边可以看直方图和显影时间。按 **W** 或点“取灰”，在中灰位置取样来校正白平衡。
- 按 **J** 用蓝色和红色标出预览中的纯黑和纯白，或在直方图下分开切换。分屏时直方图统计 B。标记不会写进导出文件，也不能据此判断传感器是否饱和。
- 单色原片按 **1** 看传感器灰度，按 **4** 看成片。富士 X-Trans 以绿色通道引导色差插值。每个感光点有多路读数时可以切换、对比。相机提供额外缩放系数时，可选择最佳质量尺寸。
- 打开 iPhone 等设备的三通道 LinearRaw 时，按 **1** 或 **2** 直接查看未做白平衡的相机 RGB，探针显示三个读数。有损 JPEG 显示解码后的 RGB。带局部亮度表的照片可以在成片阶段开关亮度补偿。
- 拖动滑条时，用最长边不超过 900 像素的线性小图快速估算。松手重新计算全图，导出始终使用全尺寸结果。双击滑条复位。支持单张照片 64 步撤销和重做，快捷键为 Ctrl/Cmd+Z 和 Shift+Ctrl/Cmd+Z，换图清空历史。
- 可以保存 8/16 位 PNG，在原片信息页导出 RAW。线性 PNG 写入 `gAMA = 1`，预览加 sRGB 显示曲线。部分查看器打开线性 16 位 PNG 时会损失暗部精度。
- 在成片页切换相机配置，开关相机风格、色调曲线和局部颜色表。含风格表或曲线的 SDR 配置默认开启风格。原片带可用 ICC 时，可以单独选拍摄时或当前 ICC。配置切换支持撤销、对比和全尺寸 PNG 导出。

## 命令行和库

`check` 输出[读取兼容性报告](docs/metadata.md#compatibility--读取兼容性)，有问题时返回 1。暗房里可展开**原片信息 → 读取兼容性**，MoonBit 中可读 `@dng.inspect_dng(data).compatibility`。例如相机标识缺失时会给出提示，仍可导出原始采样。核对内嵌摘要请用 `verify`。

`info` 输出 JSON，包括选中的主图目录、分块、黑白电平、裁剪、校正指令、相机配置、标定矩阵和适用时的首块 SOF3 扫描参数。`raw` 把含遮光边缘的整幅数据逐行写出，小端，无文件头。每个位置交错写出 `samples_per_pixel` 个数，即使原文件按平面存储。常见 Bayer、X-Trans、单色原片每处一个数，三通道 LinearRaw 依次写出 R、G、B。部分设备在写入 LinearRaw 之前已经完成插值或多帧处理。

| 主分支 `info` 字段 | `raw` 和网页原值导出类型 | 每个采样占用字节数 |
| --- | --- | --- |
| `sample_format=1`，`bits=8…16` | `uint16`，与 0.3.0 相同 | 2 |
| `sample_format=1`，`bits=17…32` | `uint32` | 4 |
| `sample_format=3`，`bits=16、24、32` | IEEE `float32` | 4 |

`raw … --linearized` 只多做一次线性化查表。表非空时输出 `uint16`，没表时与 `raw` 相同。两种导出都保留黑电平，不执行校正指令。

遇到有损 JPEG（`Compression=34892`）时，`raw` 导出 JPEG 解码后各通道的码值（0–255），尚未应用相机曲线。压缩时丢掉的信息无法找回。`develop` 在归一化之后、白平衡之前执行 `OpcodeList2` 的必选曲线，即使指定 `--lens off` 也会执行。

| `develop` 选项 | 作用 |
| --- | --- |
| `--image N` | 按 [`info` 的编号](docs/auxiliary-images.md)选择增强图或缩小 RAW，省略时显影主图 |
| `--mask N`、`--background` | 选匹配的透明度图或语义蒙版。默认输出透明 PNG，选 `black` 或 `white` 可输出黑底或白底的 PNG、PPM |
| `--stage` | `sensor`、`demosaic`、`balanced`、`srgb`，默认成片 |
| `--algorithm` | `bilinear` 双线性，默认值。`malvar` 采用 5 × 5 滤波。`ahd` 按局部纹理选方向 |
| `--temperature`、`--tint` | 1667–15000 K、−150 到 +150。省略时用拍摄白平衡 |
| `--camera-profile` | 输入 `info` 列出的完整配置名或从 0 开始的序号。默认匹配拍摄时的名称，未匹配时用第 0 套 |
| `--profile` | `auto` 在当前配置的最多三套光源标定间插值。`single` 优先选择日光标定 |
| `--look` | 所选 SDR 配置有风格表或曲线时，默认在显示输出中应用[相机风格](docs/camera-profiles.md)。用 `off` 关闭。线性输出、HDR 配置或只有局部颜色表时，用 `on` 开启 |
| `--icc` | 选 `as-shot`（拍摄时）或 `current`（当前）的内嵌 ICC。默认 `off` 使用 DNG 标定 |
| `--lens`、`--hue-sat` | 两项默认都是 `on`。`--lens off` 只跳过可选校正指令。`sensor` 沿用第三表裁边结果，跳过该表的通道校正。`--hue-sat off` 关闭相机色相饱和度表 |
| `--profile-gain` | 成片应用 ProfileGainTableMap 局部亮度补偿，默认 `on`。用 `off` 比较效果 |
| `--highlights` | 默认 `off`。设 `on` 尝试估算近中性亮部中已饱和的绿色，只影响成片 |
| `--exposure`、`--brightness`、`--saturation` | 曝光 −16 到 +16 EV，中间调 −1 到 +1，饱和度 0 到 2。默认分别为 0、0、1 |
| `--tone`、`--bits` | `natural`（默认）、`clip`、`linear`。每通道 8 位（默认）或 16 位 |
| `--sample N` | 选择 CFA 每个感光点的第几路读数，从 0 开始，默认 0。导出 RAW 保留全部读数 |
| `--best-quality` | 两个方向的默认缩放系数再乘 BestQualityScale，然后旋转 |
| `--orientation` | 用 TIFF 方向 1–8 覆盖文件标记。未知方向 9 和 1 一样按存储顺序显示。例如 Nexus 5X 样本 #1110 的倒置画面，可用 3 旋转 180° |

扩展名可选 PNG、二进制 PPM 或浮点 PFM。观察线性整数值用 `--tone linear --bits 16`。要保留变换后的负值和超白值，直接输出 `.pfm`，它使用线性 float32，不能加 `--bits`。三通道 LinearRaw 在 `sensor` 和 `demosaic` 阶段都输出校正电平后的相机 RGB，不能选 Malvar、AHD 或绿色高光修复。四个阶段都应用裁剪和方向。

### 库调用示例

使用本地源码时，把本仓库与自己的项目放在同一父目录。新建[工作区](https://docs.moonbitlang.com/en/latest/toolchain/moon/workspace.html)可在父目录执行 `moon work init moondng myproject`。在自己项目的 `moon.mod` 的 `import` 里加入 `"molang163/moondng@0.3.0"`。这里用本地检出的源码，版本号对应当前模块。

```moonbit
// moon.pkg
import {
  "molang163/moondng" @dng,
}
```

```moonbit
// 放到同一个库包下的 .mbt 文件中
pub fn to_png(data : Bytes) -> Bytes raise @dng.DngError {
  let raw = @dng.decode(data)
  raw.develop(bits=16, exposure=-0.5).png()
}
```

`inspect_dng` 校验布局和首个扫描头，无需分配整幅采样数组。`decode` 解码完整主图。主分支用 `raw.value_at(x, y, plane=0)` 按未裁剪坐标读取，越界返回 `None`。`raw.data[i]` 返回 `Double`，底层 `SampleData` 有 `U16`、`U32`、`F32` 三种存法。0.3.0 的 `raw.samples` 和 `raw.sample_at` 仍可读取 `U16`。对于更宽的整数和浮点，旧接口分别返回空数组和 `None`，避免截断。`linearize` 只用于 Bayer 有效区马赛克。任意 CFA 均可用 `raw.sensor_plane(sample=0)`。`meta.black_at(x, y, sample=0)` 以有效区左上角为原点查询黑电平。查询滤色片前，先用 `raw.mosaic_site(x, y)` 把存储坐标换成去马赛克前裁边后的坐标，再传给 `meta.color_at`。点已被裁掉或早期畸变校正使位置无法一一对应时，前者返回 `None`。用 `meta.display_size(best_quality=true)` 获取 `raw.develop(best_quality=true)` 的成片尺寸。`color_transform` 返回白平衡增益、颜色矩阵和插值权重。`develop(preview_edge=900)` 还可保留交互预览。另见[坐标回查示例](examples/probe/main.mbt)和 [JS/Wasm 适配层](web/engine.mjs)。

## 支持边界

**最终目标是完整兼容 [Adobe DNG 1.7.1.0](https://helpx.adobe.com/camera-raw/desktop/dng-and-file-formats/digital-negative.html)。** 已发布的 0.3.0 包含第一至第三阶段的能力，尚不能解码有损 JPEG 或 JPEG XL 主图。[标准覆盖表](docs/dng-coverage.md)逐项说明源码如何处理标签、校正指令和兼容性规则。部分组合只有合成测试。[JPEG XL 限制](docs/jpeg-xl-limits.md)中列出了一种可能漏报的截断码流。

| 阶段 | 状态 | 范围 |
| --- | --- | --- |
| 第一阶段 | 已完成 · [0.1.0](https://mooncakes.io/docs/molang163/moondng@0.1.0) | 未压缩的 16 位容器 Bayer 原片 |
| 第二阶段 | 已完成 · [0.2.0](https://github.com/molang163/moondng/pull/12)（未单独发布到 Mooncakes） | 8–16 位未压缩和无损 JPEG 压缩的 Bayer 原片，支持分块存储 |
| 第三阶段 | 已完成 · [0.3.0](https://mooncakes.io/docs/molang163/moondng@0.3.0) | 三通道交错的整数 LinearRaw，每个像素都存有红、绿、蓝三个采样值 |
| 第四阶段 | `main` 已支持，尚未发布 | 有损 JPEG（`34892`）、无损和有损 JPEG XL（`52546`）、行列交错存储 |
| 第五阶段 | `main` 已支持，尚未发布 | [数据类型与存储](https://github.com/molang163/moondng/issues/31)、[传感器类型](https://github.com/molang163/moondng/issues/33)、[校正指令](https://github.com/molang163/moondng/issues/35)、[相机配置](https://github.com/molang163/moondng/issues/37)、[附加图像](https://github.com/molang163/moondng/issues/39)、[元数据](https://github.com/molang163/moondng/issues/41)、[版本与必填标签检查](https://github.com/molang163/moondng/issues/43)。 |

CR3、NEF、ARW 等原生文件属于其他格式，不在 DNG 项目范围内。

### 主分支新增能力

- [查看元数据、提取内嵌原件和核对摘要](docs/metadata.md)。命令行可用 `tags`、`tag`、`original` 和 `verify`，离线暗房也能在本机提取附件、校验原片。分享 JSON 和附件前请留意地理位置和设备标识。
- 显影时先按 `DefaultUserCrop` 裁剪，再按方向旋转。原值导出保留全幅。`info` 可查看曝光、镜头、噪声模型、遮光区、图像统计和序列帧号。

- 解码一次就能切换[内嵌相机配置](docs/camera-profiles.md)。Pixel 8 Pro #7751 的一套配置有三种标定光源，Lumia 930 #2916 则有三套不同配置。支持自定光源、第二版局部增益表、HDR 配置、带蒙版的颜色表和部分 ICC v2/v4 变换。[实拍和合成验证范围](docs/verification.md#相机配置与颜色)
- 按文件顺序处理[第 7 章的 14 种指令](docs/dng-coverage.md#7--opcode-processing--校正指令)，包括切向和鱼眼畸变、多次拜耳坏点修复、裁边、曲线和逐行逐列校正。`info` 和 `Metadata.opcode_lists` 列出默认及只执行必选指令时的选择。`RawImage::sensor_bounds` 返回裁边后保留的传感器区域。原始采样导出仍保留完整尺寸。
- 富士 X100S #2644 默认启用第二表的可选暗角补偿，`--lens off` 与旧版关闭校正时一致。理光 GR II #1955 在第一表要求执行暗角补偿，关闭可选校正也会执行。
- 单色 LinearRaw 直接保留亮度，成片三个通道相等。CFA 按文件里的滤色片排列还原，包括 X-Trans、布局 1–9 和 2–7 种不同滤色片。排列周期最大 64 × 64，每个感光点最多 16 路读数。LinearRaw 支持 1–16 个通道，具体还受压缩格式限制。中间图显示最多三个相机通道，成片用前向矩阵、降维矩阵或最小二乘法处理全部通道。
- 黑电平周期表包含各路读数，最多 100 万项。行列差量参与扣黑和各通道可用范围计算。支持小数裁剪、非方形像素和最佳质量缩放，最后修正方向。[哪些用实拍验证，哪些用合成图验证](docs/verification.md#单色与非拜耳阵列)。

- Classic TIFF 和 BigTIFF 都支持大小端。超过 512 MiB 的 BigTIFF 由命令行按需读取。库的 `inspect_dng_at`、`decode_at` 接受 `Int64` 文件大小和异步读取函数，按偏移和长度取数据，累计读取上限 512 MiB。网页单文件上限 256 MiB。目录地址超出有符号 32 位时，`meta.ifd_offset` 为 −1，原始地址保存在 `meta.ifd_offset64`。
- 未压缩支持 8–32 位无符号整数和 16、24、32 位浮点。Deflate 适用于 32 位无符号整数和浮点，按类型支持预测器 1、2、3、34892–34895。支持交错和分平面存储、条带、分块与 `SubTileBlockSize`。先还原每块内部的子块顺序，再按整图还原交错行列。
- `@dng.decode`、CLI 和离线暗房都能打开 [JPEG XL](jpeg_xl.mbt) 压缩的 8–16 位整数及部分 16 位浮点 Bayer 和三通道 LinearRaw 主图，支持条带与分块。解码使用纯 MoonBit 库 [suica/jxl 0.1.1](https://mooncakes.io/docs/suica/jxl@0.1.1)，采用 MIT 许可。[来源和声明](docs/sources.md#jpeg-xl)。首次从源码构建需要连接 Mooncakes 或已有本地缓存。
- `raw` 导出查表前的解码值。`info` 同时显示 TIFF 位深 `bits` 和码流位深 `jxl_bits`。文件写了距离、编码档位或解码速度才显示对应参数。缺少距离时无法据此判断有损或无损。部分相机把较窄的原码放进 16 位码流，读取时逐值检查范围，不做缩放。有损压缩后高光超出声明范围也会报错。
- 整数 JPEG XL 支持裸码流和容器，可包括低频辅助帧和补丁参考帧。非 XYB 的 ICC 码流保留原码。动画、附加通道、流内预览、流内旋转、依赖 ICC 的 XYB，以及多列单行上的 Gabor 滤镜都会报错。半精度还受[其他限制](docs/jpeg-xl-limits.md)约束。
- `info` 提供 `predictor`、`planar_configuration`、子块尺寸、交错系数及 `big_tiff`。未压缩与预测器 1 的 Deflate 在读取 FP24 时遵循 TIFF 字节序，与 HDRMerge 和 Adobe 读取器一致。24 位无符号整数按高位在前解包。
- 用 [`extract`](docs/auxiliary-images.md) 单独读取普通和备选预览、缩小 RAW、增强图、深度图、透明度和语义蒙版。用 `develop --image` 调整另一张 RAW，用 `--mask` 输出透明 PNG 或合成黑白背景。离线暗房里的「图像」和「蒙版」也能切换这些图层。
- [JPEG 解码器](jpeg_dct.mbt)读取 TIFF 共享表及独立表。压缩值 34892 的 8 位 LinearRaw 支持顺序、渐进、算术和分层编码。压缩值 7 的 8 位灰度和 YCbCr 预览使用基线 JPEG，高位深 YCbCr 使用无损 SOF3。[实拍范围与合成测试](docs/verification.md#附加图像)

### 0.3.0 当前能读什么

- Classic TIFF 大小端、IFD 链和 SubIFD、条带和分块。支持矩形 RGGB、GRBG、GBRG、BGGR 单通道马赛克和三通道交错 LinearRaw。未压缩支持 8–16 位。无损 JPEG 限 Huffman SOF3、1–4 个无子采样分量、预测器 1–7、整行重启。[实拍与合成覆盖分开列出](docs/verification.md)。
- 线性化表、最大 2 × 2 黑电平、各通道白电平、有效区、默认裁剪、八种方向。支持部分坏点、增益图、暗角和径向畸变指令。支持拍摄中性值或 xy 白点、双光源插值、标定签名、前向矩阵、Bradford 色适应和 SDR 色相饱和度表。
- 尚不支持分平面或浮点 LinearRaw、非单位缩放和交错、行列黑电平差量、切向畸变。遇到不支持的必选操作会报错，未知可选指令可能跳过。没有完整复刻相机厂商的颜色风格。
- 最多 1 亿个感光点，单边不超过 10 万，最多 64 个图像目录，每目录 4096 个标签。CLI 输入上限 512 MiB，浏览器 256 MiB。全尺寸显影还要保留马赛克和输出缓冲，小内存设备可能更早受限。

## 如何验证

[实测清单](docs/cameras.md)列出了 25 个品牌、69 个机型名称，包含第三方软件生成的 DNG。91 份不同的 CC0 原片中，90 份能读取信息并显影出全尺寸成片，Blackmagic #7317 按预期拒绝。

见[完整复现命令](tools/README.md)和[实拍验证记录](docs/verification.md)。0.3.0 的 53 份 Bayer 和 7 份三通道 LinearRaw 公开原片共 **1,088,138,822 个原始采样，与 LibRaw 逐值比对零差异**。其中 10 张额外验证了查表结果。显影各阶段使用独立的 NumPy 实现对照。[第一阶段基线](https://github.com/molang163/moondng/tree/e8938f9d4c47e62015af42ca24648100437f16e6)保留可查。

三份单色原片和一份富士 X100S 的 X-Trans 原片新增 **84,943,104 个采样值**，与 LibRaw 逐值一致。错位排列和四色转换使用合成文件验证。理光 GR II 新增 **16,268,800 个采样值**，与 LibRaw 逐值一致。[校正指令对照](docs/verification.md#校正指令与坐标)分别说明了实拍和合成覆盖。

`main` 新增 #1033 和 #1023 两份有损主图，合计 **97,718,400 个解码后的 RGB 值**。与 libjpeg-turbo 的 8 位结果相比，最大绝对差为 0。按文件里的曲线换算到 LibRaw 0.22.3 解包时使用的 16 位数值后，最大绝对差也为 0。#7317 在压缩值 7 下使用 12 位 CFA 的有损 DCT，仍明确拒绝。

另用 `djxl` 核对了四份 CC0 原片的 JPEG XL 主图和 #7023 的增强图。三星三份共 **221,817,600** 个值全部相同，iPhone 与 Canon 各自最大差 1 个 16 位码值。[实拍与合成验证](docs/verification.md#jpeg-xl-主图) · [耗时与内存](docs/benchmarks.md#jpeg-xl-on-main-unreleased)。

6 份 CC0 [HDRMerge 文件](docs/verification.md#浮点与分块存储)共有 **140,304,000 个浮点采样**，还原成 32 位浮点后与 LibRaw 0.22.3、tifffile/imagecodecs 逐位相同。它们是同一场景的六种存法。8.6 GB 稀疏 BigTIFF、分平面、半精度 JPEG XL 均使用重封装或合成文件验证。

在 91 份公开文件里核对了 [118 张附图](docs/verification.md#附加图像)。114 张的解码值与参考工具逐值相同，4 张 JPEG XL 附图最大差 1 个码值。深度图和透明度的测试用的是合成文件。

[读取兼容性核对](docs/verification.md#读取兼容性)覆盖同一批 91 份文件。90 份可读取主图头，其中 10 份共发现 11 条提示。LG Nexus 5X（#1110）方向值 9 表示未知，保留原始排列并提示，**12,354,240 个采样值**与 LibRaw 完全相同。只有 #7317 按预期报错。

## 许可

[Apache-2.0](LICENSE) · [NOTICE](NOTICE) · [技术资料与样片来源](docs/sources.md)

**This product includes DNG technology under license by Adobe.**
