# Three ways to use moondng · 三个库调用示例

Run each command from the [repository root](../README.md#try-a-real-dng) after `moon update`. The [Sigma fp DNG](../docs/sources.md) comes with the checkout. If you installed the library from Mooncakes, use your own DNG or get the [sample](https://raw.githubusercontent.com/molang163/moondng/a6d5a0dac76112747892f411d105a17babdb4852/examples/7280.dng) separately.

在[源码仓库根目录](../README.zh-CN.md#先显影一张真实照片)执行一次 `moon update`。下面三条命令可以单独运行。仓库附带适马 fp 原片。用 Mooncakes 安装库时，请换用自己的 DNG，或单独下载上面的样片。

## 1. Camera settings · 只读拍摄信息

```sh
moon run examples/probe --target wasm --release -- --info examples/7280.dng
```

[probe](probe/main.mbt) reads the file into memory. `@dng.inspect_dng` reads metadata without decoding all pixels. Look for the model, stored size, bit depth and, when present, ISO and lens. Remove `--info` to decode the photo and trace the top left display pixel back to the sensor.

程序把文件读入内存，用 `@dng.inspect_dng` 取出机型、存储尺寸和位深，省去整图解码。文件里有感光度和镜头型号时也会打印。去掉 `--info` 可以解码原片，从成片左上角回查感光点。

## 2. Edited thumbnail · 做一张调过曝光的缩略图

```sh
moon run examples/develop --target wasm --release -- --thumb examples/7280.dng _build/thumb.ppm
```

[develop](develop/main.mbt) renders the full image once. `preview_edge=320` also keeps a small view. Call `view.adjust(exposure=-0.5)` again with another value to change the exposure without decoding again. For this file the result is a 320 × 180 binary PPM. Choose a new output name on each run.

第一次仍会显影整张照片。`preview_edge=320` 让库同时保留一张小图。示例把曝光降低半档，给红绿蓝字节加上 PPM 文件头，得到 320 × 180 的缩略图。换个曝光值再次调用 `view.adjust` 就能调亮调暗。重复运行请换输出文件名。

To try the same adjustment in the [online darkroom](https://molang163.github.io/moondng/), open `examples/7280.dng` from your checkout and set **Exposure** to `-0.50`. The Sigma fp photo in the online gallery is a different shot.

想看看降低半档的效果，可以[打开在线暗房](https://molang163.github.io/moondng/)，选择仓库中的 `examples/7280.dng`，把**曝光**调到 `-0.50`。在线画廊里的适马 fp 样片是另一张照片。

## 3. Render a viewport · 单独显影一个窗口

```sh
moon run examples/scene --target wasm --release -- examples/7280.dng
```

[scene](scene/main.mbt) renders a window independently and compares it with the same region of the full image. It also processes the full image one row at a time. Try changing the linear RGB values between `to_linear` and `to_display`. The final comparison checks the unedited result, so an intentional edit can fail it.

示例先检查单独显影的窗口是否和整图对应区域一致。接着逐行调色，与默认显影结果比较。想改曝光，可以在 `to_linear` 和 `to_display` 之间调整线性红绿蓝数值。最后一项检查以原始效果为准，主动调色后可能不通过。

## Use your own project · 换成自己的工程

After [installing moondng from Mooncakes](../README.md#library-example), copy both `moon.pkg` and `main.mbt` from `probe`, `develop` or `scene` to `cmd/main`. Run `moon run cmd/main` with the same options and your own file paths. The scene example requires 0.5.0 or newer.

按[库调用示例](../README.zh-CN.md#库调用示例)安装 moondng。把 `probe`、`develop` 或 `scene` 目录里的 `moon.pkg` 和 `main.mbt` 一起复制到 `cmd/main`，把命令开头换成 `moon run cmd/main`，再换成自己的文件路径。场景示例需要 0.5.0 或更新版本。
