# moondng

[English](README.md) · [下载离线版 0.4.0](https://github.com/molang163/moondng/releases/download/v0.4.0/moondng-example.html) · [库调用示例](#库调用示例) · [命令行](#命令行和库) · [离线暗房](#在浏览器里使用暗房) · [实测相机](docs/cameras.md) · [实现原理](docs/implementation.md) · [变更记录](CHANGELOG.md)

[![CI](https://github.com/molang163/moondng/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molang163/moondng/actions/workflows/ci.yml)

**用纯 MoonBit 把相机和手机拍的 DNG 原片显影成照片。** 可以查看相机标定，导出未裁剪的传感器原值，或生成 8/16 位 PNG、PPM 和浮点 PFM。库、命令行和浏览器暗房共用一套解码器，支持 Bayer、X-Trans、单色和多通道 LinearRaw，运行时无需外部解码器。

## 先显影一张真实照片

装好 [MoonBit](https://www.moonbitlang.com/download/) 和 Git，直接运行下面的命令。[Wasm 示例](examples/develop/main.mbt)首次运行需要联网，无需 C 编译器和 Python。

```sh
git clone https://github.com/molang163/moondng.git
cd moondng
moon update
moon run examples/develop --target wasm --release -- examples/7280.dng _build/fp.png
```

打开 `_build/fp.png`，能看到红光下的自行车和色卡。仓库自带一张 [CC0 授权的适马 fp 原片](docs/sources.md)。程序读取 1936 × 1090 的 Bayer 主图，按相机建议裁成 1920 × 1080 的 PNG。再次运行请换个输出文件名。

接下来可以[只读拍摄信息、生成缩略图，或自己逐行调色](examples/README.md)。每个示例只需一条命令。

## 安装库

在自己的 MoonBit 项目根目录安装 [moondng 0.4.0](https://mooncakes.io/docs/molang163/moondng@0.4.0)，再按[完整示例](#库调用示例)读写文件。

```sh
moon update
moon add molang163/moondng@0.4.0
```

![离线暗房，电脑上在修图，手机上显示传感器记录的读数](docs/darkroom.jpg)

LG H815 拍摄的[第 1043 号原片](tools/samples.tsv)，CC0，用了「通透」预设。手机上是显影过程的第一步，放大镜里能看到每个感光点前面的滤镜颜色。另有[相同参数下三种去马赛克的局部对照](docs/verification.md#去马赛克)。

## 用原生命令行查看压缩原片

在 moondng 仓库根目录运行。原生版本需要 C 编译器。下面用 Python 3.9+ 下载一张佳能原片并校验文件。

**macOS 和 Linux（zsh 或 Bash）**

```sh
moon build --release --target native
python3 tools/verify_raw.py --fetch-only --sample 2649 --cache ~/.cache/moondng
cli=_build/native/release/build/cmd/moondng/moondng.exe
photo=~/.cache/moondng/2649.dng
"$cli" info "$photo"
"$cli" check "$photo"
"$cli" extract "$photo" preview _build/preview.png
"$cli" raw "$photo" _build/sensor.raw
"$cli" develop "$photo" _build/photo.png --algorithm malvar
"$cli" develop "$photo" _build/linear.ppm --algorithm ahd --bits 16 --tone linear
moon run examples/probe --target native --release -- "$photo"
```

**Windows（PowerShell）**

```powershell
moon build --release --target native
$cache = Join-Path $HOME '.cache/moondng'
python tools/verify_raw.py --fetch-only --sample 2649 --cache $cache
$cli = './_build/native/release/build/cmd/moondng/moondng.exe'
$photo = Join-Path $cache '2649.dng'
& $cli info $photo
& $cli check $photo
& $cli extract $photo preview _build/preview.png
& $cli raw $photo _build/sensor.raw
& $cli develop $photo _build/photo.png --algorithm malvar
& $cli develop $photo _build/linear.ppm --algorithm ahd --bits 16 --tone linear
moon run examples/probe --target native --release -- $photo
```

这张 Canon EOS 5D Mark III 原片里有 256 × 143 的未压缩缩略图、1904 × 1064 的 JPEG 预览，以及分成 32 个无损 JPEG 块的 1920 × 1080 主图。`extract … preview` 会选较大的预览。可以直接核对输出大小。原始采样文件应为 4,147,200 字节，按相机建议裁剪的成片为 1904 × 1064。命令行会拒绝覆盖已有文件，重复运行请改输出路径。

### 同一张照片，TIFF 库读到了什么

在[佳能 #2649](tools/samples.tsv#L11) 上，`t-ujiie-g/tiff`、`moonbitstack/moonimage` 和 `mizchi/image` 都读到了 256 × 143 的缩略图。`riantr/moonbit_image` 遇到不支持的 TIFF 字段类型。moondng 从 SubIFD 找到 1920 × 1080 的 Bayer 主图，显影成 1904 × 1064 的彩色照片。

换成 LG #1043 和适马 #7280，`t-ujiie-g/tiff` 读出的原始采样与 `moondng raw` 逐值相同。详见[四个库的版本、调用入口和复现命令](docs/tiff-readers.md)。

## 在浏览器里使用暗房

[下载 0.4.0 单文件版，内含佳能原片](https://github.com/molang163/moondng/releases/download/v0.4.0/moondng-example.html)。保存后用支持 Wasm-GC 的浏览器打开 `moondng-example.html`，点样片或选择自己的 DNG 就能试，断网也能用。

上方截图和下方修图功能来自开发版。要从源码构建，在仓库根目录运行以下命令。Windows 上可把 `python3` 换成 `python`。

```sh
python3 studio/build.py _build/moondng.html
```

用支持 Wasm-GC 的浏览器直接打开 `_build/moondng.html`。单文件里自带上面那张适马 fp 原片，打开页面前就能断网。点样片、选择本地文件或拖入多张 DNG 都能开始修图。构建时加 `--no-samples` 可以去掉样片，减小文件体积。

- 在**调整**里试试预设、曝光、亮度和白平衡。按 **W** 后点画面中的中性灰，可以校正白平衡。双指或滚轮缩放，拖动画面平移，按住对比按钮看原片，手机上直接按住照片。双击滑杆还原单项，每组标题旁也能整组还原。手机上可以点数字直接输入。
- 在**裁剪**里调整构图，在**局部**里用画笔、线性渐变或径向蒙版单独调整一块区域。浏览器允许本地存储时会记住调整，DNG 原片保持不变。多张照片之间可以用胶片条复制全局调整。
- **导出**支持原尺寸或缩小的 JPEG、8/16 位 PNG 和 PPM，也能保存未裁剪的 RAW 原值。可以导出这一张、改过的照片或全部照片。JPEG 保留部分相机和曝光信息，省略定位和机身序列号。手机支持文件分享时，单张照片保存后可在提示中点**分享**。
- 在**信息 → 显影过程** 里单独查看解码过程。用 **1–4** 从拜耳马赛克切换到成片，按 **Z** 看实际像素，按 **C** 固定一版做分屏对比，按 **J** 在屏幕上标出纯黑和纯白。可以查看单个感光点的读数，切换去马赛克算法、相机配置和附图，下载对应的 PNG 或原值。这里的设置与主界面修图分开。

要搭建可安装的网页版本并放入五张 [CC0 样片](studio/photos/gallery.tsv)，构建一个目录，再通过 HTTPS 或本机 localhost 访问。

```sh
python3 studio/build.py _build/site --gallery
```

构建时会下载缺少的样片并核对校验值。把输出路径改成 `_build/gallery.html`，就能得到内嵌这五张原片的单文件（约 210 MB）。用目录搭建网站时，访客点选后才会下载对应的 DNG。首次访问并缓存应用后，可以离线重新打开。自己的照片始终在本机处理。预览、分块和导出算法见[暗房工作原理](docs/studio.md)。

## 命令行和库

`check` 输出[读取兼容性和图像摘要报告](docs/metadata.md#compatibility--读取兼容性)。发现兼容问题或摘要不符时返回 1，文件没带图像摘要也能通过。需要同时核对内嵌原件、缺少摘要时也要报错，可用 `verify`。文件头诊断见暗房的**信息 → 兼容性**，也可在 MoonBit 中读 `@dng.inspect_dng(data).compatibility`。

`info` 输出 JSON，包括选中的主图目录、分块、黑白电平、裁剪、校正指令、相机配置、标定矩阵和适用时的首块 SOF3 扫描参数。`raw` 把含遮光边缘的整幅数据逐行写出，小端，无文件头。每个位置交错写出 `samples_per_pixel` 个数，即使原文件按平面存储。常见 Bayer、X-Trans、单色原片每处一个数，三通道 LinearRaw 依次写出 R、G、B。部分设备在写入 LinearRaw 之前已经完成插值或多帧处理。

如果一份 DNG 包含多帧全分辨率 RAW，moondng 选择像素最多的一帧。像素数相同时，保留最先读到的那一帧。例如，宾得 K-1 的四帧文件只会显影其中一帧，不做多帧合成。

| `info` 字段 | `raw` 和网页原值导出类型 | 每个采样占用字节数 |
| --- | --- | --- |
| `sample_format=1`，`bits=8…16` | `uint16` | 2 |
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

在 `moondng` 的上一级目录创建项目。这样两个项目并排放，下面的命令就能找到样片。Mooncakes 包不带原片。

```sh
moon new myproject
cd myproject
moon update
moon add molang163/moondng@0.4.0
```

用下列内容替换 `cmd/main/moon.pkg`。

```moonbit
import {
  "molang163/moondng" @dng,
  "moonbitlang/core/async/fs",
  "moonbitlang/core/env",
}

supported_targets = "native+wasm"

pkgtype(kind: "executable")
```

用下列内容替换 `cmd/main/main.mbt`。

```moonbit
///|
async fn main {
  guard @env.args()[1:] is [input, output] else {
    println("usage: moon run cmd/main --target wasm -- INPUT.dng OUTPUT.png")
    @env.exit(2)
  }
  let photo = @dng.decode(@fs.read_binary(input))
  let image = photo.develop(bits=16, exposure=-0.5)
  @fs.write_binary(output, image.png(), create_mode=CreateNew)
  println("\{photo.meta.model}  \{image.width} x \{image.height}")
}
```

在 `myproject` 里运行下面的命令，将适马原片降低半档曝光并输出 16 位 PNG。已有同名文件时，请换输出名。也可以把第一个路径换成自己的原片。

```sh
moon run cmd/main --target wasm --release -- ../moondng/examples/7280.dng fp16.png
```

这个示例用到的文件读写适用于 Wasm 和 Native。[核心库](pkg.generated.mbti)还支持 Wasm-GC 和 JS。已有文件字节时，直接调用 `@dng.decode(bytes).develop().png()` 并处理 `@dng.DngError`。另见[坐标回查示例](examples/probe/main.mbt)和 [JS/Wasm 适配层](studio/inspect/engine.mjs)。

- `inspect_dng` 读元数据，校验布局和首个扫描头。`decode` 读取全部采样。处理大型 BigTIFF 时，`inspect_dng_at` 和 `decode_at` 接收 64 位文件大小和异步分段读取函数。
- `raw.value_at(x, y, plane=0)` 按未裁剪坐标取值，越界返回 `None`。`raw.data[i]` 从 `U16`、`U32` 或 `F32` 中读取 `Double`。旧接口 `raw.samples` 和 `raw.sample_at` 仅适用于 `U16`，遇到宽整数或浮点时分别返回空数组和 `None`。
- CFA 数据可以用 `raw.sensor_plane(sample=0)`。`meta.black_at` 以有效区左上角为原点。查询 `meta.color_at` 前先用 `raw.mosaic_site` 转换存储坐标。点被裁掉或发生早期畸变校正时，可能无法一一对应。
- `meta.display_size(best_quality=true)` 返回 `raw.develop(best_quality=true)` 的成片尺寸。`color_transform` 给出增益、矩阵和插值权重。制作[缩略图](examples/develop/main.mbt)时，调用 `develop(preview_edge=320)`，从 `image.preview` 取出小图，再调用它的 `adjust()`。`image.preview_rgb8()` 返回整张大图。
- 源码版（Mooncakes 0.4.0 暂无）可用 `raw.scene_size()` 查询摆正、裁剪后的尺寸，用 `raw.scene(x=0, y=0, width=512, height=320)` 读取其中一块。[场景示例](examples/scene/main.mbt)会检查单独渲染的窗口和整图是否吻合，再将两步颜色处理的结果与 `develop()` 对照。

需要一起修改库源码时，在两个目录的上一级运行 `moon work init moondng myproject` 创建[工作区](https://docs.moonbitlang.com/en/latest/toolchain/moon/workspace.html)。在 `myproject` 里运行 `moon tree`，可以看到用的是哪一份库。想再试发布包，在 `myproject` 里新开终端。zsh 和 Bash 用 `export MOON_WORK=off`，PowerShell 用 `$env:MOON_WORK = "off"`。

### 用仓库里的原片试跑场景接口

```sh
moon run examples/scene --target wasm --release -- examples/7280.dng
```

`SceneTile.data` 按拍摄时的白平衡保存相机 RGB，每个像素连续存放三个浮点数。每次调色先建一个 `scene_color()`，然后逐行复制原始数据，调用 `to_linear` 转到线性 sRGB，调整曝光等参数，调用 `to_display` 套用风格和色调，最后做 sRGB 编码。传入整张照片里的像素中心坐标，左上角为 `(0.5, 0.5)`，水平一行的步长为 `(1, 0)`，这样局部增益才会落在正确的位置。白点处已截断的颜色会限制后续白平衡调整。`scene_size`、`scene` 和 `scene_color` 的 `lens` 参数应保持一致，避免可选裁边改变局部调色的位置。开启高光恢复后，调用 `to_linear` 时传入 `recovery=frame.recovery_row(y)`。这样即使亮部和暗部缩成一个像素，仍能保留恢复出的亮度。默认未启用时该行为空。高精度导出请用 `develop`。

`step=1` 时，常见 Bayer 照片可以从解码后的数据中只取窗口和周边像素，单次可逐行处理的镜头畸变也能按需取样。部分校正、高光恢复和不规则滤色阵列仍可能需要整幅数据。`step=4` 时，每个 4×4 区域生成一个预览像素，边缘不足一块也会保留。Bayer 预览可以先按标记值或坏点清单修复采样，再按颜色合并实测值。遇到支持的单次径向畸变校正时，先缩小传感器图像，再按每块中心的位置校正，平滑的明暗校正按文件指定的顺序，在畸变校正前或校正后取离块中心最近的采样点。预览细节可能与先显影再缩图不同。

## 支持边界

[DNG 1.7.1.0 标准覆盖表](docs/dng-coverage.md)逐项说明实拍验证、合成测试和未支持的组合。CR3、NEF、ARW 等相机原生文件属于其他格式。

- **存储**支持大小端 Classic TIFF 与 BigTIFF、SubIFD、条带、分块、分平面和交错排列。未压缩可读 8–32 位无符号整数或 16/24/32 位浮点。Deflate 支持 32 位无符号整数和浮点，按数据类型处理 DNG 预测器。
- **压缩**支持无损 JPEG SOF3、8 位有损 JPEG LinearRaw 和 [8–16 位无符号整数或半精度浮点的 JPEG XL 静态图像](docs/jpeg-xl-limits.md)。
- **显影**支持四种 Bayer 排列、X-Trans、单色和最多 16 通道的 LinearRaw，具体受压缩格式限制。可处理线性化、黑白电平、[14 种校正指令](docs/dng-coverage.md#7--opcode-processing--校正指令)、白平衡、[相机配置](docs/camera-profiles.md)、小数裁剪和八种方向。遇到无法执行的必选指令会报错。
- **其他数据**可用 `tags`、`tag`、`original` 和 `verify` [查看元数据、恢复原件和核对摘要](docs/metadata.md)。用 [`extract`](docs/auxiliary-images.md) 提取预览、增强图、缩小 RAW、深度图和蒙版。分享附件和 JSON 前请留意地理位置和设备标识。
- **内存**方面，浏览器单文件上限 256 MiB。命令行按需读取大型 BigTIFF，累计读取上限 512 MiB。全尺寸图像的采样和输出缓冲区仍可能耗尽小内存设备的内存。

## 如何验证

0.4.0 在 [91 份按 SHA-256 去重的 CC0 文件](https://github.com/molang163/moondng/blob/v0.4.0/docs/cameras.md)中显影出 90 份全尺寸成片，覆盖 25 个品牌、69 个机型名称，包含转换生成的 DNG。当前源码还能读取 [Blackmagic #7317、#4439 和 #4440](docs/verification.md#blackmagic-12-位有损-jpeg)。这三张照片在压缩值 7 下用有损 SOF1 存储 12 位 CFA，`check` 会提示这种写法不符合规范。

| 核对内容 | 实测结果 |
| --- | --- |
| [未裁剪的整数原值](docs/verification.md#传感器原值) | 67 份文件的 1,251,840,006 个值与 LibRaw 0.22.3 逐一相等。另两份有损 JPEG 的 97,718,400 个 RGB8 值与 libjpeg-turbo 相同。 |
| [额外相机回归](docs/verification.md#额外相机回归) | 另外十一份原片共 214,785,408 个采样与 LibRaw 逐值相同，四端原值和默认 RGB8 分别相同。该组单列，未计入 91 份清单。 |
| [浮点数据](docs/verification.md#浮点与分块存储) | 同一画面的六种存法，导出的 140,304,000 个 binary32 值与 LibRaw 和 tifffile/imagecodecs 逐位相同。 |
| [JPEG XL](docs/verification.md#jpeg-xl-主图) | 四张主图和一张增强图与 `djxl` 相差最多一个 16 位码值。三星样片的 221,817,600 个值全部一致。 |
| [成片颜色](docs/verification.md#显影白点与基准曝光) | 按链接中的设置对照 Adobe SDK，84 份文件中 78 份的 16 × 16 像素方块色差中位数不超过 0.25，满量程为 255。这项比较只衡量颜色，无法判断边缘锐度。 |

[复现实验](tools/README.md) · [检查抓到的真实错误](CHANGELOG.md#regression-coverage) · [耗时和内存](docs/benchmarks.md)

## 许可

[Apache-2.0](LICENSE) · [NOTICE](NOTICE) · [技术资料与样片来源](docs/sources.md)

[内置 JPEG XL 解码器](internal/jxl/README.md)采用 [suica/jxl 0.1.1](docs/sources.md#jpeg-xl) 的 [MIT 许可](internal/jxl/LICENSE-MIT)。suica 和 jxl.mbt 贡献者把 Wonwoo Choi 与其他贡献者编写的 jxl-oxide 0.12.6 移植到 MoonBit。moondng 增加了 [DNG 分块和样本处理](jpeg_xl.mbt)，修复了码流截断、单行滤波、浮点和颜色解码问题，并优化了熵解码和逆变换。

**This product includes DNG technology under license by Adobe.**
