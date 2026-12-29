# 在 JavaScript 里打开 DNG

在仓库根目录用 MoonBit 和 Node.js 构建一次。第一次构建要先用 `moon update` 准备好项目依赖。

```sh
node js/build.mjs
node js/examples/convert.mjs examples/7280.dng node.png
python3 js/examples/convert.py examples/7280.dng python.png
```

双击 `_build/js-api/drop.html`，拖入一张 DNG 或点「选择文件」。这个 HTML 包含解码器和 Worker，拷到别的电脑上也能断网打开。示例源码在 [examples](examples)，HTML 要用构建出的版本。

Node 和 Python 两个例子都会先在输出目录写完临时文件，再用硬链接生成目标 PNG。目标目录所在的文件系统需支持硬链接。遇到同名文件或符号链接就报错，磁盘写满时会清掉临时文件，腾出空间后可以用原来的文件名重试。

Python 用标准库启动本机的 Node 进程，直接复用同一个 JS 文件。这样不用另装 Python 包、Wasm 运行时或原生扩展，代价是每次转换都要启动 Node。一次处理很多文件时，可以在同一个 Node 进程里逐张调用。

## 接入自己的项目

复制 `_build/js-api/moondng.mjs` 和同目录的 `moondng.d.mts`，两者放在一起。运行时只需要前者。模块只导出 `open` 和 `DngError`。完整类型和范围见 [声明文件](moondng.d.mts)，类型示例用 TypeScript 5.9 检查。

```js
import { open, DngError } from "./moondng.mjs";

function thumbnail(bytes) {
  try {
    const file = open(bytes);
    console.log(file.info.model, file.info.width, file.info.height);
    return file.develop({ exposure: 0.5, temperature: 5200, maxSize: 800 }).png();
  } catch (e) {
    if (e instanceof DngError) console.warn(e.code, e.message);
    throw e;
  }
}
```

- `open(bytes)` 接受 `Uint8Array`、Node 的 `Buffer` 或 `ArrayBuffer`。它会复制输入并读文件头。`info` 的宽高已经考虑默认裁切、像素比例和方向。没有记录的拍摄参数会省略。
- `preview()` 取最大的主预览，缺少渲染预览时再找缩小的 RAW，都没有就返回 `null`。能独立打开的单段 JPEG 保留原字节和编码尺寸，不额外写入外层 TIFF 方向。需要拼接、补表、裁边或其他处理的预览会显影成 PNG。可以直接用 `new Blob([preview.bytes], { type: preview.type })`。
- `raw()` 返回独立的原值副本。16 位以内的整数用 `Uint16Array`，较宽的整数用 `Uint32Array`，浮点样本用 `Float32Array`。行内按像素、通道排列，未旋转。CFA 行按 DNG 马赛克起点排列。重复黑电平不含逐行逐列修正。黑白电平属于线性化之后的值域，例如示例照片的原始码只有 8 位，白电平却是 4095。
- `develop()` 给出与命令行默认显影相同的 sRGB。可设曝光档数 `exposure`、色温 `temperature`、色调 `tint`、饱和度倍数 `saturation` 和位深 `bits`。默认 8 位，可用 `new ImageData(image.rgba(), image.width)`。16 位图用 `Uint16Array`。两种图的 `pixels` 都是 RGB 交错排列，`png()` 会保存修改过的像素。
- `maxSize` 是长边上限。大图按能满足上限的最小整数步长在场景阶段缩小，再做显示颜色和色调变换。1920×1080 设为 256 会得到 240×135。缩小时只有三色相机可以改白平衡。
- `DngError.code` 用 `invalid` 表示损坏或无效的输入，`unsupported` 表示暂不支持的特性，`invalid_option` 表示调用参数错误。像素解码延迟到第一次 `raw()` 或 `develop()`，因此读取文件头和后续调用都可能报错。

所有方法都是同步的。大图放在 Worker 里处理，用可转移缓冲区把结果传回页面。一个 `Dng` 对象会保留输入和已解码的样本，处理完就释放引用。只想浏览文件夹时，先试 `preview()`，可以省去主图解码。

## 套用暗房参数

在暗房点「保存参数」，得到完整的 `.moondng.json` 文件。把文件内容当字符串传给 `recipe`，也可以直接试仓库里的 [示例参数](../examples/light.moondng.json)。

```js
import { readFileSync } from "node:fs";
import { open } from "./_build/js-api/moondng.mjs";

const file = open(readFileSync("examples/7280.dng"));
const recipe = readFileSync("examples/light.moondng.json", "utf8");
const image = file.develop({ recipe });
console.log(image.width, image.height, image.bits); // 1600 900 8
```

这里和命令行 `batch` 共用裁切、采样、降噪和分段显影。返回值仍是 RGB 图像，按参数文件的长边和位深输出。保存为 JPEG 的配方会取压缩前的像素，`image.png()` 仍然生成 PNG。只传 `edits`、配方缺字段、版本不支持，或与曝光、位深、尺寸等选项同时传入，都会抛出 `invalid_option`。

## 体积和开销

在 `c3a37c6` 上用 MoonBit 1.0.0-rc3 构建，单文件模块为 5.55 MB（5,551,576 字节），`gzip -9n` 后约 816 KB。包含 Worker 和界面的离线 HTML 约 5.55 MB。同一版本换用加入暗房配方前的 JS 入口，模块为 4.90 MB，压缩后约 719 KB。配方让这两种体积分别增加了约 13.3% 和 13.5%。

在 Linux 上用 Ryzen 7 6800H 的一个物理核、Node.js 26.15.1 和原生发布版交替跑了五轮，每次启动新进程。下表列出耗时和峰值常驻内存的中位数。写 PNG 包括读取文件、显影、编码和写盘，每轮都核对了像素。后两列只读文件并显影到 8 位 RGB，分别调用 `develop()` 和 `develop({ maxSize: 512 })`。

| 实拍 | 原生写 PNG | Node 写 PNG | Node / 原生耗时 | Node 全尺寸 RGB | Node 长边上限 512 |
| --- | --- | --- | --- | --- | --- |
| SIGMA fp #7280，1920×1080 | 0.78 s / 56 MiB | 3.58 s / 201 MiB | 4.59 倍 | 2.69 s / 173 MiB | 0.83 s / 149 MiB |
| Pixel 3a #3496，4016×3008 | 2.21 s / 173 MiB | 8.94 s / 463 MiB | 4.04 倍 | 7.42 s / 369 MiB | 2.79 s / 209 MiB |

两张缩图分别为 480×270 和 502×376。共享机器上耗时有波动，例如 Pixel 3a 在 Node 里写 PNG 的五次用时介于 8.52 和 14.95 秒之间。

`maxSize` 仍会解码完整传感器。常见的拜耳照片可以直接合并同色样本。带单次径向畸变校正的照片在步长至少为 4 时，也可以先合并再校正镜头。黑电平和传感器增益图仍在原位置计算。细节和高反差边缘会与完整显影后缩放略有不同。复杂的校正组合、非整数裁切和其他传感器可能仍需逐像素重建，节省的时间和内存会因文件而异。

## 复跑对照

准备好仓库的 [浏览器测试依赖](https://github.com/molang163/moondng/blob/main/.github/requirements-studio.txt) 和 Chrome 或 Playwright Chromium 后运行。可用 `--browser` 指定可执行文件。

```sh
moon build --release --target native cmd/moondng
node js/build.mjs
npx --yes --package=typescript@5.9.3 tsc --strict --noEmit --module nodenext --target es2022 js/test-types.mts
python3 tools/test_js_api.py --cli _build/native/release/build/cmd/moondng/moondng.exe
```

检查脚本自带合成样片，另用仓库里的 SIGMA fp 实拍对比 Node、Python 和断网 Chromium 画布的每个像素。TypeScript 仅用于开发检查。
