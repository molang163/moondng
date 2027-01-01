# moondng 使用指南

[回到首页](../README.zh-CN.md) · [English](guide.md)

[原生命令行](#用原生命令行查看压缩原片) · [原值格式](#原值格式) · [配方和连拍](#配方和连拍) · [显影选项](#显影选项) · [库调用](#库调用示例) · [场景接口](#用仓库里的原片试跑场景接口) · [暗房](#在浏览器里使用暗房) · [支持边界](#支持边界) · [验证](#如何验证)

先按[快速上手](../README.zh-CN.md#先显影一张真实照片)取得源码。运行 `moon version --all`，确认 `moonc` 至少为 `1.0.0-rc3`。版本过低时运行 `moon upgrade`。除独立工程外，命令都在仓库根目录运行。

用[命令行](../README.zh-CN.md#命令行)试用相机颜色、外部配置、HDR 导出、配方、写出 DNG 和连拍合成。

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

在[佳能 #2649](../tools/samples.tsv#L11) 上，`t-ujiie-g/tiff`、`moonbitstack/moonimage` 和 `mizchi/image` 都读到了 256 × 143 的缩略图。`riantr/moonbit_image` 遇到不支持的 TIFF 字段类型。moondng 从 SubIFD 找到 1920 × 1080 的 Bayer 主图，显影成 1904 × 1064 的彩色照片。

换成 LG #1043 和适马 #7280，`t-ujiie-g/tiff` 读出的原始采样与 `moondng raw` 逐值相同。详见[四个库的版本、调用入口和复现命令](tiff-readers.md)。

## 命令行参考

`check` 输出[读取兼容性和图像摘要报告](metadata.md#compatibility--读取兼容性)。发现兼容问题或摘要不符时返回 1，文件没带图像摘要也能通过。需要同时核对内嵌原件、缺少摘要时也要报错，可用 `verify`。文件头诊断见暗房的**信息 → 兼容性**，也可在 MoonBit 中读 `@dng.inspect_dng(data).compatibility`。

### 原值格式

`info` 输出 JSON，包括选中的主图目录、分块、黑白电平、裁剪、校正指令、相机配置、标定矩阵和适用时的首块 SOF3 扫描参数。`raw` 把含遮光边缘的整幅数据逐行写出，小端，无文件头。每个位置交错写出 `samples_per_pixel` 个数，即使原文件按平面存储。常见 Bayer、X-Trans、单色原片每处一个数，三通道 LinearRaw 依次写出 R、G、B。部分设备在写入 LinearRaw 之前已经完成插值或多帧处理。

如果一份 DNG 包含多帧全分辨率 RAW，moondng 选择像素最多的一帧。像素数相同时，保留最先读到的那一帧。例如，宾得 K-1 的四帧文件只会显影其中一帧，不会合并文件内的四帧。[连拍合成](burst.md)需要多份独立的 DNG。

| `info` 字段 | `raw` 和网页原值导出类型 | 每个采样占用字节数 |
| --- | --- | --- |
| `sample_format=1`，`bits=8…16` | `uint16` | 2 |
| `sample_format=1`，`bits=17…32` | `uint32` | 4 |
| `sample_format=3`，`bits=16、24、32` | IEEE `float32` | 4 |

`raw … --linearized` 只多做一次线性化查表。表非空时输出 `uint16`，没表时与 `raw` 相同。两种导出都保留黑电平，不执行校正指令。

遇到有损 JPEG（`Compression=34892`）时，`raw` 导出 JPEG 解码后各通道的码值（0–255），尚未应用相机曲线。压缩时丢掉的信息无法找回。`develop` 在归一化之后、白平衡之前执行 `OpcodeList2` 的必选曲线，即使指定 `--lens off` 也会执行。

### 配方和连拍

- `develop IN.dng OUT.jpg --recipe FILE` 保留暗房配方里的导出大小、质量和预览采样。文件扩展名要与配方的 JPEG、PNG 或 PPM 一致。只给[调整参数](../examples/edits.json)时，按扩展名导出原尺寸 8 位成片，JPEG 质量为 92。
- 想得到和网页下载相同的 HDR 照片，先存好普通 JPEG 配方，再选 HDR。命令行用 `develop IN.dng OUT.jpg --recipe FILE --ultra-hdr --rgb-gain-map`。网页用 RGB 增益图，省略 `--rgb-gain-map` 可得到灰度增益图。单张显影时，配方只能搭配 `--ultra-hdr` 及其选项 `--headroom`、`--gain-map-scale`、`--rgb-gain-map`。HDR 要求 JPEG 扩展名，遇到 PNG 或 PPM 配方会报错。曝光和质量等参数请在配方里调整。
- `batch IN_DIR OUT_DIR --recipe FILE` 按文件名处理当前目录下的 DNG。目录本身没有扩展名，需给[含输出格式的完整配方](../examples/light.moondng.json)。单张和批量使用同一条显影路径。遇到坏片或目标已存在会报错并继续处理[其余照片](batch.md)。
- `convert IN.dng OUT.dng --recipe FILE` 在副本中写入调整和新预览。省略配方可直接[转存 DNG](writing.md)。`auto` 原样保留已压缩的图像。少数搬过去会读错的（部分大疆照片、DNG 1.0 的老文件）改为重新无损压缩，感光值不变。`--compression jpeg` 和 `--compression jxl` 均会无损重编码。`--lossy` 对已识别的有损主图采用自动模式，避免再次损失。对其余原片，只有文件比无损副本更小时才使用有损压缩。`--distance 0.3` 强制有损重编码。两者均不能与 `--compression` 同用。用 `recipe IN.dng` 读回调整和已保存的采样设置，找不到内嵌调整时输出 `null`。
- `burst a.dng b.dng c.dng out.dng --reference b.dng` 将[同曝光 Bayer 连拍](burst.md)合成一张。输出路径放在所有输入之后。参考帧可省略，或给唯一文件名或输入时使用的路径。包围曝光用 `--bracket`，参考帧须是最短曝光之一。
  机型、方向、尺寸、有效区或 Bayer 排列不同时，报错会列出两张照片的路径和各自的值。指定参考帧时和它比，否则在自动选帧前和第一张比。
- `denoise IN.dng OUT.dng --strength 0.7` 给[单张拜耳原片降噪](burst.md#单张-raw-降噪)，输出仍是 DNG。
- `camera-look IN.dng` 从这张照片的内嵌预览估计一组[可调参数](camera-look.md)。无可靠匹配时输出 `null`。它和下面控制配置表的 `--look` 是两回事。
- `export-profile IN.dng OUT.dcp --camera-profile 1` 导出第二套内嵌配置，省略选项时导出当前配置。嵌入策略可能禁止导出。用 `develop IN.dng OUT.png --camera-profile ./OUT.dcp` 读取[外部配置](camera-profiles.md#standalone-dcp--外部相机配置)。

请给新的输出路径。命令用法或配方内容有误返回 2，读写或处理失败返回 1。

### 显影选项

| `develop` 选项 | 作用 |
| --- | --- |
| `--recipe FILE` | 套用[暗房配方](#配方和连拍)，也可传只含调整的 JSON。同一份配方下，彩色降噪和网页取样范围一致，包括网页中断后用低内存模式重新导出时 |
| `--quality N` | JPEG 质量 1–100，默认 92 |
| `--ultra-hdr` | 在 sRGB JPEG 里加入[高光增益图](ultra-hdr.md)。增益码全为零时，命令行会保存普通 JPEG，在标准错误里提示，退出码为 0。以下三项只在加此开关时可用 |
| `--headroom N` | HDR 峰值亮度与 SDR 白色亮度的比值，1.01–32，默认 4 |
| `--gain-map-scale N` | 增益图宽高各除以 1、2、4 或 8，默认 4 |
| `--rgb-gain-map` | 把同一增益写入 RGB 三个通道，供无法读取灰度增益图的软件使用 |
| `--image N` | 按 [`info` 的编号](auxiliary-images.md)选择增强图或缩小 RAW，省略时显影主图 |
| `--mask N`、`--background` | 选匹配的透明度图或语义蒙版。默认输出透明 PNG（`transparent`），选 `black` 或 `white` 可输出黑底或白底的 PNG、PPM |
| `--stage` | `sensor`、`demosaic`、`balanced`、`srgb`，默认成片 |
| `--algorithm` | `bilinear` 双线性，默认值。`malvar` 采用 5 × 5 滤波。`ahd` 按局部纹理选方向 |
| `--temperature`、`--tint` | 1667–15000 K、−150 到 +150。省略时用拍摄白平衡 |
| `--camera-profile` | 输入 `info` 列出的完整配置名、从 0 开始的序号或外部 `.dcp` 路径。默认匹配拍摄时的名称，未匹配时用第 0 套 |
| `--profile` | `auto` 在当前配置的最多三套光源标定间插值。`single` 优先选择日光标定 |
| `--look` | 所选 SDR 配置有风格表或曲线时，默认在显示输出中应用[配置中的风格表和曲线](camera-profiles.md)。用 `off` 关闭。线性输出、HDR 配置或只有局部颜色表时，用 `on` 开启 |
| `--icc` | 选 `as-shot`（拍摄时）或 `current`（当前）的内嵌 ICC。默认 `off` 使用 DNG 标定 |
| `--lens`、`--hue-sat` | 两项默认都是 `on`。`--lens off` 只跳过可选校正指令。`sensor` 沿用第三表裁边结果，跳过该表的通道校正。`--hue-sat off` 关闭相机色相饱和度表 |
| `--profile-gain` | 成片应用 ProfileGainTableMap 局部亮度补偿，默认 `on`。用 `off` 比较效果 |
| `--highlights` | 默认 `off`。设 `on` 尝试估算近中性亮部中已饱和的绿色，只影响成片 |
| `--exposure`、`--brightness`、`--saturation` | 曝光 −16 到 +16 EV，中间调 −1 到 +1，饱和度 0 到 2。默认分别为 0、0、1 |
| `--tone`、`--bits` | `natural`（默认）、`clip`、`linear`。每通道 8 位（默认）或 16 位 |
| `--sample N` | 选择 CFA 每个感光点的第几路读数，从 0 开始，默认 0。导出 RAW 保留全部读数 |
| `--best-quality` | 两个方向的默认缩放系数再乘 BestQualityScale，然后旋转 |
| `--orientation` | 用 TIFF 方向 1–8 覆盖文件标记。未知方向 9 和 1 一样按存储顺序显示。例如 Nexus 5X 样本 #1110 的倒置画面，可用 3 旋转 180° |

扩展名可选 JPEG、PNG、二进制 PPM 或浮点 PFM。JPEG 使用 8 位 sRGB 和 natural 或 clip 色调。观察线性整数值用 `--tone linear --bits 16`。要保留变换后的负值和超白值，直接输出 `.pfm`，它使用线性 float32，不能加 `--bits`。三通道 LinearRaw 在 `sensor` 和 `demosaic` 阶段都输出校正电平后的相机 RGB，不能选 Malvar、AHD 或绿色高光修复。四个阶段都应用裁剪和方向。

## 库调用示例

在 `moondng` 的上一级目录创建项目。这样两个项目并排放，下面的命令就能找到样片。Mooncakes 包不带原片。

```sh
moon new myproject
cd myproject
moon update
moon add molang163/moondng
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

这个示例用到的文件读写适用于 Wasm 和 Native。[核心库](../pkg.generated.mbti)还支持 Wasm-GC 和 JS。已有文件字节时，直接调用 `@dng.decode(bytes).develop().png()` 并处理 `@dng.DngError`。另见[坐标回查示例](../examples/probe/main.mbt)和 [JS/Wasm 适配层](../studio/inspect/engine.mjs)。

- `inspect_dng` 读元数据，校验布局和首个扫描头。`decode` 读取全部采样。处理大型 BigTIFF 时，`inspect_dng_at` 和 `decode_at` 接收 64 位文件大小和异步分段读取函数。
- `raw.value_at(x, y, plane=0)` 按未裁剪坐标取值，越界返回 `None`。`raw.data[i]` 从 `U16`、`U32` 或 `F32` 中读取 `Double`。旧接口 `raw.samples` 和 `raw.sample_at` 仅适用于 `U16`，遇到宽整数或浮点时分别返回空数组和 `None`。
- CFA 数据可以用 `raw.sensor_plane(sample=0)`。`meta.black_at` 以有效区左上角为原点。查询 `meta.color_at` 前先用 `raw.mosaic_site` 转换存储坐标。点被裁掉或发生早期畸变校正时，可能无法一一对应。
- `meta.display_size(best_quality=true)` 返回 `raw.develop(best_quality=true)` 的成片尺寸。`color_transform` 给出增益、矩阵和插值权重。制作[缩略图](../examples/develop/main.mbt)时，调用 `develop(preview_edge=320)`，从 `image.preview` 取出小图，再调用它的 `adjust()`。`image.preview_rgb8()` 返回整张大图。
- 按条带或图块解码时，先用 `let raw = @dng.decode_header(file)` 读取完整文件的头信息。遍历 `raw.blocks()`，从每块的 `offset` 处读取 `length` 个字节，只把这段数据传给 `raw.decode_block(index, bytes)`。用 `raw.put_block(index, block)` 汇集结果，每块传一次，顺序不限。收齐后即可读取整张原图的采样值。
- 用 `raw.scene_size()` 查询摆正、裁剪后的尺寸，用 `raw.scene(x=0, y=0, width=512, height=320)` 读取其中一块。[场景示例](../examples/scene/main.mbt)会检查单独渲染的窗口和整图是否吻合，再将两步颜色处理的结果与 `develop()` 对照。

需要一起修改库源码时，在两个目录的上一级运行 `moon work init moondng myproject` 创建[工作区](https://docs.moonbitlang.com/en/latest/toolchain/moon/workspace.html)。在 `myproject` 里运行 `moon tree`，可以看到用的是哪一份库。想再试发布包，在 `myproject` 里新开终端。zsh 和 Bash 用 `export MOON_WORK=off`，PowerShell 用 `$env:MOON_WORK = "off"`。

### 用仓库里的原片试跑场景接口

回到 `moondng` 仓库根目录运行。

```sh
moon run examples/scene --target wasm --release -- examples/7280.dng
```

`SceneTile.data` 按拍摄时的白平衡保存相机 RGB，每个像素连续存放三个浮点数。每次调色先建一个 `scene_color()`，然后逐行复制原始数据，调用 `to_linear` 转到线性 sRGB，调整曝光等参数，调用 `to_display` 套用风格和色调，最后做 sRGB 编码。传入整张照片里的像素中心坐标，左上角为 `(0.5, 0.5)`，水平一行的步长为 `(1, 0)`，这样局部增益才会落在正确的位置。白点处已截断的颜色会限制后续白平衡调整。`scene_size`、`scene` 和 `scene_color` 的 `lens` 参数应保持一致，避免可选裁边改变局部调色的位置。开启高光恢复后，调用 `to_linear` 时传入 `recovery=frame.recovery_row(y)`。这样即使亮部和暗部缩成一个像素，仍能保留恢复出的亮度。默认未启用时该行为空。高精度导出请用 `develop`。

`step=1` 时，常见 Bayer 照片可以从解码后的数据中只取窗口和周边像素，单次可逐行处理的镜头畸变也能按需取样。部分校正、高光恢复和不规则滤色阵列仍可能需要整幅数据。`step=4` 时，每个 4×4 区域生成一个预览像素，边缘不足一块也会保留。简单 Bayer 预览按颜色直接合并实测值，细节可能与先显影再缩图不同。

## 在浏览器里使用暗房

在浏览器中[打开在线暗房](https://molang163.github.io/moondng/)，从五张样片里选一张，或打开自己的 DNG。照片在本机处理，无需上传。

在 iPhone 上选原片、找导出的照片，见[手机选片与保存](phone-import.md)。想对照微信和 Safari 的表现，可以跟着[十分钟检查单](iphone-check.md)试一次。

要在断网时使用，先[下载离线版（含一张原片）](https://github.com/molang163/moondng/releases/latest/download/moondng-example.html)，再用浏览器打开 `moondng-example.html`。

要从源码构建暗房，在仓库根目录运行以下命令。Windows 上可把 `python3` 换成 `python`。

```sh
python3 studio/build.py _build/moondng.html
```

直接打开 `_build/moondng.html`。触屏设备用 Wasm，桌面浏览器需要 Wasm-GC。单文件里自带快速上手用的适马 fp 原片，打开页面前就能断网。点样片、选择本地文件或拖入多张 DNG 都能开始修图。构建时加 `--no-samples` 可以去掉样片，减小文件体积。

- 在**调整**里试试预设、曝光、亮度和白平衡。按 **W** 后点画面中的中性灰，可以校正白平衡。双指或滚轮缩放，拖动画面平移，按住对比按钮看原片，手机上直接按住照片。双击滑杆还原单项，每组标题旁也能整组还原。手机上可以点数字直接输入。
- 在**裁剪**里调整构图，在**局部**里用画笔、线性渐变或径向蒙版单独调整一块区域。浏览器允许本地存储时会记住调整，DNG 原片保持不变。多张照片之间可以用胶片条复制全局调整。
- **导出**支持原尺寸或缩小的 JPEG、8/16 位 PNG 和 PPM，也能保存未裁剪的 RAW 原值。可以导出这一张、改过的照片或全部照片。JPEG 保留部分相机和曝光信息，省略定位和机身序列号。手机支持文件分享时，单张照片保存后可在提示中点**分享**。
- 在**信息 → 显影过程** 里单独查看解码过程。用 **1–4** 从拜耳马赛克切换到成片，按 **Z** 看实际像素，按 **C** 固定一版做分屏对比，按 **J** 在屏幕上标出纯黑和纯白。可以查看单个感光点的读数，切换去马赛克算法、相机配置和附图，下载对应的 PNG 或原值。这里的设置与主界面修图分开。
- **相机**在预设里。它根据[内嵌预览](camera-look.md)估计颜色和明暗，点选后仍能改每个滑杆。没有可靠匹配时，试试其他预设。
- **合成连拍**可以选同一台相机连续拍的 2–15 张拜耳 DNG。暗房自动区分[相同曝光和包围曝光](burst.md)，合成后能继续调色。
- **导出 → JPEG → 高光 → HDR** 会写入[增益图](ultra-hdr.md)。支持 HDR 的软件能用它还原更亮的高光。
- **导出 → DNG → 体积**可选**无损**或**瘦身**。瘦身允许有损压缩，请保留原片。改过照片时，在**调整**里选**带上**就能把修改存进[副本](writing.md)。分享前检查副本里的定位和机身信息。
- 导出普通 JPEG、PNG 或 PPM 时，点**存配方**。把配方拖到另一张打开的照片上就能套用调整，也能[交给命令行处理整个目录](batch.md)。

要搭建可安装的网页版本并放入五张 [CC0 样片](../studio/photos/gallery.tsv)，构建一个目录，再通过 HTTPS 或本机 localhost 访问。

```sh
python3 studio/build.py _build/site --gallery
```

构建时会下载缺少的样片并核对校验值。把输出路径改成 `_build/gallery.html`，就能得到内嵌这五张原片的单文件（约 210 MB）。用目录搭建网站时，访客点选后才会下载对应的 DNG。首次访问并缓存应用后，可以离线重新打开。自己的照片始终在本机处理。预览、分块和导出算法见[暗房工作原理](studio.md)。

## 支持边界

[DNG 1.7.1.0 标准覆盖表](dng-coverage.md)逐项说明实拍验证、合成测试和未支持的组合。CR3、NEF、ARW 等相机原生文件属于其他格式。

- **存储**支持大小端 Classic TIFF 与 BigTIFF、SubIFD、条带、分块、分平面和交错排列。未压缩可读 8–32 位无符号整数或 16/24/32 位浮点。Deflate 支持 32 位无符号整数和浮点，按数据类型处理 DNG 预测器。与 Adobe DNG SDK 一样，读取 8 位或 16 位无符号整数 Deflate 主图时会提示编码不符合规范。
- **压缩**支持无损 JPEG SOF3、8 位有损 JPEG LinearRaw 和 [8–16 位无符号整数或半精度浮点的 JPEG XL 图像](jpeg-xl-limits.md)。一个块中有多帧时，返回最后一个显示帧合成后的画布。
- **显影**支持四种 Bayer 排列、X-Trans、单色和最多 16 通道的 LinearRaw，具体受压缩格式限制。可处理线性化、黑白电平、[14 种校正指令](dng-coverage.md#7--opcode-processing--校正指令)、白平衡、[相机配置](camera-profiles.md)、小数裁剪和八种方向。遇到无法执行的必选指令会报错。
- **其他数据**可用 `tags`、`tag`、`original` 和 `verify` [查看元数据、恢复原件和核对摘要](metadata.md)。用 [`extract`](auxiliary-images.md) 提取预览、增强图、缩小 RAW、深度图和蒙版。分享附件和 JSON 前请留意地理位置和设备标识。
- **输入尺寸**每边最多 100,000 像素。整图和含填充的单个分块都要同时满足 2.56 亿像素和 5.12 亿个原始样本两项上限。样本数按宽 × 高 × 每像素样本数计算，分平面存储也要合计。单通道 Bayer 可达 2.56 亿像素，三通道 LinearRaw 最多 170,666,666 像素。解码后每个样本占 2 或 4 字节。[JPEG XL](jpeg-xl-limits.md) 另有单块内存限制。
- **输出尺寸**按裁剪和缩放后的结果计算。PNG 和 PPM 最多 2.56 亿像素，单边上限与输入相同。浮点 RGB 每像素占 12 字节，预留 40 字节的 PFM 文件头空间后，一张 PFM 或一个 `scene` 输出块最多 178,956,967 像素。更大的图像可分成小块读取，或增大 `scene` 的采样步长。
- **内存**方面，浏览器单文件上限 256 MiB。命令行累计读取上限 512 MiB，大型 BigTIFF 按需分段读取。解码后的样本、处理缓冲区和输出合计可能远大于文件本身。即使图像尺寸合规，设备或进程可用内存不足时，运行时也可能在返回错误前直接中止。

## 如何验证

下列历史结果各自对应链接中的版本和测试环境。

2026 年 12 月 26 日，0.4.0 在 [91 份按 SHA-256 去重的 CC0 文件](https://github.com/molang163/moondng/blob/v0.4.0/docs/cameras.md)中显影出 90 份全尺寸成片，覆盖 25 个品牌、69 个机型名称，包含转换生成的 DNG。0.5.0 还能读取 [Blackmagic #7317、#4439 和 #4440](verification.md#blackmagic-12-位有损-jpeg)。这三张照片在压缩值 7 下用有损 SOF1 存储 12 位 CFA，`check` 会提示这种写法不符合规范。

| 核对内容 | 实测结果 |
| --- | --- |
| [未裁剪的整数原值](verification.md#传感器原值) | 67 份文件的 1,251,840,006 个值与 LibRaw 0.22.3 逐一相等。另两份有损 JPEG 的 97,718,400 个 RGB8 值与 libjpeg-turbo 相同。 |
| [额外相机回归](verification.md#额外相机回归) | 另外十一份原片共 214,785,408 个采样与 LibRaw 逐值相同，四端原值和默认 RGB8 分别相同。该组单列，未计入 91 份清单。 |
| [浮点数据](verification.md#浮点与分块存储) | 同一画面的六种存法，导出的 140,304,000 个 binary32 值与 LibRaw 和 tifffile/imagecodecs 逐位相同。 |
| [JPEG XL](verification.md#jpeg-xl-主图) | 四张主图和一张增强图与 `djxl` 相差最多一个 16 位码值。三星样片的 221,817,600 个值全部一致。 |
| [成片颜色](verification.md#显影白点与基准曝光) | 按链接中的设置对照 Adobe SDK，84 份文件中 78 份的 16 × 16 像素方块色差中位数不超过 0.25，满量程为 255。这项比较只衡量颜色，无法判断边缘锐度。 |

[复现实验](../tools/README.md) · [检查抓到的真实错误](../CHANGELOG.md#regression-coverage) · [耗时和内存](benchmarks.md)
