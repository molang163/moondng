# 从 DNG 导出 Ultra HDR JPEG

**This product includes Gain Map technology under license by Adobe.**

在[暗房](guide.zh-CN.md#在浏览器里使用暗房)选**导出 → JPEG → 高光 → HDR**，或用[仓库样片试跑命令行](../README.zh-CN.md#命令行)。

同一张照片可以导出普通 JPEG 和带增益图的 JPEG。支持增益图的屏幕会按可用亮度还原高光。普通看图软件读取第一张 JPEG，得到和普通导出逐像素相同的成片。

没有高光可存时，所有增益码都为零，命令行、暗房和 `@hdr.jpeg` 会输出与同参数普通版逐字节相同的 JPEG。在 macOS 15.8.3 上实测，ImageIO 请求 HDR 时会改变带全零增益图的照片。把亮度相同的两幅图交给苹果自己的 Core Image 编码器，四张实拍和一张渐变图也都只写出了普通 JPEG。

```sh
moondng develop photo.dng plain.jpg
moondng develop photo.dng light.jpg --ultra-hdr
moondng develop photo.dng lamps.jpg --ultra-hdr --headroom 6 --gain-map-scale 2 --quality 95
moondng develop photo.dng compatible.jpg --ultra-hdr --rgb-gain-map
```

`--headroom` 指 HDR 上限相对普通白的倍数，默认 4，可选 1.01 到 32。`--gain-map-scale` 取 1、2、4 或 8，默认宽高各缩为 1/4，边缘不足一格时向上取整。细灯丝、点状反光可试 1 或 2。主图质量默认 92，增益图质量 90。两种 JPEG 都用不透明的 8 位 sRGB，Ultra HDR 需要 DNG 颜色处理，不支持蒙版合成。

默认使用灰度增益图。如果看图软件支持 HDR 却丢了灰度增益图，可加 `--rgb-gain-map`。它把同一份增益存进 RGB 三个通道，解码时需要更多内存。在下方的 Sigma fp 样张上，文件从 576537 增至 578872 字节，libultrahdr 还原的线性像素逐字节相同。

仓库根目录下可以用四个后端导出同一张样片。每次运行请给出新的输出文件名。

```sh
moon run cmd/moondng --release --target native -- develop examples/7280.dng native.jpg --exposure 1 --ultra-hdr
moon run cmd/moondng --release --target wasm -- develop examples/7280.dng wasm.jpg --exposure 1 --ultra-hdr
moon build --release --target js,wasm-gc cmd/node
node cmd/node/develop.cjs js examples/7280.dng js.jpg --exposure 1 --ultra-hdr
node cmd/node/develop.cjs wasm-gc examples/7280.dng gc.jpg --exposure 1 --ultra-hdr
```

Node 入口只提供 `develop`，与原生和 Wasm 共用解析参数和显影的 MoonBit 代码。Node 的 `--camera-profile` 只接受 DNG 内嵌配置的名称或序号。加载[外部 `.dcp` 文件](camera-profiles.md#standalone-dcp--外部相机配置)请用原生或 Wasm 命令行。实测 Node 26，输入上限 512 MiB，输出目录需支持硬链接，写完临时文件才创建最终文件名。四个后端的上述 JPEG 逐字节相同。构建后可用 `python3 tools/test_node_develop.py _build/native/release/build/cmd/moondng/moondng.exe` 复测。

## 高光从哪里来

先用原有显影流程生成普通成片。另用同样的白平衡、曝光、裁切和方向得到未裁白的线性 sRGB。若当前 DNG 配置有唯一同组 HDR 配置，只在线性一侧选用它。`--camera-profile` 指定时两侧都用指定配置。HDR 配置默认启用自己的外观，`--look` 可以覆盖。沿用 DNG 的局部增益表和 HDR 颜色变换，`--profile-gain off` 可关闭局部增益。相机的最大输出提示不改变用户设置的上限。

线性亮度 Y = 0.2126 R + 0.7152 G + 0.0722 B。令普通白为 1，目标上限为 H，d = (H − 1) / 2。用以下倍数乘普通成片解开 sRGB 曲线后的每个通道。

- Y ≤ 1 时保持原值。
- 1 < Y ≤ 1 + d 时乘 Y。
- 更亮时乘 H − d² / (Y − 1)。接缝两边斜率相同，极亮处逐渐接近 H。

每格先分别平均 HDR 和 SDR 的线性亮度，取二者的比值。全黑格的比值记作 1。以 log₂ 比值除以 log₂ H，再量化到 0–255。没有超过白点的照片，整张图的编码值都是零。灰度增益图保留普通成片的色相，已经裁成白色的太阳无法恢复独立的通道颜色。缩小增益图会让细亮线和旁边的暗像素共享增益。

只要有一个非零增益码，文件里就有两张 JPEG。主图带 sRGB ICC 和 MPF 索引。主图与附图都写了 Ultra HDR XMP 和 ISO 21496-1 APP2。两套参数使用相同的档数，gamma 为 1，两个黑位偏移均为 0。格式来源见[规范清单](sources.md#ultra-hdr-jpeg)。

## 库和 Worker

在 `moon.pkg` 中导入 `molang163/moondng` 为 `@dng`，再导入 `molang163/moondng/hdr`。以下调用使用默认显影参数，省略 `linear` 即为普通 JPEG。

```mbt nocheck
let raw = @dng.decode(data)
let source = @hdr.hdr_profile(raw)
let profile = source.meta.camera_profiles[source.meta.selected_profile]
let linear = source.develop_float(look=profile.hdr)
let jpeg = @hdr.jpeg(raw.develop(), linear~)
```

暗房按相同尺寸和质量建立 `@edit.JpegWriter` 和 `@hdr.GainMap::new(writer)`。每个 Worker 调用 `gain.render(index, renderer, edits, linear=(photo, scene))`，一次得到普通 JPEG 图带和未压缩的增益码。主图照常渲染。在线性一侧，对同一份 `source = @hdr.hdr_profile(raw)` 调用 `source.scene(linear=true, ...)` 和 `source.scene_linear_color(...)`，分别构建同一区域的 `Scene` 和 `Photo`。这样在去马赛克和缩图前就能保住过白的通道，并使用该配置的基线曝光、局部增益和外观。用户曝光只在编辑时应用一次。

增益包含局部编辑和暗角，排除锐化边界。若渲染器自身已保留高光且无需单独的 HDR 配置，可省略 `linear`，使用显示曲线之前的亮度。也可将已有的 sRGB8 和线性 RGB Float32 图带传给 `gain.strip`。输入若已裁白，换颜色变换无法找回丢掉的亮度。

按编号拼接各增益图带，把所有主图图带的总字节数和合并的增益码传给 `gain.finish(scan_size, codes, exif~)`。把返回的文件头、按编号排列的原主图图带和返回的附图顺序连接。图带长度包括重启标记和 EOI，不计旧 JPEG 头。Exif 为可选 TIFF 负载。

网页可复用暗房 JPEG 的尺寸、质量、图带高度、编辑参数和分工。给每个 Worker 的 `output` 请求设置 `format: "ultra-hdr"`，可选 `headroom` 和 `gain_map_scale`，默认均为 4。此时先返回空头。若需要兼容模式，设置 `rgb_gain_map: true`。库里的 `@hdr.jpeg` 和 `@hdr.GainMap::new` 都接受 `rgb_gain_map=true`。每个图带仍只传一份增益码，封装时才写入两个中性色度分量。

- Worker 持有原片时，照常在 `strip` 请求中给出 `raw_x` 等取图参数。
- 跨 Worker 传输细节图块时，给 `tile` 增加 `ultraHdr: true`。每个 `part` 包含 `buffer` 和 `linear` 两份 Float32 RGB 数据，连同坐标一起发到接收方的 `scene`，指定 `slot: 1`。两份缓冲区都可转移。概览图仍只发普通图块。

每条 `strip` 回复的 `buffer` 是主图图带，`gain` 是增益码。按编号收齐回复后，在参与的任一 Worker 上完成封装。全零时，Worker 的 `finish` 返回普通 JPEG 头和长度为零的 `gain`。直接调用底层 `GainMap::finish` 则始终封装附图。下例中 `ask` 负责发送消息并返回对应的回复。

```js
const scans = strips.map(part => part.buffer)
const scanSize = scans.reduce((size, part) => size + part.byteLength, 0)
const buffer = await new Blob(strips.map(part => part.gain)).arrayBuffer()
const result = await ask("finish", {scanSize, buffer})
const jpeg = new Blob([result.buffer, ...scans, result.gain], {type: "image/jpeg"})
```

用 `moon build --release --target wasm-gc studio/engine` 构建后，安装 Python Playwright 和 Chromium，运行 `python3 tools/test_hdr_worker.py ./uhdr_ref --cli moondng`。测试用两个离线 Worker 分别从原片和传入的图块编码，倒序处理图带，再检查 Exif、普通版像素、两套元数据、亮部和暗场。`--cli` 可选，用于逐字节核对同参数 AHD 浮点显影得到的增益 JPEG。实测 Sigma fp、#915 和基线曝光 −0.5 EV 的 #1988 都一致。#1988 在原曝光下增益全零，增加 0.5 EV 后增益码为 0–40。

加上 `--check-canvas` 可让 Chromium 自己解码并绘制导出的 JPEG。测试开启实验性的 `CanvasGlobalHDRHeadroom`，分别给半精度画布设置 0、1、2 档高光余量。Chromium 156 读回的 Sigma fp 亮部峰值为普通白的 1.000、1.813、3.285 倍，最后一档与 libultrahdr 的 3.326 相差约 1.2%。只留 XMP、只留 ISO 和两套都保留时，灰度与 RGB 增益图的三档峰值都相同。

普通版在三档都为 1.000。暗场在两个解码器上的峰值分别为 0.117 和 0.132，因此测试在浏览器内逐像素检查调高上限时暗场是否变亮。画布测试不测量手机或显示器的实际亮度。

## 外部解码实测

用仓库的 Sigma fp 样张 `examples/7280.dng`，1920×1080，曝光 +1 EV。Google libultrahdr 2.0.2 解出线性 RGBA 半精度像素。比较对象是压缩前的 8 位成片还原为线性 RGB 后乘上逐像素目标倍数，误差包含两次 JPEG 压缩、增益图重采样和解码舍入。表中每一项误差按 RGB 通道统计，普通白为 1。

| 增益图宽高 | 文件字节 | 平均绝对误差 | 均方根误差 | 最大绝对误差 | 过白区域平均绝对误差 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1/4 | 576537 | 0.00766 | 0.02872 | 1.691 | 0.11405 |
| 1/2 | 583972 | 0.00649 | 0.01752 | 1.251 | 0.06227 |
| 原尺寸 | 609866 | 0.00569 | 0.00978 | 0.480 | 0.02209 |

普通 JPEG 为 570698 字节。默认 HDR 多 5839 字节，约 1.0%。用 moonc 1.0.0-rc3 发布构建，在 Ryzen 7 6800H 上单独分配一个物理核，两种导出交替执行五轮。从读 DNG 到写完文件，原生 CLI 的中位用时为普通 0.395 秒、HDR 0.655 秒，Wasm CLI 用 `moonrun` 分别为 0.767 秒、1.142 秒。CLI 显影两次，额外保存线性 RGB，每像素 12 字节。

Pillow 13 和 Chromium 156 的 SDR 画布逐像素核对了默认设置和 3.5 倍白、1/2 尺寸的增益图，两次都与普通版完全一致。单独保留任一套增益元数据再交给 libultrahdr，线性输出与双元数据版本逐字节相同。此图曝光降到 −5 EV 后，所有增益码都为 0。显示器能达到的实际亮度仍需在设备上检查。

在 macOS 15.8.3 上，系统解码器 ImageIO 能识别这张 Sigma fp 照片的灰度和 RGB 增益图。请求 HDR 解码时，两种文件的线性 RGB 峰值都达到普通白的 3.24 倍。主图的 MPF 索引须放在第一个 JPEG 量化表（DQT）之前，移到扫描数据前、量化表之后时，这个版本的 ImageIO 只读出普通照片。尚未在 iPhone 真机上验证。

另用 [raw.pixls.us](https://raw.pixls.us/) 的 10 张 CC0 实拍验证了日落、灯光、逆光窗户和雪地反光。#7150、#2310、#2912 用原曝光，#2190、#1988、#7751 加 0.5 EV，#3108、#915、#752、#7104 加 1 EV。默认 1/4 增益图下，普通版合计 57,930,392 字节，HDR 版 58,157,024 字节。两种 SDR 解码器分别核对了 245,750,864 个像素，差异为零。逐张计算线性 RGB 平均绝对误差，10 张的中位数为 0.00713，仅统计过白区域为 0.02197。

窗外远景 #7104 的 49,939,200 个像素中仅 70 个超过普通白，亮区误差最高，达到 0.23061。对点光源可调高增益图分辨率。另测暗场 #2649，以及恢复原曝光的雪地 #2190 和窗户 #1988，三个文件的增益码都全为零。

用 [RawDB 的 iPhone 15 Pro 样片 `apple15`](../tools/verify_jxl.py) 检查相机的局部增益。这张 DNG 1.7 含一份 48×64×257 的 `ProfileGainTableMap`，只有 SDR 配置。曝光 +1 EV 时，开启和关闭 `--profile-gain` 后，1512×2016 的增益图有 310,298 个采样值不同。两次导出的主图都与相应的普通版逐像素相同。默认开启时，libultrahdr 还原的线性 RGB 平均绝对误差为 0.00424，过白区域为 0.01297。成对的 HDR 配置和 `ProfileGainTableMap2` 另用[合成 DNG](../hdr/dng_wbtest.mbt) 测试。

给 libultrahdr 分别设定 1、2、4 倍的显示上限，Sigma fp 的线性 RGB 峰值依次为 1.000、1.800、3.238，日落 #3108 为 1.000、1.536、2.361。暗场 #2649 的 2,025,856 个像素在三个上限下都相同。这些是解码器的输出值，实际亮度还取决于看图软件和屏幕。

复测需要带开发头文件的 libultrahdr、C++17 编译器、Python、NumPy 和 Pillow。只在这个独立测试工具中链接 Google 库。运行时用空目录保存输出，原片若有成对配置，导出 PFM 时需显式指定对应 HDR 配置和 `--look on`。

```sh
c++ -std=c++17 tools/uhdr_ref.cpp -luhdr -o uhdr_ref
mkdir -p out
for name in base.jpg display.ppm scene.pfm; do
  moondng develop examples/7280.dng "out/$name" --exposure 1
done
moondng develop examples/7280.dng out/hdr.jpg --exposure 1 --ultra-hdr
python3 tools/verify_ultra_hdr.py ./uhdr_ref out/base.jpg out/hdr.jpg \
  out/display.ppm out/scene.pfm --check-both
moondng develop examples/7280.dng out/rgb.jpg --exposure 1 --ultra-hdr --rgb-gain-map
python3 tools/verify_ultra_hdr.py ./uhdr_ref out/base.jpg out/rgb.jpg \
  out/display.ppm out/scene.pfm --check-both --rgb-gain-map
for boost in 1 2 4; do
  ./uhdr_ref out/hdr.jpg "out/boost$boost" "$boost" > /dev/null
done
python3 - <<'PY'
import numpy as np
for boost in (1, 2, 4):
    rgba = np.fromfile(f"out/boost{boost}.rgba16f", "<f2").reshape(-1, 4)
    print(boost, float(rgba[:, :3].max()))
PY
```

## 用 Android 系统解码器复测

在 Android 15 的 AOSP ATD x86_64 模拟器（AE3A.240806.019）上，默认的 `ImageDecoder` 为 9 份灰度增益图文件都返回了带增益图的 `HARDWARE` 位图。再用 `BitmapFactory` 和软件模式的 `ImageDecoder` 逐像素对照主图，并与 libultrahdr 拆出的灰度 JPEG 逐点核对增益。两条路径都通过了像素、增益范围、gamma、黑位偏移和显示上限检查。

样本包括 CLI 和离线 Worker 导出、日落原图和三联图、暗场、用 iPhone 原片导出的两份全尺寸 JPEG，以及上限为 3.5 倍和 6 倍的自定义文件。暗场增益全零。1919×1077 的裁切图按 1/8 缩放，系统读到 240×135 的增益图和 6.0000024 倍上限。另将 Sigma fp 文件中的两套元数据分别屏蔽一套，仅留 XMP 或 ISO 时都能正确解码。

Android 14 的 AOSP ATD x86_64 镜像（UE1A.230829.036.A1）上，两种软件解码器都通过了上述 9 份文件的逐点核对。单留 XMP 时能识别增益图，单留 ISO 时读不到。默认 `ImageDecoder` 返回的硬件位图丢了灰度增益图。用 Android 自带的 `Bitmap.compress` 生成两份对照 JPEG，硬件位图同样丢了灰度增益图，保留了 RGB 增益图。两台模拟器都报告不支持 160×120 单通道 `R_8` 采样纹理，仅凭这一项无法判断是否需要兼容模式。

用 RGB 增益图再测四份文件，包括命令行和 Worker 导出的 Sigma fp 照片、日落原图和三联图。两台模拟器的默认硬件解码都保留了增益图，软件解码读出的三个通道都与灰度版逐点相同。Android 15 也通过了 RGB 版 Sigma fp 单留 XMP 和单留 ISO 的检查。以上结果只代表受测环境，没有测量手机屏幕亮度。

用上一节生成的三份 JPEG，在 Android 14 或更新的模拟器上运行[验证程序](../tools/CheckUltraHdr.java)。主机使用 JDK 21、Android SDK Platform 37.0 和 Build Tools 36.0.0。将 `serial` 改成 `adb devices` 列出的目标模拟器。程序先核对两种软件解码的像素，再检查默认解码器。任一步失败都返回 1。若只测软件解码，在最后的 `4` 后加 `--software-only`。

复测兼容模式时，把下面命令中的 `hdr.jpg` 全部换成 `rgb.jpg`，继续用原来的 `boost4.gain.jpg` 对照三个通道。

```sh
(
set -eu
serial=emulator-5664
jar="$ANDROID_HOME/platforms/android-37.0/android.jar"
mkdir -p out/java out/dex
javac --release 11 -cp "$jar" -d out/java tools/CheckUltraHdr.java
"$ANDROID_HOME/build-tools/36.0.0/d8" --min-api 34 --lib "$jar" \
  --output out/dex out/java/CheckUltraHdr.class
dir=$(adb -s "$serial" shell mktemp -d /data/local/tmp/moondng.XXXXXX)
cleanup() {
  adb -s "$serial" shell "cd '$dir' && rm -f classes.dex base.jpg hdr.jpg boost4.gain.jpg && rmdir '$dir'"
}
trap cleanup EXIT
adb -s "$serial" push out/dex/classes.dex out/base.jpg out/hdr.jpg out/boost4.gain.jpg "$dir/"
adb -s "$serial" shell "cd '$dir' && chmod 444 classes.dex && \
  CLASSPATH=$dir/classes.dex app_process / CheckUltraHdr base.jpg hdr.jpg boost4.gain.jpg 4"
)
```
